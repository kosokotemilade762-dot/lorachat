#include "mesh_node.h"

#include <cstring>

#include "crc16.h"
#include "node_id.h"
#include "version.h"

namespace mesh {

namespace {
// Wrap-safe "a is at or after b" for millisecond clocks.
bool atOrAfter(uint32_t a, uint32_t b) { return static_cast<int32_t>(a - b) >= 0; }
}  // namespace

TxPriority priorityOf(uint8_t type) {
  switch (static_cast<FrameType>(type)) {
    case FrameType::DmAck:
    case FrameType::RoomAck: return TxPriority::Ack;
    case FrameType::Dm: return TxPriority::Dm;
    case FrameType::RoomMsg: return TxPriority::Room;
    case FrameType::ImgOffer:
    case FrameType::ImgChunk:
    case FrameType::ImgReq: return TxPriority::Image;
    default: return TxPriority::Other;  // ANNOUNCE, PING, DEBUG, unknown
  }
}

MeshNode::MeshNode(const MeshConfig& cfg, Radio& radio, Rng& rng, PhoneLink* phone,
                   MeshObserver* observer)
    : cfg_(cfg), radio_(radio), rng_(rng), phone_(phone), observer_(observer) {
  setDefaultTtl(cfg.defaultTtl);
}

void MeshNode::setDefaultTtl(uint8_t ttl) {
  cfg_.defaultTtl = ttl < 1 ? 1 : (ttl > kTtlCap ? kTtlCap : ttl);
}

uint32_t MeshNode::randomIn(uint32_t lo, uint32_t hi) {
  if (hi <= lo) return lo;
  const uint32_t span = hi - lo + 1;  // 0 = the whole 32-bit range
  return span == 0 ? rng_.next() : lo + rng_.next() % span;
}

uint32_t MeshNode::relayDelay(size_t frameLen, int8_t rssi) {
  if (cfg_.relaySlots == 0) return randomIn(cfg_.relayDelayMinMs, cfg_.relayDelayMaxMs);
  // Module -> MCU hand-off (E220: 9600-baud UART + the driver's end-of-packet gap).
  const uint32_t uartMs = radio_.profile().handoffMs(frameLen);
  const uint32_t slotMs = airtimeMs(frameLen) + uartMs + cfg_.slotGuardMs;
  // -120 dBm (edge of range) -> 0, -60 dBm or better -> 1.
  int strength = rssi + 120;
  strength = strength < 0 ? 0 : (strength > 60 ? 60 : strength);
  const uint32_t slots = cfg_.relaySlots;
  const uint32_t spread = slots < 3 ? slots : 3;  // random part
  const uint32_t first = static_cast<uint32_t>(strength) * (slots - spread) / 60;
  const uint32_t slot = first + randomIn(0, spread - 1);
  return cfg_.relayDelayMinMs + slot * slotMs + randomIn(0, cfg_.slotGuardMs);
}

uint32_t MeshNode::randomMsgId() {
  // 0 is avoided (the app never uses it); never loop on the RNG.
  const uint32_t id = rng_.next();
  return id != 0 ? id : 1;
}

uint16_t MeshNode::payloadCrc(const Frame& f) { return crc16(f.payload, f.len); }

// ------------------------------------------------------------------ dedupe

// 256 entries of (src, msg_id, payload CRC), each kept 10 minutes after it was
// last heard; when full, the least recently heard entry makes room (LRU).
bool MeshNode::seen(const DedupeKey& k, uint32_t nowMs) {
  for (DedupeEntry& d : dedupe_) {
    if (!d.used) continue;
    if (nowMs - d.atMs >= cfg_.dedupeExpiryMs) {
      d.used = false;  // expired
      continue;
    }
    if (d.key.src == k.src && d.key.msgId == k.msgId && d.key.payloadCrc == k.payloadCrc) {
      d.atMs = nowMs;  // heard again: keep it longer
      return true;
    }
  }
  return false;
}

void MeshNode::remember(const DedupeKey& k, uint32_t nowMs) {
  DedupeEntry* slot = nullptr;
  for (DedupeEntry& d : dedupe_) {
    if (!d.used || nowMs - d.atMs >= cfg_.dedupeExpiryMs) {
      slot = &d;
      break;
    }
    if (slot == nullptr || nowMs - d.atMs > nowMs - slot->atMs) slot = &d;
  }
  slot->key = k;
  slot->atMs = nowMs;
  slot->used = true;
  slot->acks = 0;
}

// ------------------------------------------------------------------ relay limits

bool MeshNode::Bucket::take(uint8_t burst, uint32_t intervalMs, uint32_t nowMs) {
  const uint32_t cap = static_cast<uint32_t>(burst) * intervalMs;
  if (!init) {
    init = true;
    budgetMs = cap;
    atMs = nowMs;
  }
  const uint32_t elapsed = nowMs - atMs;
  atMs = nowMs;
  budgetMs = (cap - budgetMs < elapsed) ? cap : budgetMs + elapsed;
  if (budgetMs < intervalMs) return false;
  budgetMs -= intervalMs;
  return true;
}

// One relay for src: from its own budget, or the shared one while it's new to
// us, and always from the total. Nothing is taken unless all of it is there.
bool MeshNode::takeRelayToken(uint16_t src, uint32_t nowMs) {
  if (!allRelays_.take(cfg_.relayTotalBurst, cfg_.relayTotalIntervalMs, nowMs)) return false;
  RelaySource* slot = nullptr;
  for (RelaySource& r : relaySources_) {
    if (r.used && r.src == src) {
      if (r.bucket.take(cfg_.relayBurst, cfg_.relayIntervalMs, nowMs)) return true;
      allRelays_.giveBack(cfg_.relayTotalIntervalMs);
      return false;
    }
    // Room for a new one: a free slot, or the one idle longest.
    if (slot == nullptr || (slot->used && (!r.used || nowMs - r.bucket.atMs >
                                                          nowMs - slot->bucket.atMs))) {
      slot = &r;
    }
  }
  if (!newSources_.take(cfg_.newSourceBurst, cfg_.newSourceIntervalMs, nowMs)) {
    allRelays_.giveBack(cfg_.relayTotalIntervalMs);
    return false;
  }
  slot->used = true;
  slot->src = src;
  slot->bucket = Bucket{};
  slot->bucket.take(cfg_.relayBurst, cfg_.relayIntervalMs, nowMs);
  return true;
}

// The msg_id a DM_ACK confirms is readable (PROTOCOL.md §3.4), so we can tell
// one for a DM that came by from one that somebody made up.
bool MeshNode::isAckOfHeardDm(const Frame& f, uint32_t nowMs) {
  if (f.type != static_cast<uint8_t>(FrameType::DmAck) || f.len != 16) return false;
  const uint32_t acked = (static_cast<uint32_t>(f.payload[4]) << 24) |
                         (static_cast<uint32_t>(f.payload[5]) << 16) |
                         (static_cast<uint32_t>(f.payload[6]) << 8) | f.payload[7];
  for (DedupeEntry& d : dedupe_) {
    if (!d.used || nowMs - d.atMs >= cfg_.dedupeExpiryMs) continue;
    if (d.key.src != f.dst || d.key.msgId != acked || d.acks >= cfg_.acksPerDm) continue;
    d.acks++;
    return true;
  }
  return false;
}

void MeshNode::noteSource(uint16_t src, uint32_t nowMs) {
  RecentSource* slot = nullptr;
  for (RecentSource& r : recent_) {
    if (r.used && r.src == src) {
      slot = &r;
      break;
    }
  }
  if (slot == nullptr) {
    for (RecentSource& r : recent_) {
      if (!r.used) {
        slot = &r;
        break;
      }
      if (slot == nullptr || nowMs - r.atMs > nowMs - slot->atMs) slot = &r;
    }
  }
  slot->used = true;
  slot->src = src;
  slot->atMs = nowMs;
}

bool MeshNode::announced(uint16_t src) const {
  for (const PeerEntry& p : peers_) {
    if (p.used && p.src == src) return true;
  }
  return false;
}

size_t MeshNode::recentPeers(uint32_t nowMs) const {
  size_t count = 0;
  for (const PeerEntry& p : peers_) {
    if (p.used && nowMs - p.heardMs < cfg_.othersWindowMs) count++;
  }
  return count;
}

uint8_t MeshNode::textSuppressAfter(uint32_t nowMs) const {
  return crowdMode(nowMs) ? cfg_.crowdSuppressAfter : cfg_.suppressAfter;
}

bool MeshNode::othersAround(uint16_t exceptSrc, uint32_t nowMs) const {
  if (cfg_.othersWindowMs == 0) return true;
  for (const RecentSource& r : recent_) {
    if (r.used && r.src != exceptSrc && nowMs - r.atMs < cfg_.othersWindowMs) return true;
  }
  return false;
}

// ------------------------------------------------------------------ queue

bool MeshNode::enqueue(const TxItem& item) {
  const bool image = isImageType(item.type);
  if (image && (imageQueued() >= cfg_.imageQueueCap || queueLen_ == kQueueCap)) {
    // Images may use only a few slots, and never push anything out.
    stats_.imageQueueDrops++;
    return false;
  }
  if (queueLen_ == kQueueCap && !image) {
    // Full: text pushes out the oldest image frame first (PROTOCOL.md §6.2).
    int oldestImage = -1;
    for (size_t i = 0; i < queueLen_; i++) {
      if (isImageType(queue_[i].type) &&
          (oldestImage < 0 || queue_[i].seq < queue_[oldestImage].seq)) {
        oldestImage = static_cast<int>(i);
      }
    }
    if (oldestImage >= 0) {
      const TxItem& gone = queue_[oldestImage];
      if (gone.fromPhone) txDone(gone.msgId, TxStatus::QueueFull);  // the app retries it
      removeAt(static_cast<size_t>(oldestImage));
      stats_.imageQueueDrops++;
    }
  }
  if (queueLen_ == kQueueCap) {
    // Full: the oldest relay of the lowest priority makes room (ACK > DM >
    // ROOM_MSG > ANNOUNCE/other > images; DECISIONS #72). Our own frames stay.
    int oldestRelay = -1;
    for (size_t i = 0; i < queueLen_; i++) {
      if (!queue_[i].relay) continue;
      if (oldestRelay < 0) {
        oldestRelay = static_cast<int>(i);
        continue;
      }
      const TxPriority p = priorityOf(queue_[i].type);
      const TxPriority best = priorityOf(queue_[oldestRelay].type);
      if (p < best || (p == best && queue_[i].seq < queue_[oldestRelay].seq)) {
        oldestRelay = static_cast<int>(i);
      }
    }
    // A relay less important than everything queued is the one dropped.
    if (oldestRelay >= 0 && item.relay &&
        priorityOf(item.type) < priorityOf(queue_[oldestRelay].type)) {
      stats_.queueDrops++;
      return false;
    }
    if (oldestRelay < 0) {
      // Only our own frames queued: a relay is dropped, an originated frame is refused.
      if (item.relay) {
        stats_.queueDrops++;
      } else {
        stats_.queueFull++;
      }
      return false;
    }
    removeAt(static_cast<size_t>(oldestRelay));
    stats_.queueDrops++;
    stats_.evicted++;
  }
  queue_[queueLen_] = item;
  queue_[queueLen_].seq = seq_++;
  queueLen_++;
  return true;
}

void MeshNode::removeAt(size_t i) {
  for (size_t j = i + 1; j < queueLen_; j++) queue_[j - 1] = queue_[j];
  queueLen_--;
}

// ------------------------------------------------------------------ relay cache

// A DM whose board was just heard again goes out unchanged but for one hop only,
// after a random wait, and not if another board sends it first.
void MeshNode::sendCached(uint32_t nowMs) {
  if (cache_.size() == 0 || queueLen_ == kQueueCap) return;
  if (cacheSent_ && nowMs - cacheSentMs_ < cfg_.cacheIntervalMs) return;
  if (channelBusyPermille(nowMs) > cfg_.cacheBusyPermille) return;
  uint8_t n = 0;
  const uint8_t* bytes = cache_.next(nowMs, n, true);
  if (bytes == nullptr) return;
  Frame f;
  if (decodeFrame(bytes, n, f) != FrameError::Ok) return;
  if (!takeRelayToken(f.src, nowMs)) {
    stats_.relayRateDrops++;
    cache_.holdBack(f.src, nowMs);  // still counts as unsent
    return;
  }
  cacheSent_ = true;
  cacheSentMs_ = nowMs;
  cache_.next(nowMs, n);
  f.ttl = 0;
  TxItem item{};
  item.n = static_cast<uint8_t>(encodeFrame(f, item.bytes, sizeof(item.bytes)));
  if (item.n == 0) return;
  item.type = f.type;
  item.relay = true;
  item.cached = true;
  item.msgId = f.msgId;
  item.src = f.src;
  item.payloadCrc = payloadCrc(f);
  item.notBeforeMs = nowMs + randomIn(0, cfg_.cacheIntervalMs);
  // So that the same copy from another board counts as one.
  remember(DedupeKey{f.src, f.msgId, item.payloadCrc}, nowMs);
  if (enqueue(item)) stats_.relayQueued++;
}

// Sam has it after all: a copy that is still waiting needn't go.
void MeshNode::dropConfirmed(const Frame& ack) {
  if (ack.type != static_cast<uint8_t>(FrameType::DmAck) || ack.len != 16) return;
  const uint32_t acked = (static_cast<uint32_t>(ack.payload[4]) << 24) |
                         (static_cast<uint32_t>(ack.payload[5]) << 16) |
                         (static_cast<uint32_t>(ack.payload[6]) << 8) | ack.payload[7];
  for (size_t i = queueLen_; i-- > 0;) {
    const TxItem& it = queue_[i];
    if (!it.cached || it.type != static_cast<uint8_t>(FrameType::Dm) || it.msgId != acked ||
        it.src != ack.dst) {
      continue;
    }
    Frame dm;
    if (decodeFrame(it.bytes, it.n, dm) == FrameError::Ok && dm.dst == ack.src) removeAt(i);
  }
}

// ------------------------------------------------------------------ channel busy

void MeshNode::addAirtime(uint32_t nowMs, uint32_t ms) {
  channelBusyPermille(nowMs);  // rotate buckets to now
  busy_[busyIdx_] += ms;
}

uint16_t MeshNode::channelBusyPermille(uint32_t nowMs) {
  if (!busyInit_) {
    busyInit_ = true;
    busyBucketAt_ = nowMs;
  }
  // Move to the bucket for nowMs, clearing the ones we skip.
  size_t steps = 0;
  while (static_cast<int32_t>(nowMs - (busyBucketAt_ + kBusyBucketMs)) >= 0 &&
         steps < kBusyBuckets) {
    busyBucketAt_ += kBusyBucketMs;
    busyIdx_ = (busyIdx_ + 1) % kBusyBuckets;
    busy_[busyIdx_] = 0;
    steps++;
  }
  if (steps == kBusyBuckets) busyBucketAt_ = nowMs;  // long silence: start over
  uint32_t sum = 0;
  for (uint32_t b : busy_) sum += b;
  const uint32_t window = kBusyBucketMs * (kBusyBuckets - 1) + (nowMs - busyBucketAt_);
  const uint32_t pm = window == 0 ? 0 : sum * 1000 / window;
  return static_cast<uint16_t>(pm > 1000 ? 1000 : pm);
}

// Image frames go only into spare airtime (channel-busy gate), then the
// per-source budget applies. Counts the reason when refused.
bool MeshNode::imageAllowed(uint16_t src, uint8_t type, uint32_t nowMs) {
  // The offer (one DM-sized, ACKed frame) is never gated, so people still see
  // "thumbnail available" and can load it when the channel is quieter.
  if (type != static_cast<uint8_t>(FrameType::ImgOffer) && cfg_.imageBusyPermille != 0 &&
      channelBusyPermille(nowMs) > cfg_.imageBusyPermille) {
    stats_.imageBusyDrops++;
    return false;
  }
  return takeImageBudget(src, type, nowMs);
}

// Per-source image budget (PROTOCOL.md §6.2), at the origin and at every relay:
// about imageBudgetFrames IMG_* frames per imageBudgetWindowMs; an IMG_REQ costs a
// quarter. Same bucket idea as the origin guard below. False = over budget.
bool MeshNode::takeImageBudget(uint16_t src, uint8_t type, uint32_t nowMs) {
  const uint32_t frames = cfg_.imageBudgetFrames == 0 ? 1 : cfg_.imageBudgetFrames;
  const uint32_t perFrame = cfg_.imageBudgetWindowMs / frames;
  const uint32_t cost =
      type == static_cast<uint8_t>(FrameType::ImgReq) ? perFrame / 4 : perFrame;
  const uint32_t cap = cfg_.imageBudgetWindowMs;
  ImageBudget* slot = nullptr;
  for (ImageBudget& b : imageBudgets_) {
    if (b.used && b.src == src) {
      slot = &b;
      break;
    }
  }
  if (slot == nullptr) {
    // New source: a free slot, or the one idle longest (it has refilled anyway).
    slot = &imageBudgets_[0];
    for (ImageBudget& b : imageBudgets_) {
      if (!b.used) {
        slot = &b;
        break;
      }
      if (static_cast<int32_t>(b.atMs - slot->atMs) < 0) slot = &b;
    }
    slot->used = true;
    slot->src = src;
    slot->budgetMs = cap;
    slot->atMs = nowMs;
  }
  const uint32_t elapsed = nowMs - slot->atMs;
  slot->atMs = nowMs;
  slot->budgetMs = (cap - slot->budgetMs < elapsed) ? cap : slot->budgetMs + elapsed;
  if (slot->budgetMs < cost) {
    stats_.imageBudgetDrops++;
    return false;
  }
  slot->budgetMs -= cost;
  return true;
}

// Airtime guard as a millisecond budget: one originated frame costs
// originIntervalMs; the budget grows 1 per ms up to originBurst frames' worth.
void MeshNode::refillTokens(uint32_t nowMs) {
  const uint32_t cap = static_cast<uint32_t>(cfg_.originBurst) * cfg_.originIntervalMs;
  if (!tokensInit_) {
    tokensInit_ = true;
    budgetMs_ = cap;
    tokensAtMs_ = nowMs;
    return;
  }
  const uint32_t elapsed = nowMs - tokensAtMs_;
  tokensAtMs_ = nowMs;
  budgetMs_ = (cap - budgetMs_ < elapsed) ? cap : budgetMs_ + elapsed;
}

// Earliest-due item that may go now: relays once their delay is over; our own
// frames only while the airtime guard has a token.
int MeshNode::pickNext(uint32_t nowMs) {
  int best = -1;
  if (imagePaced_ && atOrAfter(nowMs, imageNotBeforeMs_)) imagePaced_ = false;
  // The channel may have become busy since the image frame was queued.
  const bool busy = cfg_.imageBusyPermille != 0 && imageQueued() > 0 &&
                    channelBusyPermille(nowMs) > cfg_.imageBusyPermille;
  if (cacheTx_ && nowMs - cacheTxMs_ >= cfg_.cacheIntervalMs) cacheTx_ = false;
  for (size_t i = 0; i < queueLen_; i++) {
    const TxItem& it = queue_[i];
    if (!atOrAfter(nowMs, it.notBeforeMs)) continue;
    // Queued a while ago: the pace and the busy channel count now.
    if (it.cached && (cacheTx_ || channelBusyPermille(nowMs) > cfg_.cacheBusyPermille)) continue;
    const bool image = isImageType(it.type);
    // Images have their own budget (taken when queued) and pacing instead of
    // the origin guard: one full-frame slot after each image frame.
    if (image && imagePaced_) continue;
    if (image && busy && it.type != static_cast<uint8_t>(FrameType::ImgOffer)) continue;
    if (!it.relay && !image && budgetMs_ < cfg_.originIntervalMs) continue;
    if (best < 0) {
      best = static_cast<int>(i);
      continue;
    }
    const TxItem& b = queue_[best];
    const uint8_t pi = static_cast<uint8_t>(priorityOf(it.type));
    const uint8_t pb = static_cast<uint8_t>(priorityOf(b.type));
    if (pi > pb ||
        (pi == pb && (static_cast<int32_t>(it.notBeforeMs - b.notBeforeMs) < 0 ||
                      (it.notBeforeMs == b.notBeforeMs && it.seq < b.seq)))) {
      best = static_cast<int>(i);
    }
  }
  return best;
}

// Tells the phone SENT only once the radio has really sent its frame.
void MeshNode::settleTx() {
  if (!txActive_) return;
  const TxState state = radio_.txState();
  if (state == TxState::Pending) return;
  txActive_ = false;
  if (state == TxState::Failed) stats_.radioErrors++;
  if (txFromPhone_) txDone(txMsgId_, state == TxState::Done ? TxStatus::Sent : TxStatus::RadioError);
}

void MeshNode::tick(uint32_t nowMs) {
  settleTx();
  refillTokens(nowMs);
  maybeSendStatus(nowMs);
  flushInbox(nowMs);
  sendCached(nowMs);
  const int next = pickNext(nowMs);
  if (next < 0) {
    accessPending_ = false;
    return;
  }
  // Channel access (PLAN §5): quiet for quietMs, then a random backoff. Hearing
  // anything during the backoff starts it over.
  // (Elapsed time: a deadline kept for weeks would look like the future again.)
  if (heardAnything_ && nowMs - lastRxMs_ < cfg_.quietMs) {
    accessPending_ = false;
    return;
  }
  if (accessPending_ && heardAnything_ && lastRxMs_ != accessRxMark_) accessPending_ = false;
  if (!accessPending_) {
    accessPending_ = true;
    accessAtMs_ = nowMs + randomIn(0, cfg_.backoffMaxMs);
    accessRxMark_ = lastRxMs_;
  }
  if (!atOrAfter(nowMs, accessAtMs_)) return;
  if (!radio_.ready() || txActive_) return;  // module busy

  TxItem item = queue_[next];
  removeAt(static_cast<size_t>(next));
  accessPending_ = false;
  const bool ok = radio_.transmit(item.bytes, item.n);
  if (!ok) {
    stats_.radioErrors++;
    if (item.fromPhone) txDone(item.msgId, TxStatus::RadioError);
    return;
  }
  const uint32_t air = radio_.airtimeMs(item.n);
  addAirtime(nowMs, air);
  stats_.txCount++;
  stats_.txAirMs += air;
  if (item.cached) {
    cacheTx_ = true;
    cacheTxMs_ = nowMs;
  }
  const bool image = isImageType(item.type);
  if (item.relay) {
    stats_.relayed++;
  } else {
    stats_.originated++;
    if (!image) budgetMs_ -= cfg_.originIntervalMs;
  }
  if (image) {
    // Leave one full-frame slot (airtime + UART hand-off) for text.
    const RadioProfile& p = radio_.profile();
    imagePaced_ = true;
    imageNotBeforeMs_ = nowMs + p.airtimeMs(p.maxFrame) + p.handoffMs(p.maxFrame);
  }
  txActive_ = true;
  txFromPhone_ = item.fromPhone;
  txMsgId_ = item.msgId;
  settleTx();
  if (observer_ != nullptr) {
    Frame f;
    if (decodeFrame(item.bytes, item.n, f) == FrameError::Ok) {
      observer_->onTransmit(f, item.relay, nowMs);
    }
  }
}

// ------------------------------------------------------------------ radio in

void MeshNode::onRadioPacket(const uint8_t* data, size_t n, int8_t rssi, uint32_t nowMs) {
  heardAnything_ = true;
  lastRxMs_ = nowMs;
  addAirtime(nowMs, radio_.airtimeMs(n));
  Frame f;
  if (decodeFrame(data, n, f) != FrameError::Ok) {
    stats_.rxBad++;
    return;
  }
  stats_.rxFrames++;
  if (f.src != cfg_.nodeId) noteSource(f.src, nowMs);
  const DedupeKey key{f.src, f.msgId, payloadCrc(f)};
  if (f.src == cfg_.nodeId || seen(key, nowMs)) {
    // Our own frame echoed back, or a copy we already handled. A copy of a frame
    // we're about to relay means a neighbour relayed it: maybe we needn't.
    stats_.rxDuplicate++;
    if (cfg_.relayCache) cache_.onCopy(f, nowMs);
    for (size_t i = 0; i < queueLen_; i++) {
      TxItem& it = queue_[i];
      if (it.relay && it.src == key.src && it.msgId == key.msgId &&
          it.payloadCrc == key.payloadCrc) {
        const uint8_t limit =
            it.cached ? 1
                      : (isImageType(it.type) ? cfg_.imageSuppressAfter : textSuppressAfter(nowMs));
        if (++it.heardCopies >= limit) {
          removeAt(i);
          stats_.suppressed++;
        }
        break;
      }
    }
    return;
  }
  remember(key, nowMs);
  if (observer_ != nullptr) observer_->onHeard(f, rssi, nowMs);
  if (cfg_.relayCache) {
    // No relay spent a hop: apps send with at least TTL 3 (PROTOCOL.md §6.5,
    // whatever this board uses itself), and a ROOM_ACK never goes further than
    // one hop.
    const bool direct = f.ttl >= kSentTtl ||
                        f.type == static_cast<uint8_t>(FrameType::RoomAck);
    cache_.onFrame(f, data, n, cfg_.nodeId, direct, nowMs);
    dropConfirmed(f);
  }

  if (f.type == static_cast<uint8_t>(FrameType::Announce)) cachePeer(data, n, f.src, rssi, nowMs);

  const bool forMe = f.dst == cfg_.nodeId || f.dst == kBroadcastId;
  if (forMe) {
    stats_.delivered++;
    if (phone_ != nullptr && phone_->connected()) {
      BleMsg m;
      m.kind = BleKind::Recv;
      m.rssi = rssi;
      std::memcpy(m.data, data, n);
      m.dataLen = static_cast<uint8_t>(n);
      toPhone(m);
    } else {
      handing_ = 0;  // the phone left: whatever it didn't get goes out again
      if (inbox_.push(data, n, f.type, f.dst == kBroadcastId, rssi, nowMs, announced(f.src))) {
        stats_.inboxKept++;  // no phone: keep it for the next connection
      }
    }
    // Nodes answer pings directly (PROTOCOL §3.5): reply = request's msg_id.
    if (cfg_.answerPings && f.type == static_cast<uint8_t>(FrameType::Ping) && f.len == 0) {
      const uint8_t reply[4] = {static_cast<uint8_t>(f.msgId >> 24),
                                static_cast<uint8_t>(f.msgId >> 16),
                                static_cast<uint8_t>(f.msgId >> 8),
                                static_cast<uint8_t>(f.msgId)};
      originate(static_cast<uint8_t>(FrameType::Ping), f.src, randomMsgId(), reply, 4, nowMs);
    }
  }

  // Managed flood: anything not addressed only to us goes on, one hop less.
  // Hops are capped at kTtlCap whatever the frame says.
  const uint8_t ttlIn = f.ttl > kTtlCap ? kTtlCap : f.ttl;
  if (f.dst != cfg_.nodeId && ttlIn > 0) {
    // Two boards alone: nobody else could hear our copy (fix 5).
    if (!othersAround(f.src, nowMs)) {
      stats_.relayAlone++;
      return;
    }
    Frame out = f;
    out.ttl = static_cast<uint8_t>(ttlIn - 1);
    TxItem item{};
    item.n = static_cast<uint8_t>(encodeFrame(out, item.bytes, sizeof(item.bytes)));
    if (item.n == 0) return;
    item.type = f.type;
    if (isImageType(f.type)) {
      // Queue room first, so a frame we can't queue doesn't use up budget.
      if (imageQueued() >= cfg_.imageQueueCap || queueLen_ == kQueueCap) {
        stats_.imageQueueDrops++;
        return;
      }
      if (!imageAllowed(f.src, f.type, nowMs)) return;
    } else if (!isAckOfHeardDm(f, nowMs) && !takeRelayToken(f.src, nowMs)) {
      // Nobody can flood the mesh through us. The ACK of a DM is tiny and ends
      // its retries, so that one always goes on.
      stats_.relayRateDrops++;
      return;
    }
    item.relay = true;
    item.fromPhone = false;
    item.msgId = f.msgId;
    item.src = f.src;
    item.payloadCrc = key.payloadCrc;
    item.notBeforeMs = nowMs + relayDelay(item.n, rssi);
    item.heardCopies = 0;
    if (enqueue(item)) stats_.relayQueued++;
  }
}

void MeshNode::cachePeer(const uint8_t* data, size_t n, uint16_t src, int8_t rssi,
                         uint32_t nowMs) {
  PeerEntry* slot = nullptr;
  for (PeerEntry& p : peers_) {
    if (p.used && p.src == src) {
      slot = &p;
      break;
    }
  }
  if (slot == nullptr) {
    for (PeerEntry& p : peers_) {
      if (!p.used) {
        slot = &p;
        break;
      }
    }
  }
  if (slot == nullptr) {  // full: replace the one heard longest ago
    slot = &peers_[0];
    for (PeerEntry& p : peers_) {
      if (static_cast<int32_t>(p.heardMs - slot->heardMs) < 0) slot = &p;
    }
  }
  // A signed announce tells a phone more than a later short one from the same
  // person (PROTOCOL.md §3.1): keep that, and note they are still around.
  const bool shorter = slot->used && slot->src == src && n < slot->n && n > 43 &&
                       std::memcmp(slot->bytes + 11, data + 11, 32) == 0;
  slot->used = true;
  slot->src = src;
  slot->rssi = rssi;
  slot->heardMs = nowMs;
  if (shorter) return;
  slot->n = static_cast<uint8_t>(n);
  std::memcpy(slot->bytes, data, n);
}

// ------------------------------------------------------------------ originate

bool MeshNode::originate(uint8_t type, uint16_t dst, uint32_t msgId, const uint8_t* payload,
                         uint8_t len, uint32_t nowMs, uint8_t ttl) {
  Frame f;
  f.type = type;
  f.ttl = ttl == 0xFF ? cfg_.defaultTtl : (ttl > kTtlCap ? kTtlCap : ttl);
  f.flags = 0;
  f.src = cfg_.nodeId;
  f.dst = dst;
  f.msgId = msgId;
  if (len > kMaxPayload) return false;
  f.len = len;
  if (len > 0) std::memcpy(f.payload, payload, len);
  TxItem item{};
  item.n = static_cast<uint8_t>(encodeFrame(f, item.bytes, sizeof(item.bytes)));
  if (item.n == 0) return false;
  item.type = type;
  if (isImageType(type)) {
    // Queue room first, so a refused frame doesn't use up budget.
    if (imageQueued() >= cfg_.imageQueueCap || queueLen_ == kQueueCap) {
      stats_.imageQueueDrops++;
      return false;
    }
    if (!imageAllowed(f.src, type, nowMs)) return false;
  }
  item.relay = false;
  item.fromPhone = false;
  item.msgId = msgId;
  item.src = f.src;
  item.payloadCrc = payloadCrc(f);
  item.notBeforeMs = nowMs;
  item.heardCopies = 0;
  if (!enqueue(item)) return false;
  // Our own frame relayed back to us must not be relayed again.
  remember(DedupeKey{f.src, f.msgId, item.payloadCrc}, nowMs);
  return true;
}

// ------------------------------------------------------------------ phone

void MeshNode::toPhone(const BleMsg& m) {
  if (phone_ == nullptr || !phone_->connected()) return;
  uint8_t buf[kMaxBleMsg];
  const size_t n = encodeBle(m, buf, sizeof(buf));
  if (n > 0) phone_->notify(buf, n);
}

// Board inbox -> phone, oldest first, at most 2 per tick and only while the
// link has room, so live RECVs and TX_DONEs still get through.
// A frame leaves the inbox only after the link has passed it on; if the phone
// drops off first, it gets it again next time (the app knows copies).
void MeshNode::flushInbox(uint32_t nowMs) {
  if (phone_ == nullptr || !phone_->connected()) {
    handing_ = 0;
    return;
  }
  if (phone_->session() != handingSession_) {
    handingSession_ = phone_->session();
    handing_ = 0;
  }
  const auto arrived = [this] {
    if (handing_ == 0 || !phone_->drained()) return;
    inbox_.drop(handing_);
    stats_.inboxHanded += handing_;
    handing_ = 0;
  };
  arrived();
  if (inbox_.size() == 0) return;
  if (handing_ == 0) inbox_.expire(nowMs);
  for (int i = 0; i < 2 && phone_->canTakeMore(); i++) {
    BleMsg m;
    if (!inbox_.peek(handing_, m, nowMs)) break;
    toPhone(m);
    handing_++;
  }
  arrived();
}

void MeshNode::txDone(uint32_t msgId, TxStatus status) {
  BleMsg m;
  m.kind = BleKind::TxDone;
  m.msgId = msgId;
  m.status = static_cast<uint8_t>(status);
  toPhone(m);
}

void MeshNode::setBatteryMv(uint16_t mv) {
  const int diff = static_cast<int>(mv) - static_cast<int>(batteryToldMv_);
  batteryMv_ = mv;
  if ((diff >= 50 || diff <= -50) && phone_ != nullptr && phone_->connected()) sendNodeInfo();
}

void MeshNode::sendNodeInfo() {
  BleMsg m;
  m.kind = BleKind::NodeInfo;
  m.nodeId = cfg_.nodeId;
  m.protoVer = kProtocolVersion;
  m.defaultTtl = cfg_.defaultTtl;
  m.queueDepth = static_cast<uint8_t>(queueLen_);
  m.batteryMv = batteryMv_;
  std::strncpy(m.fwVersion, cfg_.fwVersion, kMaxFwVersion);
  m.fwVersion[kMaxFwVersion] = '\0';
  batteryToldMv_ = batteryMv_;
  toPhone(m);
}

void MeshNode::loadName(const char* name) {
  const size_t n = strnlen(name, kMaxBoardName + 1);
  if (!boardNameOk(name, n)) return;
  std::memcpy(name_, name, n);
  name_[n] = '\0';
}

bool MeshNode::setName(const char* name) {
  if (!boardNameOk(name, strnlen(name, kMaxBoardName + 1))) return false;
  const bool changed = std::strcmp(name, name_) != 0;
  loadName(name);
  if (changed && observer_ != nullptr) observer_->onNameChanged(name_);
  sendNodeName();
  return true;
}

void MeshNode::sendNodeName() {
  BleMsg m;
  m.kind = BleKind::NodeName;
  std::memcpy(m.name, name_, sizeof(name_));
  toPhone(m);
}

void MeshNode::sendPeers(uint32_t nowMs) {
  for (const PeerEntry& p : peers_) {
    if (!p.used) continue;
    BleMsg m;
    m.kind = BleKind::Peer;
    m.rssi = p.rssi;
    const uint32_t age = (nowMs - p.heardMs) / 1000;
    m.ageS = age > 0xFFFF ? 0xFFFF : static_cast<uint16_t>(age);
    std::memcpy(m.data, p.bytes, p.n);
    m.dataLen = p.n;
    toPhone(m);
  }
}

size_t MeshNode::imageQueued() const {
  size_t n = 0;
  for (size_t i = 0; i < queueLen_; i++) {
    if (isImageType(queue_[i].bytes[0] & 0x0F)) n++;
  }
  return n;
}

// Pushes STATUS when the queue changed, at most every statusMinIntervalMs, so
// the app can hold image frames back while the board is busy (backpressure).
void MeshNode::maybeSendStatus(uint32_t nowMs) {
  if (phone_ == nullptr || !phone_->connected()) {
    statusSent_ = false;
    return;
  }
  const uint8_t depth = static_cast<uint8_t>(queueLen_);
  const uint8_t images = static_cast<uint8_t>(imageQueued());
  if (statusSent_ && depth == statusDepth_ && images == statusImages_) return;
  if (statusSent_ && !atOrAfter(nowMs, statusAtMs_ + cfg_.statusMinIntervalMs)) return;
  // Nothing image-related to report: don't chatter while only text flows.
  if (!statusSent_ && images == 0) return;
  sendStatus();
  statusSent_ = true;
  statusDepth_ = depth;
  statusImages_ = images;
  statusAtMs_ = nowMs;
}

void MeshNode::sendStatus() {
  const RadioProfile& p = radio_.profile();
  BleMsg m;
  m.kind = BleKind::Status;
  m.queueDepth = static_cast<uint8_t>(queueLen_);
  m.imgQueued = static_cast<uint8_t>(imageQueued());
  m.radio = static_cast<uint8_t>(p.kind);
  m.airRate = p.airRateCode;
  m.maxFrame = p.maxFrame;
  const uint32_t air = p.airtimeMs(p.maxFrame);
  m.airtimeMs = static_cast<uint16_t>(air > 0xFFFF ? 0xFFFF : air);
  m.hasTxStats = true;  // fix 8: power + how much we've transmitted
  m.txPower = radio_.txPowerDbm();
  m.txCount = stats_.txCount;
  const uint64_t airS = stats_.txAirMs / 1000;
  m.airS = airS > 0xFFFFFFFFu ? 0xFFFFFFFFu : static_cast<uint32_t>(airS);
  toPhone(m);
}

void MeshNode::onPhoneMessage(const uint8_t* data, size_t n, uint32_t nowMs) {
  BleMsg m;
  if (decodeBle(data, n, m) != BleError::Ok) return;  // ignore (PROTOCOL §4)
  switch (m.kind) {
    case BleKind::Send: {
      const uint8_t ttl = m.ttl > kTtlCap ? kTtlCap : m.ttl;
      // The phone chooses the msg_id; TX_DONE goes back when the frame has left.
      if (m.type > 0x0F || m.dataLen > kMaxPayload) {
        txDone(m.msgId, TxStatus::Invalid);
        return;
      }
      const uint32_t fullBefore = stats_.queueFull;
      const uint32_t imgQueueBefore = stats_.imageQueueDrops;
      const uint32_t budgetBefore = stats_.imageBudgetDrops;
      const uint32_t busyBefore = stats_.imageBusyDrops;
      if (!originate(m.type, m.dst, m.msgId, m.data, m.dataLen, nowMs, ttl)) {
        TxStatus st = TxStatus::Invalid;
        if (stats_.imageBudgetDrops != budgetBefore || stats_.imageBusyDrops != busyBefore) {
          st = TxStatus::RateLimited;
        } else if (stats_.queueFull != fullBefore || stats_.imageQueueDrops != imgQueueBefore) {
          st = TxStatus::QueueFull;
        }
        txDone(m.msgId, st);
        return;
      }
      queue_[queueLen_ - 1].fromPhone = true;  // originate() appended it
      return;
    }
    case BleKind::GetInfo:
      sendNodeInfo();
      sendNodeName();
      return;
    case BleKind::GetPeers:
      sendPeers(nowMs);
      return;
    case BleKind::SetTtl:
      setDefaultTtl(m.ttl);
      sendNodeInfo();
      return;
    case BleKind::SetRadio:
      // The radio driver switches and saves the rate; STATUS shows the result
      // (the old rate if the switch failed).
      radio_.setAirRate(m.airRate);
      sendStatus();
      return;
    case BleKind::GetStatus:
      sendStatus();
      return;
    case BleKind::SetName:
      setName(m.name);
      return;
    case BleKind::SetPower:
      // A fixed-power radio (E220) ignores it; STATUS shows the real power.
      radio_.setTxPower(m.txPower);
      sendStatus();
      return;
    default:
      return;  // node -> phone kinds: never sent by a phone
  }
}

}  // namespace mesh
