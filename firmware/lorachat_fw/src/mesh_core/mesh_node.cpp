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

MeshNode::MeshNode(const MeshConfig& cfg, Radio& radio, Rng& rng, PhoneLink* phone,
                   MeshObserver* observer)
    : cfg_(cfg), radio_(radio), rng_(rng), phone_(phone), observer_(observer) {
  setDefaultTtl(cfg.defaultTtl);
}

void MeshNode::setDefaultTtl(uint8_t ttl) {
  cfg_.defaultTtl = ttl < 1 ? 1 : (ttl > kMaxTtl ? kMaxTtl : ttl);
}

uint32_t MeshNode::randomIn(uint32_t lo, uint32_t hi) {
  if (hi <= lo) return lo;
  return lo + rng_.next() % (hi - lo + 1);
}

uint32_t MeshNode::airtimeMs(size_t n) const {
  if (cfg_.airRateBps > 0) return 30 + static_cast<uint32_t>(n * 8 * 1000 / cfg_.airRateBps);
  const uint32_t ms = loraAirtimeMs(cfg_.lora, n);
  return ms > 0 ? ms : 30 + static_cast<uint32_t>(n * 8 * 1000 / 2400);
}

uint32_t MeshNode::relayDelay(size_t frameLen, int8_t rssi) {
  if (cfg_.relaySlots == 0) return randomIn(cfg_.relayDelayMinMs, cfg_.relayDelayMaxMs);
  // Radio -> MCU hand-off of the received frame (MeshConfig::rxHandoff*).
  const uint32_t uartMs =
      static_cast<uint32_t>((frameLen + 1) * cfg_.rxHandoffUsPerByte / 1000) + cfg_.rxHandoffMs;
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

bool MeshNode::seen(const DedupeKey& k) const {
  for (size_t i = 0; i < dedupeCount_; i++) {
    const DedupeKey& d = dedupe_[i];
    if (d.src == k.src && d.msgId == k.msgId && d.payloadCrc == k.payloadCrc) return true;
  }
  return false;
}

void MeshNode::remember(const DedupeKey& k) {
  dedupe_[dedupeNext_] = k;
  dedupeNext_ = (dedupeNext_ + 1) % kDedupeCap;
  if (dedupeCount_ < kDedupeCap) dedupeCount_++;
}

// ------------------------------------------------------------------ queue

bool MeshNode::enqueue(const TxItem& item) {
  if (queueLen_ == kQueueCap) {
    // Full: the oldest relay makes room (PLAN §5).
    int oldestRelay = -1;
    for (size_t i = 0; i < queueLen_; i++) {
      if (queue_[i].relay && (oldestRelay < 0 || queue_[i].seq < queue_[oldestRelay].seq)) {
        oldestRelay = static_cast<int>(i);
      }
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
int MeshNode::pickNext(uint32_t nowMs) const {
  int best = -1;
  for (size_t i = 0; i < queueLen_; i++) {
    const TxItem& it = queue_[i];
    if (!atOrAfter(nowMs, it.notBeforeMs)) continue;
    if (!it.relay && budgetMs_ < cfg_.originIntervalMs) continue;
    if (best < 0 || static_cast<int32_t>(it.notBeforeMs - queue_[best].notBeforeMs) < 0 ||
        (it.notBeforeMs == queue_[best].notBeforeMs && it.seq < queue_[best].seq)) {
      best = static_cast<int>(i);
    }
  }
  return best;
}

void MeshNode::tick(uint32_t nowMs) {
  sendStored(nowMs);
  refillTokens(nowMs);
  const int next = pickNext(nowMs);
  if (next < 0) {
    accessPending_ = false;
    return;
  }
  // Channel access (PLAN §5): quiet for quietMs, then a random backoff. Hearing
  // anything during the backoff starts it over.
  if (heardAnything_ && !atOrAfter(nowMs, lastRxMs_ + cfg_.quietMs)) {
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
  if (!radio_.ready()) return;  // AUX LOW: module busy

  TxItem item = queue_[next];
  removeAt(static_cast<size_t>(next));
  accessPending_ = false;
  const bool ok = radio_.transmit(item.bytes, item.n);
  if (!ok) {
    stats_.radioErrors++;
    if (item.fromPhone) txDone(item.msgId, TxStatus::RadioError);
    return;
  }
  if (item.relay) {
    stats_.relayed++;
  } else {
    stats_.originated++;
    budgetMs_ -= cfg_.originIntervalMs;
  }
  if (item.fromPhone) txDone(item.msgId, TxStatus::Sent);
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
  Frame f;
  if (decodeFrame(data, n, f) != FrameError::Ok) {
    stats_.rxBad++;
    return;
  }
  stats_.rxFrames++;
  const DedupeKey key{f.src, f.msgId, payloadCrc(f)};
  if (f.src == cfg_.nodeId || seen(key)) {
    // Our own frame echoed back, or a copy we already handled. A copy of a frame
    // we're about to relay means a neighbour relayed it: maybe we needn't.
    stats_.rxDuplicate++;
    for (size_t i = 0; i < queueLen_; i++) {
      TxItem& it = queue_[i];
      if (it.relay && it.src == key.src && it.msgId == key.msgId &&
          it.payloadCrc == key.payloadCrc) {
        if (++it.heardCopies >= cfg_.suppressAfter) {
          removeAt(i);
          stats_.suppressed++;
        }
        break;
      }
    }
    return;
  }
  remember(key);
  if (observer_ != nullptr) observer_->onHeard(f, rssi, nowMs);

  if (f.type == static_cast<uint8_t>(FrameType::Announce)) cachePeer(data, n, f.src, rssi, nowMs);

  const bool forMe = f.dst == cfg_.nodeId || f.dst == kBroadcastId;
  if (forMe) {
    stats_.delivered++;
    BleMsg m;
    m.kind = BleKind::Recv;
    m.rssi = rssi;
    std::memcpy(m.data, data, n);
    m.dataLen = static_cast<uint8_t>(n);
    if (phone_ != nullptr && phone_->connected()) {
      toPhone(m);
    } else if (f.type == static_cast<uint8_t>(FrameType::RoomMsg) ||
               f.type == static_cast<uint8_t>(FrameType::Dm) ||
               f.type == static_cast<uint8_t>(FrameType::DmAck)) {
      storeFrame(data, n, rssi, nowMs);  // PROTOCOL §4.5: kept for the phone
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
  if (f.dst != cfg_.nodeId && f.ttl > 0) {
    Frame out = f;
    out.ttl = static_cast<uint8_t>(f.ttl - 1);
    TxItem item{};
    item.n = static_cast<uint8_t>(encodeFrame(out, item.bytes, sizeof(item.bytes)));
    if (item.n == 0) return;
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
  slot->used = true;
  slot->src = src;
  slot->rssi = rssi;
  slot->heardMs = nowMs;
  slot->n = static_cast<uint8_t>(n);
  std::memcpy(slot->bytes, data, n);
}

// ------------------------------------------------------------------ originate

bool MeshNode::originate(uint8_t type, uint16_t dst, uint32_t msgId, const uint8_t* payload,
                         uint8_t len, uint32_t nowMs, uint8_t ttl) {
  Frame f;
  f.type = type;
  f.ttl = ttl == 0xFF ? cfg_.defaultTtl : (ttl > kMaxTtl ? kMaxTtl : ttl);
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
  item.relay = false;
  item.fromPhone = false;
  item.msgId = msgId;
  item.src = f.src;
  item.payloadCrc = payloadCrc(f);
  item.notBeforeMs = nowMs;
  item.heardCopies = 0;
  if (!enqueue(item)) return false;
  // Our own frame relayed back to us must not be relayed again.
  remember(DedupeKey{f.src, f.msgId, item.payloadCrc});
  return true;
}

// ------------------------------------------------------------------ phone

void MeshNode::toPhone(const BleMsg& m) {
  if (phone_ == nullptr || !phone_->connected()) return;
  uint8_t buf[kMaxBleMsg];
  const size_t n = encodeBle(m, buf, sizeof(buf));
  if (n > 0) phone_->notify(buf, n);
}

void MeshNode::txDone(uint32_t msgId, TxStatus status) {
  BleMsg m;
  m.kind = BleKind::TxDone;
  m.msgId = msgId;
  m.status = static_cast<uint8_t>(status);
  toPhone(m);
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
  toPhone(m);
}

void MeshNode::applyBoardName(uint32_t owner, const char* name, size_t len) {
  if (len > kMaxBoardName) len = kMaxBoardName;
  std::memcpy(name_, name, len);
  name_[len] = '\0';
  owner_ = len == 0 ? 0 : owner;  // clearing the name frees the board
}

void MeshNode::loadBoardName(uint32_t owner, const char* name) {
  if (name == nullptr) return;
  const size_t len = std::strlen(name);
  if (len > kMaxBoardName) return;
  for (size_t i = 0; i < len; i++) {
    const uint8_t c = static_cast<uint8_t>(name[i]);
    if (c < 0x20 || c == 0x7F) return;
  }
  applyBoardName(owner, name, len);
}

void MeshNode::clearBoardName() {
  applyBoardName(0, "", 0);
  if (observer_ != nullptr) observer_->onBoardNameChanged(owner_, name_);
}

void MeshNode::sendNodeName(NameStatus status) {
  BleMsg m;
  m.kind = BleKind::NodeName;
  m.status = static_cast<uint8_t>(status);
  m.owner = owner_;
  m.nameLen = static_cast<uint8_t>(std::strlen(name_));
  std::memcpy(m.name, name_, m.nameLen + 1);
  toPhone(m);
}

void MeshNode::storeFrame(const uint8_t* data, size_t n, int8_t rssi, uint32_t nowMs) {
  if (n > kMaxFrame) return;
  if (storeLen_ == kStoreCap) {  // full: forget the oldest
    storeHead_ = (storeHead_ + 1) % kStoreCap;
    storeLen_--;
  }
  StoredFrame& s = store_[(storeHead_ + storeLen_) % kStoreCap];
  s.rssi = rssi;
  s.heardMs = nowMs;
  s.n = static_cast<uint8_t>(n);
  std::memcpy(s.bytes, data, n);
  storeLen_++;
}

// Hands stored frames to the phone a few at a time, oldest first, leaving
// room in the BLE buffer for live traffic.
void MeshNode::sendStored(uint32_t nowMs) {
  if (!sendingStored_) return;
  if (phone_ == nullptr || !phone_->connected()) {
    sendingStored_ = false;  // phone left: the rest stay stored
    return;
  }
  while (storeLen_ > 0 && phone_->room() > 4) {
    const StoredFrame& s = store_[storeHead_];
    BleMsg m;
    m.kind = BleKind::Stored;
    m.rssi = s.rssi;
    const uint32_t age = (nowMs - s.heardMs) / 1000;
    m.ageS = age > 0xFFFF ? 0xFFFF : static_cast<uint16_t>(age);
    std::memcpy(m.data, s.bytes, s.n);
    m.dataLen = s.n;
    toPhone(m);
    storeHead_ = (storeHead_ + 1) % kStoreCap;
    storeLen_--;
  }
  if (storeLen_ == 0) sendingStored_ = false;
}

void MeshNode::sendNodeSecurity(NameStatus status) {
  BleMsg m;
  m.kind = BleKind::NodeSecurity;
  m.status = static_cast<uint8_t>(status);
  m.passkeyOn = passkeyOn_ ? 1 : 0;
  m.stored = storeLen_ > 255 ? 255 : static_cast<uint8_t>(storeLen_);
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

void MeshNode::onPhoneMessage(const uint8_t* data, size_t n, uint32_t nowMs) {
  BleMsg m;
  if (decodeBle(data, n, m) != BleError::Ok) return;  // ignore (PROTOCOL §4)
  switch (m.kind) {
    case BleKind::Send: {
      const uint8_t ttl = m.ttl > kMaxTtl ? kMaxTtl : m.ttl;
      // The phone chooses the msg_id; TX_DONE goes back when the frame has left.
      if (m.type > 0x0F || m.dataLen > kMaxPayload) {
        txDone(m.msgId, TxStatus::Invalid);
        return;
      }
      const uint32_t fullBefore = stats_.queueFull;
      if (!originate(m.type, m.dst, m.msgId, m.data, m.dataLen, nowMs, ttl)) {
        txDone(m.msgId,
               stats_.queueFull != fullBefore ? TxStatus::QueueFull : TxStatus::Invalid);
        return;
      }
      queue_[queueLen_ - 1].fromPhone = true;  // originate() appended it
      return;
    }
    case BleKind::GetInfo:
      sendNodeInfo();
      sendNodeName(NameStatus::Ok);
      sendNodeSecurity(NameStatus::Ok);
      return;
    case BleKind::GetStored:
      sendingStored_ = true;
      sendStored(nowMs);
      return;
    case BleKind::SetPasskey:
      // Owner only; a board nobody has named can't be locked (PROTOCOL §4.6).
      if (owner_ == 0 || owner_ != m.owner) {
        sendNodeSecurity(NameStatus::NotOwner);
        return;
      }
      passkeyOn_ = m.passkey != kPasskeyOff;
      sendNodeSecurity(NameStatus::Ok);
      if (observer_ != nullptr) observer_->onPasskeyChanged(m.passkey);
      return;
    case BleKind::SetName:
      // First phone to name the board owns it; only the owner renames or clears
      // it (PROTOCOL §4.4).
      if (owner_ != 0 && owner_ != m.owner) {
        sendNodeName(NameStatus::NotOwner);
        return;
      }
      applyBoardName(m.owner, m.name, m.nameLen);
      if (observer_ != nullptr) observer_->onBoardNameChanged(owner_, name_);
      sendNodeName(NameStatus::Ok);
      return;
    case BleKind::GetPeers:
      sendPeers(nowMs);
      return;
    case BleKind::SetTtl:
      setDefaultTtl(m.ttl);
      sendNodeInfo();
      return;
    default:
      return;  // node -> phone kinds: never sent by a phone
  }
}

}  // namespace mesh
