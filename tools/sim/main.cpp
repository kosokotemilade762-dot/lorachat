// LoRaChat mesh simulator (PLAN.md §10 Phase 3).
//
// Runs N copies of the real mesh_core MeshNode against a simulated E220 radio:
// - nodes on a range graph (random placement or a line);
// - airtime from packet size (2.4 kbps air rate), half duplex;
// - collisions: two packets overlapping at a receiver are both lost (no capture);
// - the E220 hands a packet to the MCU over 9600-baud UART after it's received,
//   and the driver needs a 20 ms gap to see the end of it;
// - every node has a simulated phone running the app's traffic pattern:
//   room messages, DMs with DM_ACK and the app's retries (PLAN §7.2), and
//   optionally thumbnail images in DMs (PROTOCOL.md §3.8): offer (ACKed and
//   retried like a DM), the receiver asks for chunks by bitmap, re-asks for
//   missing ones, gives up after 2 minutes;
// - the air rate (and so every airtime) comes from the firmware's RadioProfile.
// --compare runs the same seed with and without images and checks that text
// delivery and latency stay within budget.
// Reports delivery rate, latency and airtime, and exits 1 below the thresholds
// (CI smoke run). Usage: lorachat_sim --help
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <queue>
#include <random>
#include <set>
#include <string>
#include <vector>

#include "ble_msg.h"
#include "frame.h"
#include "mesh_node.h"
#include "node_id.h"
#include "radio.h"
#include "version.h"

using namespace mesh;

namespace {

struct Options {
  int nodes = 20;
  std::string topology = "random";  // random | line
  double area = 3000;               // random: square side (m)
  double range = 1100;              // radio range (m)
  int minutes = 30;
  double roomEverySec = 120;  // per node, mean (Poisson)
  double dmEverySec = 240;    // per node, mean
  int ttl = 3;
  double linkLoss = 0.02;     // random loss on top of collisions
  uint32_t seed = 1;
  double minRoom = 0;         // thresholds (0 = don't check)
  double minDmAck = 0;
  // MeshConfig knobs, for tuning; defaults are the firmware's.
  int suppressAfter = MeshConfig{}.suppressAfter;
  int relayMinMs = static_cast<int>(MeshConfig{}.relayDelayMinMs);
  int relayMaxMs = static_cast<int>(MeshConfig{}.relayDelayMaxMs);
  int backoffMaxMs = static_cast<int>(MeshConfig{}.backoffMaxMs);
  int relaySlots = MeshConfig{}.relaySlots;
  bool lbt = true;          // model E220 listen-before-talk (REG3 bit 4; on since DECISIONS #53)
  // Air rate and images (DECISIONS #67).
  uint8_t rateCode = kAirRate2k4;
  bool shrinkRange = false;  // higher rates hear less far: range x0.8 per doubling
  double imgEverySec = 0;    // per node, mean (0 = no images)
  int imgBytes = 900;
  bool compare = false;      // run without and with images, same seed
  double maxTextDrop = 0;    // --compare: fail if room or DM delivery drops more (0 = no check)
  double maxLatencyRise = 0; // --compare: fail if room/DM p95 latency rises more (seconds)
  int imgBusyPermille = MeshConfig{}.imageBusyPermille;
  int imgSuppress = MeshConfig{}.imageSuppressAfter;
  int imgBudget = MeshConfig{}.imageBudgetFrames;
};

// ---------------------------------------------------------------- timings
// Airtime and the E220 -> MCU UART hand-off come from the firmware's
// RadioProfile for the chosen air rate (World::profile): at 2.4 kbps a 200-byte
// frame holds the channel for ~0.7 s (PLAN §3), at 9.6 kbps ~0.2 s.

// ---------------------------------------------------------------- world

struct Reception {
  int to;
  uint32_t start, end;
  std::vector<uint8_t> bytes;
  int8_t rssi;
  bool corrupt;
};

struct Delivery {
  uint32_t at;
  int to;
  std::vector<uint8_t> bytes;
  int8_t rssi;
  bool operator>(const Delivery& o) const { return at > o.at; }
};

struct World;

struct SimRadio : Radio {
  World* world = nullptr;
  int index = 0;
  uint32_t txUntil = 0;    // transmitting
  uint32_t busyUntil = 0;  // AUX low while handing a received packet to the MCU
  bool ready() override;
  bool transmit(const uint8_t* d, size_t n) override;
  const RadioProfile& profile() const override;
};

struct XorRng : Rng {
  uint64_t s;
  explicit XorRng(uint64_t seed) : s(seed * 0x9E3779B97F4A7C15ull + 1) {}
  uint32_t next() override {
    s ^= s << 13;
    s ^= s >> 7;
    s ^= s << 17;
    return static_cast<uint32_t>(s >> 11);
  }
};

struct SentMsg {
  int from;
  uint8_t type;
  int dmTo = -1;
  uint32_t sentAt;
  std::set<int> gotBy;
  std::map<int, uint32_t> latency;
  bool acked = false;
};

struct SimPhone;

// One thumbnail, from offer to done (for the report).
struct ImgRecord {
  int from, to;
  uint32_t offeredAt;
  int chunks;
  bool offerArrived = false;
  bool complete = false;
  bool gaveUp = false;
  uint32_t completeAt = 0;
  int requests = 0;
};

struct World {
  Options opt;
  RadioProfile profile;
  // Image traffic draws from its own generator, so turning images on leaves
  // the text traffic exactly the same (a fair --compare).
  std::mt19937 imgRand;
  std::mt19937 lossRand;  // random link loss (separate for the same reason)
  std::map<uint32_t, ImgRecord> images;  // by offer msg_id
  uint64_t imageAirtime = 0;
  uint32_t airtimeMs(size_t n) const { return profile.airtimeMs(n); }
  uint32_t uartOutMs(size_t n) const { return profile.handoffMs(n); }
  std::mt19937 rng;
  std::vector<std::vector<int>> neighbours;
  std::vector<std::vector<int>> rssiTo;
  std::vector<std::unique_ptr<SimRadio>> radios;
  std::vector<std::unique_ptr<XorRng>> rngs;
  std::vector<std::unique_ptr<SimPhone>> phones;
  std::vector<std::unique_ptr<MeshNode>> nodes;
  std::vector<uint16_t> ids;
  std::vector<Reception> receptions;  // ongoing
  std::priority_queue<Delivery, std::vector<Delivery>, std::greater<Delivery>> deliveries;
  std::map<uint32_t, SentMsg> sent;   // by msg_id
  uint32_t now = 0;
  uint64_t airtimeTotal = 0;
  std::vector<uint64_t> airtimeByNode;
  uint32_t collisions = 0;
  uint32_t lost = 0;

  int indexOf(uint16_t id) const {
    for (size_t i = 0; i < ids.size(); i++) {
      if (ids[i] == id) return static_cast<int>(i);
    }
    return -1;
  }

  void startTx(int from, const uint8_t* d, size_t n) {
    const uint32_t air = airtimeMs(n);
    airtimeTotal += air;
    if (isImageType(d[0] & 0x0F)) imageAirtime += air;
    airtimeByNode[from] += air;
    // Half duplex: anything we were receiving is lost.
    for (Reception& r : receptions) {
      if (r.to == from && !r.corrupt) {
        r.corrupt = true;
        collisions++;
      }
    }
    std::uniform_real_distribution<double> u(0, 1);
    for (int to : neighbours[from]) {
      Reception rx{to, now, now + air, std::vector<uint8_t>(d, d + n),
                   static_cast<int8_t>(rssiTo[from][to]), false};
      if (radios[to]->txUntil > now) rx.corrupt = true;  // they're talking
      for (Reception& other : receptions) {
        if (other.to == to && other.end > now) {
          if (!other.corrupt) collisions++;
          other.corrupt = true;
          rx.corrupt = true;
        }
      }
      if (!rx.corrupt && u(lossRand) < opt.linkLoss) {
        rx.corrupt = true;
        lost++;
      }
      receptions.push_back(std::move(rx));
    }
  }

  void finishReceptions() {
    for (size_t i = 0; i < receptions.size();) {
      Reception& r = receptions[i];
      if (r.end > now) {
        i++;
        continue;
      }
      if (!r.corrupt) {
        const uint32_t out = uartOutMs(r.bytes.size());
        SimRadio& radio = *radios[r.to];
        radio.busyUntil = std::max(radio.busyUntil, now + out);
        deliveries.push(Delivery{now + out, r.to, std::move(r.bytes), r.rssi});
      }
      receptions[i] = std::move(receptions.back());
      receptions.pop_back();
    }
  }
};

bool SimRadio::ready() {
  if (world->now < txUntil || world->now < busyUntil) return false;
  if (world->opt.lbt) {
    // LBT: the module holds off while it can hear someone transmitting.
    for (const Reception& r : world->receptions) {
      if (r.to == index && r.end > world->now) return false;
    }
  }
  return true;
}

const RadioProfile& SimRadio::profile() const { return world->profile; }

bool SimRadio::transmit(const uint8_t* d, size_t n) {
  if (!ready()) return false;
  txUntil = world->now + world->airtimeMs(n);
  world->startTx(index, d, n);
  return true;
}

// ---------------------------------------------------------------- phone (app traffic)

// The app's DM behaviour: ACK every new copy of a DM; the sender retries with
// the same msg_id and a fresh payload after 8/20/45/45 s (PLAN §7.2, DECISIONS #37).
struct SimPhone : PhoneLink {
  World* world;
  int index;
  struct Pending {
    uint32_t msgId;
    int to;
    int attempts;
    uint32_t retryAt;
    uint8_t type = static_cast<uint8_t>(FrameType::Dm);  // DM or IMG_OFFER
  };
  std::vector<Pending> pending;
  std::set<uint32_t> seenDms;

  // ---- images (the app's ImageTransfers, PROTOCOL.md §3.8.5)
  struct OutImg {
    uint32_t offerId;
    int to;
    int chunks;
    int size;
    std::vector<int> queue;  // chunk indexes to send
    uint32_t lastActivity;
  };
  struct InImg {
    uint32_t offerId;
    int from;
    int chunks;
    std::vector<bool> got;
    uint32_t loadStart;
    uint32_t stallAt;
    bool done = false;
  };
  struct Flight {
    uint16_t imgId;
    int idx;
    uint32_t timeoutAt;
  };
  std::map<uint16_t, OutImg> outImgs;                 // by img_id (ours)
  std::map<std::pair<int, uint16_t>, InImg> inImgs;   // by (sender, img_id)
  std::map<uint32_t, Flight> inFlight;                // chunk frame msg_id
  uint32_t pumpAt = 0;
  uint8_t boardImgQueued = 0;
  static constexpr int kMaxInFlight = 2;
  static constexpr uint32_t kGiveUpMs = 120000;
  static constexpr uint32_t kSlackMs = 6000;
  static constexpr uint32_t kCacheMs = 600000;
  static constexpr uint32_t kWaits[4] = {8000, 20000, 45000, 45000};

  SimPhone(World* w, int i) : world(w), index(i) {}
  bool connected() const override { return true; }

  void send(uint8_t type, uint16_t dst, uint32_t msgId, const std::vector<uint8_t>& payload) {
    BleMsg m;
    m.kind = BleKind::Send;
    m.type = type;
    m.dst = dst;
    m.ttl = static_cast<uint8_t>(world->opt.ttl);
    m.msgId = msgId;
    std::memcpy(m.data, payload.data(), payload.size());
    m.dataLen = static_cast<uint8_t>(payload.size());
    uint8_t buf[kMaxBleMsg];
    const size_t n = encodeBle(m, buf, sizeof(buf));
    world->nodes[index]->onPhoneMessage(buf, n, world->now);
  }

  std::vector<uint8_t> randomBytes(size_t n, bool image = false) {
    std::uniform_int_distribution<int> b(0, 255);
    std::vector<uint8_t> v(n);
    for (auto& x : v) x = static_cast<uint8_t>(b(image ? world->imgRand : world->rng));
    return v;
  }

  uint32_t frameTimeMs() const { return world->profile.airtimeMs(200) + 250; }
  uint32_t chunkGapMs() const { return 2 * frameTimeMs(); }

  static int chunkCount(int size) { return 1 + (std::max(0, size - 123) + 167) / 168; }
  static int chunkLen(int idx, int size) {
    const int start = 123 + (idx - 1) * 168;
    return std::min(168, size - start);
  }

  void onTxDone(const BleMsg& m) {
    auto it = inFlight.find(m.msgId);
    if (it == inFlight.end()) return;
    const Flight fl = it->second;
    inFlight.erase(it);
    auto o = outImgs.find(fl.imgId);
    if (m.status == static_cast<uint8_t>(TxStatus::QueueFull) ||
        m.status == static_cast<uint8_t>(TxStatus::RateLimited)) {
      if (o != outImgs.end()) o->second.queue.insert(o->second.queue.begin(), fl.idx);
      pumpAt = world->now + (m.status == static_cast<uint8_t>(TxStatus::RateLimited) ? 5000 : 1000);
      return;
    }
    if (o != outImgs.end()) o->second.lastActivity = world->now;
    pump();
  }

  void pump() {
    if (world->now < pumpAt) return;
    for (auto& kv : outImgs) {
      OutImg& o = kv.second;
      while (static_cast<int>(inFlight.size()) < kMaxInFlight && !o.queue.empty()) {
        // A refusal (TX_DONE inside send()) sets pumpAt: stop until then.
        if (world->now < pumpAt) return;
        if (boardImgQueued >= kMaxInFlight && !inFlight.empty()) return;
        const int idx = o.queue.front();
        o.queue.erase(o.queue.begin());
        std::vector<uint8_t> payload = randomBytes(3 + chunkLen(idx, o.size) + 16, true);
        payload[0] = kv.first >> 8;
        payload[1] = kv.first & 0xFF;
        payload[2] = static_cast<uint8_t>(idx);
        const uint32_t id = world->nodes[index]->randomMsgId();
        inFlight[id] = Flight{kv.first, idx, world->now + 8 * frameTimeMs() + 5000};
        send(static_cast<uint8_t>(FrameType::ImgChunk), world->ids[o.to], id, payload);
      }
    }
  }

  void sendImgReq(int from, uint16_t imgId, const std::vector<bool>* want, int chunks) {
    std::vector<uint8_t> payload(4 + 2 + (chunks + 7) / 8 + 8, 0);
    payload[4] = imgId >> 8;
    payload[5] = imgId & 0xFF;
    if (want != nullptr) {
      for (int i = 1; i < chunks; i++) {
        if ((*want)[i]) payload[6 + i / 8] |= 0x80 >> (i % 8);
      }
    }
    send(static_cast<uint8_t>(FrameType::ImgReq), world->ids[from],
         world->nodes[index]->randomMsgId(), payload);
  }

  void requestMissing(InImg& img, uint16_t imgId) {
    std::vector<bool> want(img.chunks, false);
    int missing = 0;
    for (int i = 1; i < img.chunks; i++) {
      if (!img.got[i]) {
        want[i] = true;
        missing++;
      }
    }
    sendImgReq(img.from, imgId, &want, img.chunks);
    world->images[img.offerId].requests++;
    img.stallAt = world->now + missing * chunkGapMs() + kSlackMs;
  }

  void finishImage(InImg& img, uint16_t imgId, bool complete) {
    img.done = true;
    ImgRecord& rec = world->images[img.offerId];
    if (complete) {
      rec.complete = true;
      rec.completeAt = world->now;
    } else {
      rec.gaveUp = true;
    }
    if (img.chunks > 1) sendImgReq(img.from, imgId, nullptr, img.chunks);  // "done"
  }

  void notify(const uint8_t* d, size_t n) override {
    BleMsg m;
    if (decodeBle(d, n, m) != BleError::Ok) return;
    if (m.kind == BleKind::TxDone) {
      onTxDone(m);
      return;
    }
    if (m.kind == BleKind::Status) {
      boardImgQueued = m.imgQueued;
      pump();
      return;
    }
    if (m.kind != BleKind::Recv) return;
    Frame f;
    if (decodeFrame(m.data, m.dataLen, f) != FrameError::Ok) return;
    auto it = world->sent.find(f.msgId);
    const auto type = static_cast<FrameType>(f.type);
    const int fromIdx = world->indexOf(f.src);
    if (type == FrameType::ImgOffer && f.dst == world->ids[index]) {
      // Sim stand-in for the encrypted offer: img_id and chunk count in clear.
      const uint16_t imgId = static_cast<uint16_t>(f.payload[4] << 8 | f.payload[5]);
      const int chunks = f.payload[6];
      const uint32_t copyKey = f.msgId ^ (f.payload[f.len - 1] << 24 | f.payload[f.len - 2] << 16);
      if (seenDms.insert(copyKey).second) {
        std::vector<uint8_t> ack(16, 0);
        ack[4] = f.msgId >> 24;
        ack[5] = (f.msgId >> 16) & 0xFF;
        ack[6] = (f.msgId >> 8) & 0xFF;
        ack[7] = f.msgId & 0xFF;
        send(static_cast<uint8_t>(FrameType::DmAck), f.src, world->nodes[index]->randomMsgId(), ack);
      }
      const auto key = std::make_pair(fromIdx, imgId);
      if (inImgs.count(key) == 0) {
        world->images[f.msgId].offerArrived = true;
        InImg img{f.msgId, fromIdx, chunks, std::vector<bool>(chunks, false), world->now, 0};
        img.got[0] = true;
        inImgs[key] = img;
        if (chunks == 1) {
          finishImage(inImgs[key], imgId, true);
        } else {
          requestMissing(inImgs[key], imgId);  // the user taps right away
        }
      }
      return;
    }
    if (type == FrameType::ImgChunk && f.dst == world->ids[index] && f.len >= 20) {
      const uint16_t imgId = static_cast<uint16_t>(f.payload[0] << 8 | f.payload[1]);
      const int idx = f.payload[2];
      auto in = inImgs.find(std::make_pair(fromIdx, imgId));
      if (in == inImgs.end() || in->second.done || idx >= in->second.chunks) return;
      InImg& img = in->second;
      if (img.got[idx]) return;
      img.got[idx] = true;
      if (std::all_of(img.got.begin(), img.got.end(), [](bool b) { return b; })) {
        finishImage(img, imgId, true);
      } else {
        int missing = 0;
        for (bool g : img.got) missing += g ? 0 : 1;
        img.stallAt = world->now + missing * chunkGapMs() + kSlackMs;
      }
      return;
    }
    if (type == FrameType::ImgReq && f.dst == world->ids[index] && f.len >= 15) {
      const uint16_t imgId = static_cast<uint16_t>(f.payload[4] << 8 | f.payload[5]);
      auto o = outImgs.find(imgId);
      if (o == outImgs.end()) return;
      const size_t bmLen = f.len - 14;
      bool any = false;
      for (int i = 1; i < o->second.chunks && static_cast<size_t>(i / 8) < bmLen; i++) {
        if ((f.payload[6 + i / 8] & (0x80 >> (i % 8))) == 0) continue;
        any = true;
        auto& q = o->second.queue;
        bool queued = std::find(q.begin(), q.end(), i) != q.end();
        for (const auto& fl : inFlight) queued = queued || (fl.second.imgId == imgId && fl.second.idx == i);
        if (!queued) q.push_back(i);
      }
      o->second.lastActivity = world->now;
      if (!any) {
        outImgs.erase(o);  // "done"
        return;
      }
      pump();
      return;
    }
    if (type == FrameType::RoomMsg && it != world->sent.end()) {
      if (it->second.gotBy.insert(index).second) {
        it->second.latency[index] = world->now - it->second.sentAt;
      }
    } else if (type == FrameType::Dm && f.dst == world->ids[index]) {
      if (it != world->sent.end() && it->second.gotBy.insert(index).second) {
        it->second.latency[index] = world->now - it->second.sentAt;
      }
      // ACK each new copy (the app dedupes copies by nonce; here by payload).
      const uint32_t copyKey = f.msgId ^ (f.payload[f.len - 1] << 24 | f.payload[f.len - 2] << 16);
      if (seenDms.insert(copyKey).second) {
        std::vector<uint8_t> ack(16, 0);
        ack[4] = f.msgId >> 24;
        ack[5] = (f.msgId >> 16) & 0xFF;
        ack[6] = (f.msgId >> 8) & 0xFF;
        ack[7] = f.msgId & 0xFF;
        send(static_cast<uint8_t>(FrameType::DmAck), f.src,
             world->nodes[index]->randomMsgId(), ack);
      }
    } else if (type == FrameType::DmAck && f.dst == world->ids[index] && f.len == 16) {
      const uint32_t acked = static_cast<uint32_t>(f.payload[4]) << 24 |
                             static_cast<uint32_t>(f.payload[5]) << 16 |
                             static_cast<uint32_t>(f.payload[6]) << 8 | f.payload[7];
      auto s = world->sent.find(acked);
      if (s != world->sent.end() && s->second.from == index) s->second.acked = true;
      pending.erase(std::remove_if(pending.begin(), pending.end(),
                                   [&](const Pending& p) { return p.msgId == acked; }),
                    pending.end());
    }
  }

  void sendRoom() {
    std::uniform_int_distribution<int> text(10, 100);
    const uint32_t id = world->nodes[index]->randomMsgId();
    world->sent[id] = SentMsg{index, static_cast<uint8_t>(FrameType::RoomMsg), -1, world->now, {}, {}, false};
    send(static_cast<uint8_t>(FrameType::RoomMsg), kBroadcastId, id,
         randomBytes(2 + 12 + 8 + text(world->rng) + 16));
  }

  void sendImage(int to) {
    const int size = world->opt.imgBytes;
    const int chunks = chunkCount(size);
    uint16_t imgId = static_cast<uint16_t>(world->imgRand() & 0xFFFF);
    while (outImgs.count(imgId)) imgId++;
    const uint32_t id = world->nodes[index]->randomMsgId();
    world->images[id] = ImgRecord{index, to, world->now, chunks};
    OutImg o{id, to, chunks, size, {}, world->now};
    outImgs[imgId] = o;
    pending.push_back(Pending{id, to, 1, world->now + kWaits[0], static_cast<uint8_t>(FrameType::ImgOffer)});
    transmitOffer(id, to, imgId, chunks, size);
  }

  void transmitOffer(uint32_t id, int to, uint16_t imgId, int chunks, int size) {
    // to_user(4) nonce(12) [offer plaintext 32 + chunk 0] tag(16)
    std::vector<uint8_t> payload = randomBytes(4 + 12 + 32 + std::min(size, 123) + 16, true);
    payload[4] = imgId >> 8;
    payload[5] = imgId & 0xFF;
    payload[6] = static_cast<uint8_t>(chunks);
    send(static_cast<uint8_t>(FrameType::ImgOffer), world->ids[to], id, payload);
  }

  void sendDm(int to) {
    const uint32_t id = world->nodes[index]->randomMsgId();
    world->sent[id] = SentMsg{index, static_cast<uint8_t>(FrameType::Dm), to, world->now, {}, {}, false};
    pending.push_back(Pending{id, to, 1, world->now + kWaits[0]});
    transmitDm(id, to);
  }

  void transmitDm(uint32_t id, int to) {
    std::uniform_int_distribution<int> text(10, 100);
    send(static_cast<uint8_t>(FrameType::Dm), world->ids[to], id,
         randomBytes(4 + 12 + 8 + text(world->rng) + 16));  // fresh nonce = new bytes
  }

  void tick() {
    for (Pending& p : pending) {
      if (world->now < p.retryAt) continue;
      if (p.attempts >= 4) {
        p.retryAt = UINT32_MAX;  // failed
        continue;
      }
      p.retryAt = world->now + kWaits[p.attempts];
      p.attempts++;
      if (p.type == static_cast<uint8_t>(FrameType::ImgOffer)) {
        for (const auto& kv : outImgs) {
          if (kv.second.offerId == p.msgId) {
            transmitOffer(p.msgId, p.to, kv.first, kv.second.chunks, kv.second.size);
          }
        }
      } else {
        transmitDm(p.msgId, p.to);
      }
    }
    // Images: chunk frames whose TX_DONE never came, stalled transfers, expiry.
    for (auto it = inFlight.begin(); it != inFlight.end();) {
      if (world->now >= it->second.timeoutAt) {
        it = inFlight.erase(it);
      } else {
        ++it;
      }
    }
    if (pumpAt != 0 && world->now >= pumpAt) {
      pumpAt = 0;
      pump();
    }
    for (auto& kv : inImgs) {
      InImg& img = kv.second;
      if (img.done) continue;
      if (world->now - img.loadStart >= kGiveUpMs) {
        finishImage(img, kv.first.second, false);
      } else if (world->now >= img.stallAt) {
        requestMissing(img, kv.first.second);
      }
    }
    for (auto it = outImgs.begin(); it != outImgs.end();) {
      if (world->now - it->second.lastActivity > kCacheMs) {
        it = outImgs.erase(it);
      } else {
        ++it;
      }
    }
  }
};

constexpr uint32_t SimPhone::kWaits[4];

// ---------------------------------------------------------------- topology

bool buildGraph(World& w) {
  const int n = w.opt.nodes;
  std::vector<double> x(n), y(n);
  std::uniform_real_distribution<double> pos(0, w.opt.area);
  for (int i = 0; i < n; i++) {
    if (w.opt.topology == "line") {
      x[i] = i * w.opt.range * 0.9;  // each node hears only its neighbours
      y[i] = 0;
    } else {
      x[i] = pos(w.rng);
      y[i] = pos(w.rng);
    }
  }
  w.neighbours.assign(n, {});
  w.rssiTo.assign(n, std::vector<int>(n, 0));
  for (int a = 0; a < n; a++) {
    for (int b = 0; b < n; b++) {
      if (a == b) continue;
      const double d = std::hypot(x[a] - x[b], y[a] - y[b]);
      if (d <= w.opt.range) {
        w.neighbours[a].push_back(b);
        // Rough path loss: -60 dBm nearby down to about -120 at the edge.
        w.rssiTo[a][b] = static_cast<int>(-60 - 60 * (d / w.opt.range));
      }
    }
  }
  // Every pair must be reachable within ttl+1 hops, or the test is unfair.
  for (int s = 0; s < n; s++) {
    std::vector<int> dist(n, -1);
    std::queue<int> q;
    dist[s] = 0;
    q.push(s);
    while (!q.empty()) {
      const int u = q.front();
      q.pop();
      for (int v : w.neighbours[u]) {
        if (dist[v] < 0) {
          dist[v] = dist[u] + 1;
          q.push(v);
        }
      }
    }
    for (int d : dist) {
      if (d < 0 || d > w.opt.ttl + 1) return false;
    }
  }
  return true;
}

void usage() {
  std::printf(
      "lorachat_sim [options]\n"
      "  --nodes N          (20)       --topology random|line (random)\n"
      "  --area M           (3000)     --range M (1100)\n"
      "  --minutes N        (30)       --ttl N (3)\n"
      "  --room-every S     (120)      --dm-every S (240)   per node, average\n"
      "  --loss P           (0.02)     --seed N (1)\n"
      "  --min-room F       (0)        --min-dm-ack F (0)   fail (exit 1) below these\n"
      "  tuning (defaults = firmware): --suppress N --relay-min MS --relay-max MS --backoff MS\n"
      "                              --slots N (0 = continuous random delay)\n"
      "  --no-lbt           model the radio without listen-before-talk (the old config)\n"
      "  images (DECISIONS #67):\n"
      "  --rate KBPS        (2.4)      E220 air rate: 2.4 | 4.8 | 9.6 | 19.2\n"
      "  --shrink-range                higher rates hear less far (range x0.8 per doubling)\n"
      "  --img-every S      (0 = off)  per node, average; each to a random node\n"
      "  --img-bytes B      (900)      thumbnail size\n"
      "  --compare                     run without images, then with; same seed\n"
      "  --max-text-drop F  (0)        --compare: fail if room or DM delivery drops by more\n"
      "  --max-latency-rise S (0)      --compare: fail if room or DM p95 latency rises by more\n"
      "  tuning (defaults = firmware): --img-busy PERMILLE (0 = gate off) --img-suppress N\n"
      "                              --img-budget FRAMES (per source per 2 min)\n");
}

bool parse(int argc, char** argv, Options& o) {
  for (int i = 1; i < argc; i++) {
    const std::string a = argv[i];
    auto val = [&](double& out) {
      if (i + 1 >= argc) return false;
      out = std::atof(argv[++i]);
      return true;
    };
    double v = 0;
    if (a == "--help" || a == "-h") {
      usage();
      std::exit(0);
    } else if (a == "--lbt") {
      o.lbt = true;  // the default; kept so old command lines still work
    } else if (a == "--no-lbt") {
      o.lbt = false;
    } else if (a == "--topology" && i + 1 < argc) {
      o.topology = argv[++i];
    } else if (a == "--shrink-range") {
      o.shrinkRange = true;
    } else if (a == "--compare") {
      o.compare = true;
    } else if (a == "--rate" && i + 1 < argc) {
      const std::string r = argv[++i];
      if (r == "2.4") o.rateCode = kAirRate2k4;
      else if (r == "4.8") o.rateCode = kAirRate4k8;
      else if (r == "9.6") o.rateCode = kAirRate9k6;
      else if (r == "19.2") o.rateCode = kAirRate19k2;
      else return false;
    } else if (val(v)) {
      if (a == "--nodes") o.nodes = static_cast<int>(v);
      else if (a == "--area") o.area = v;
      else if (a == "--range") o.range = v;
      else if (a == "--minutes") o.minutes = static_cast<int>(v);
      else if (a == "--room-every") o.roomEverySec = v;
      else if (a == "--dm-every") o.dmEverySec = v;
      else if (a == "--ttl") o.ttl = static_cast<int>(v);
      else if (a == "--loss") o.linkLoss = v;
      else if (a == "--seed") o.seed = static_cast<uint32_t>(v);
      else if (a == "--min-room") o.minRoom = v;
      else if (a == "--min-dm-ack") o.minDmAck = v;
      else if (a == "--suppress") o.suppressAfter = static_cast<int>(v);
      else if (a == "--relay-min") o.relayMinMs = static_cast<int>(v);
      else if (a == "--relay-max") o.relayMaxMs = static_cast<int>(v);
      else if (a == "--backoff") o.backoffMaxMs = static_cast<int>(v);
      else if (a == "--slots") o.relaySlots = static_cast<int>(v);
      else if (a == "--img-every") o.imgEverySec = v;
      else if (a == "--img-bytes") o.imgBytes = static_cast<int>(v);
      else if (a == "--max-text-drop") o.maxTextDrop = v;
      else if (a == "--max-latency-rise") o.maxLatencyRise = v;
      else if (a == "--img-busy") o.imgBusyPermille = static_cast<int>(v);
      else if (a == "--img-suppress") o.imgSuppress = static_cast<int>(v);
      else if (a == "--img-budget") o.imgBudget = static_cast<int>(v);
      else return false;
    } else {
      return false;
    }
  }
  return o.nodes >= 2 && o.ttl >= 0 && o.ttl <= 7 && o.imgBytes >= 1 &&
         o.imgBytes <= static_cast<int>(kMaxImageBytes);
}

double percentile(std::vector<uint32_t> v, double p) {
  if (v.empty()) return 0;
  std::sort(v.begin(), v.end());
  return v[static_cast<size_t>(p * (v.size() - 1))];
}

struct Results {
  bool ok = false;  // graph built
  double roomRate = 0, dmRate = 0, ackRate = 0;
  double roomAvg = 0, roomP95 = 0, dmAvg = 0, dmP95 = 0;  // seconds
  uint32_t rooms = 0, dms = 0;
  double airtimePct = 0, busiestPct = 0, imageAirPct = 0;
  uint32_t imgs = 0, imgOfferArrived = 0, imgComplete = 0, imgGaveUp = 0;
  double imgAvg = 0, imgP95 = 0;  // offer sent -> image complete, seconds
  double imgRequests = 0;         // average IMG_REQ per image
  MeshStats sum;
  uint32_t collisions = 0, lost = 0;
  double degree = 0;
};

Results runOnce(const Options& opt) {
  Results res;
  World w;
  w.opt = opt;
  w.profile = e220Profile(opt.rateCode);
  if (opt.shrinkRange) {
    // ~3 dB less sensitivity per doubling of the rate; with a path-loss
    // exponent of ~3 that's ~0.8x the range.
    w.opt.range *= std::pow(0.8, static_cast<double>(opt.rateCode));
  }
  w.rng.seed(w.opt.seed);
  w.imgRand.seed(w.opt.seed * 104729 + 7);
  w.lossRand.seed(w.opt.seed * 15485863 + 3);
  int attempts = 0;
  while (!buildGraph(w)) {
    if (++attempts > 1000) return res;
  }
  res.ok = true;
  const int n = w.opt.nodes;
  w.airtimeByNode.assign(n, 0);
  for (int i = 0; i < n; i++) {
    uint8_t mac[6] = {0x02, 0, 0, 0, static_cast<uint8_t>(0x10 + i), static_cast<uint8_t>(i * 7 + 1)};
    w.ids.push_back(nodeIdFromMac(mac));
    auto radio = std::make_unique<SimRadio>();
    radio->world = &w;
    radio->index = i;
    w.radios.push_back(std::move(radio));
    w.rngs.push_back(std::make_unique<XorRng>(w.opt.seed * 1000 + i));
    w.phones.push_back(std::make_unique<SimPhone>(&w, i));
    MeshConfig cfg;
    cfg.nodeId = w.ids[i];
    cfg.defaultTtl = static_cast<uint8_t>(w.opt.ttl);
    cfg.fwVersion = kFirmwareVersion;
    cfg.suppressAfter = static_cast<uint8_t>(w.opt.suppressAfter);
    cfg.relayDelayMinMs = static_cast<uint32_t>(w.opt.relayMinMs);
    cfg.relayDelayMaxMs = static_cast<uint32_t>(w.opt.relayMaxMs);
    cfg.backoffMaxMs = static_cast<uint32_t>(w.opt.backoffMaxMs);
    cfg.relaySlots = static_cast<uint8_t>(w.opt.relaySlots);
    cfg.imageBusyPermille = static_cast<uint16_t>(w.opt.imgBusyPermille);
    cfg.imageSuppressAfter = static_cast<uint8_t>(w.opt.imgSuppress);
    cfg.imageBudgetFrames = static_cast<uint8_t>(w.opt.imgBudget);
    w.nodes.push_back(std::make_unique<MeshNode>(cfg, *w.radios[i], *w.rngs[i], w.phones[i].get()));
  }

  // Poisson traffic; the last minute only drains (images: the last 3 minutes,
  // so every transfer can finish or give up).
  const uint32_t end = static_cast<uint32_t>(w.opt.minutes) * 60000;
  const uint32_t stopSending = end > 60000 ? end - 60000 : end;
  const uint32_t stopImages = end > 180000 ? end - 180000 : 0;
  std::exponential_distribution<double> roomGap(1.0 / (w.opt.roomEverySec * 1000));
  std::exponential_distribution<double> dmGap(1.0 / (w.opt.dmEverySec * 1000));
  const bool images = w.opt.imgEverySec > 0;
  std::exponential_distribution<double> imgGap(images ? 1.0 / (w.opt.imgEverySec * 1000) : 1.0);
  std::vector<double> nextRoom(n), nextDm(n), nextImg(n);
  // The text schedule (when, and to whom) has its own generator too.
  std::mt19937 sched(w.opt.seed * 2654435761u + 11);
  for (int i = 0; i < n; i++) {
    nextRoom[i] = roomGap(sched);
    nextDm[i] = dmGap(sched);
  }
  // Image draws come from their own generator, so turning images on doesn't
  // change the text traffic (same messages at the same times).
  std::mt19937 imgRng(w.opt.seed * 7919 + 1);
  for (int i = 0; i < n; i++) nextImg[i] = images ? imgGap(imgRng) : 1e18;
  std::uniform_int_distribution<int> pick(0, n - 1);

  for (w.now = 0; w.now < end; w.now++) {
    w.finishReceptions();
    while (!w.deliveries.empty() && w.deliveries.top().at <= w.now) {
      Delivery d = w.deliveries.top();
      w.deliveries.pop();
      w.nodes[d.to]->onRadioPacket(d.bytes.data(), d.bytes.size(), d.rssi, w.now);
    }
    for (int i = 0; i < n; i++) {
      if (w.now < stopSending) {
        if (w.now >= nextRoom[i]) {
          w.phones[i]->sendRoom();
          nextRoom[i] += roomGap(sched);
        }
        if (w.now >= nextDm[i]) {
          int to = pick(sched);
          while (to == i) to = pick(sched);
          w.phones[i]->sendDm(to);
          nextDm[i] += dmGap(sched);
        }
      }
      if (images && w.now < stopImages && w.now >= nextImg[i]) {
        int to = static_cast<int>(imgRng() % n);
        while (to == i) to = static_cast<int>(imgRng() % n);
        w.phones[i]->sendImage(to);
        nextImg[i] += imgGap(imgRng);
      }
      w.phones[i]->tick();
      w.nodes[i]->tick(w.now);
    }
  }

  // ---------------------------------------------------------------- results
  uint64_t roomExpected = 0, roomGot = 0;
  uint32_t dmGot = 0, dmAcked = 0;
  std::vector<uint32_t> roomLat, dmLat, imgLat;
  for (const auto& kv : w.sent) {
    const SentMsg& s = kv.second;
    if (s.type == static_cast<uint8_t>(FrameType::RoomMsg)) {
      res.rooms++;
      roomExpected += n - 1;
      roomGot += s.gotBy.size();
      for (const auto& l : s.latency) roomLat.push_back(l.second);
    } else if (s.type == static_cast<uint8_t>(FrameType::Dm)) {
      res.dms++;
      if (s.gotBy.count(s.dmTo) != 0) {
        dmGot++;
        dmLat.push_back(s.latency.at(s.dmTo));
      }
      if (s.acked) dmAcked++;
    }
  }
  uint64_t requests = 0;
  for (const auto& kv : w.images) {
    const ImgRecord& r = kv.second;
    res.imgs++;
    res.imgOfferArrived += r.offerArrived;
    res.imgGaveUp += r.gaveUp;
    requests += r.requests;
    if (r.complete) {
      res.imgComplete++;
      imgLat.push_back(r.completeAt - r.offeredAt);
    }
  }
  for (const auto& node : w.nodes) {
    const MeshStats& s = node->stats();
    res.sum.relayed += s.relayed;
    res.sum.suppressed += s.suppressed;
    res.sum.queueDrops += s.queueDrops;
    res.sum.queueFull += s.queueFull;
    res.sum.originated += s.originated;
    res.sum.rxDuplicate += s.rxDuplicate;
    res.sum.imageBudgetDrops += s.imageBudgetDrops;
    res.sum.imageQueueDrops += s.imageQueueDrops;
    res.sum.imageBusyDrops += s.imageBusyDrops;
  }
  int degreeSum = 0;
  for (const auto& nb : w.neighbours) degreeSum += static_cast<int>(nb.size());
  auto avg = [](const std::vector<uint32_t>& v) {
    if (v.empty()) return 0.0;
    uint64_t t = 0;
    for (uint32_t x : v) t += x;
    return static_cast<double>(t) / v.size() / 1000;
  };
  res.degree = static_cast<double>(degreeSum) / n;
  res.roomRate = roomExpected ? static_cast<double>(roomGot) / roomExpected : 1;
  res.dmRate = res.dms ? static_cast<double>(dmGot) / res.dms : 1;
  res.ackRate = res.dms ? static_cast<double>(dmAcked) / res.dms : 1;
  res.roomAvg = avg(roomLat);
  res.roomP95 = percentile(roomLat, 0.95) / 1000;
  res.dmAvg = avg(dmLat);
  res.dmP95 = percentile(dmLat, 0.95) / 1000;
  res.imgAvg = avg(imgLat);
  res.imgP95 = percentile(imgLat, 0.95) / 1000;
  res.imgRequests = res.imgs ? static_cast<double>(requests) / res.imgs : 0;
  const uint64_t busiest = *std::max_element(w.airtimeByNode.begin(), w.airtimeByNode.end());
  res.airtimePct = 100.0 * w.airtimeTotal / n / end;
  res.busiestPct = 100.0 * busiest / end;
  res.imageAirPct = w.airtimeTotal ? 100.0 * w.imageAirtime / w.airtimeTotal : 0;
  res.collisions = w.collisions;
  res.lost = w.lost;
  return res;
}

const char* rateName(uint8_t code) {
  switch (code) {
    case kAirRate4k8: return "4.8";
    case kAirRate9k6: return "9.6";
    case kAirRate19k2: return "19.2";
    default: return "2.4";
  }
}

void report(const Options& o, const Results& r, const char* label) {
  std::printf("LoRaChat mesh sim%s | fw %s | %d nodes (%s, avg %.1f neighbours) | ttl %d | %s kbps"
              " (200 B frame %u ms) | %d min | seed %u\n",
              label, kFirmwareVersion, o.nodes, o.topology.c_str(), r.degree, o.ttl,
              rateName(o.rateCode), e220Profile(o.rateCode).airtimeMs(200), o.minutes, o.seed);
  std::printf("  room messages : %u sent, reached %.1f%% of recipients, latency avg %.2f s, p95 %.2f s\n",
              r.rooms, 100 * r.roomRate, r.roomAvg, r.roomP95);
  std::printf("  DMs           : %u sent, delivered %.1f%%, ACK back %.1f%% (with app retries), latency avg %.2f s, p95 %.2f s\n",
              r.dms, 100 * r.dmRate, 100 * r.ackRate, r.dmAvg, r.dmP95);
  if (r.imgs > 0) {
    std::printf("  thumbnails    : %u sent (%d B), offer arrived %.1f%%, complete %.1f%%, gave up %u, "
                "offer-to-image avg %.1f s, p95 %.1f s, %.1f requests each\n",
                r.imgs, o.imgBytes, 100.0 * r.imgOfferArrived / r.imgs,
                100.0 * r.imgComplete / r.imgs, r.imgGaveUp, r.imgAvg, r.imgP95, r.imgRequests);
  }
  std::printf("  airtime       : %.1f%% of the time on air per node (avg), busiest node %.1f%%%s\n",
              r.airtimePct, r.busiestPct,
              r.imgs > 0 ? "" : "");
  if (r.imgs > 0) std::printf("                  %.1f%% of all airtime was image frames\n", r.imageAirPct);
  std::printf("  mesh          : %u originated, %u relayed, %u relays suppressed, %u duplicates dropped\n",
              r.sum.originated, r.sum.relayed, r.sum.suppressed, r.sum.rxDuplicate);
  std::printf("  losses        : %u collisions, %u random link losses, %u relays dropped (queue full), %u sends refused\n",
              r.collisions, r.lost, r.sum.queueDrops, r.sum.queueFull);
  if (r.imgs > 0) {
    std::printf("                  image frames: %u over budget, %u no room in queue, %u channel busy\n",
                r.sum.imageBudgetDrops, r.sum.imageQueueDrops, r.sum.imageBusyDrops);
  }
}

}  // namespace

int main(int argc, char** argv) {
  Options opt;
  if (!parse(argc, argv, opt)) {
    usage();
    return 2;
  }
  bool ok = true;
  Results base;
  if (opt.compare) {
    Options noImg = opt;
    noImg.imgEverySec = 0;
    base = runOnce(noImg);
    if (!base.ok) {
      std::printf("Couldn't place %d nodes so that all are within %d hops; widen --range.\n",
                  opt.nodes, opt.ttl + 1);
      return 2;
    }
    report(noImg, base, " [text only]");
  }
  const Results r = runOnce(opt);
  if (!r.ok) {
    std::printf("Couldn't place %d nodes so that all are within %d hops; widen --range.\n",
                opt.nodes, opt.ttl + 1);
    return 2;
  }
  report(opt, r, opt.compare ? " [text + thumbnails]" : "");

  if (opt.compare) {
    const double roomDrop = base.roomRate - r.roomRate, dmDrop = base.ackRate - r.ackRate;
    const double roomRise = r.roomP95 - base.roomP95, dmRise = r.dmP95 - base.dmP95;
    std::printf("  effect of images on text: room delivery %+.1f pts, DM ACK %+.1f pts, "
                "room p95 %+.2f s, DM p95 %+.2f s\n",
                -100 * roomDrop, -100 * dmDrop, roomRise, dmRise);
    if (opt.maxTextDrop > 0 && (roomDrop > opt.maxTextDrop || dmDrop > opt.maxTextDrop)) {
      std::printf("FAIL: text delivery dropped more than %.1f pts\n", 100 * opt.maxTextDrop);
      ok = false;
    }
    if (opt.maxLatencyRise > 0 && (roomRise > opt.maxLatencyRise || dmRise > opt.maxLatencyRise)) {
      std::printf("FAIL: text p95 latency rose more than %.1f s\n", opt.maxLatencyRise);
      ok = false;
    }
  }
  if (opt.minRoom > 0 && r.roomRate < opt.minRoom) {
    std::printf("FAIL: room delivery %.1f%% < %.1f%%\n", 100 * r.roomRate, 100 * opt.minRoom);
    ok = false;
  }
  if (opt.minDmAck > 0 && r.ackRate < opt.minDmAck) {
    std::printf("FAIL: DM ACK rate %.1f%% < %.1f%%\n", 100 * r.ackRate, 100 * opt.minDmAck);
    ok = false;
  }
  const bool checked = opt.minRoom > 0 || opt.minDmAck > 0 || opt.maxTextDrop > 0 || opt.maxLatencyRise > 0;
  if (ok && checked) std::printf("PASS\n");
  return ok ? 0 : 1;
}
