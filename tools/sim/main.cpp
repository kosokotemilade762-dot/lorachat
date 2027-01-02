// LoRaChat mesh simulator (PLAN.md §10 Phase 3).
//
// Runs N copies of the real mesh_core MeshNode against a simulated radio
// (RAK3172 LoRa presets by default, or the E220 with --radio e220):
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
// - the air rate (and so every airtime) comes from the firmware's RadioProfile;
// - phones ANNOUNCE on start and then every 10 min, slower when many peers are
//   heard (the app's adaptive interval, DECISIONS #72); the first one and every
//   third regular one are signed, so three times as long (DECISIONS #110);
// - --groups G splits the phones into G groups: room messages and DMs stay in
//   a group, the app drops other groups' messages, boards relay everything.
// Crowd checks (fix 2/5/6/7): --max-tx-per-msg, --max-busy, --max-relays,
// --min-dm.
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

// Only phones know this type: to a board it's one it doesn't know (PROTOCOL.md §3.11).
constexpr uint8_t kLocList = 11;
// An envelope for somebody else (§3.10), here for people on the internet (§8.4).
constexpr uint8_t kBridged = 10;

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
  std::string radio = "rak";  // rak (RAK3172 presets) | e220
  int lbt = 1;  // listen-before-talk: E220 LBT (DECISIONS #53), RAK3172 AT+CAD=1 (#72)
  int groups = 1;             // phones split into this many groups
  bool announce = true;       // phones send ANNOUNCE
  bool roomAcks = true;       // phones ACK room texts and retry them (PROTOCOL §5.11)
  int roomAckTarget = 6;      // expected ACKers: each ACKs with p = min(1, target / direct neighbours)
  int roomAckHops = 0;        // only receivers this many relays away ACK (0 = direct only)
  double maxTxPerMsg = 0;     // fail if transmissions per originated frame exceed (0 = off)
  double maxBusy = 0;         // fail if the busiest node hears the channel busy more (%)
  int maxRelays = -1;         // fail if more relays were queued (-1 = off)
  double minDm = 0;           // fail if DM delivery (first copy) is lower
  // Air rate and images (DECISIONS #67).
  int rateCode = -1;  // -1 = the radio's default (E220 2.4 kbps, RAK SF7/125)
  bool shrinkRange = false;  // higher rates hear less far: range x0.8 per doubling
  double imgEverySec = 0;    // per node, mean (0 = no images)
  int imgBytes = 900;
  // Votes, pins, timer changes (PROTOCOL.md §3.6.3): 58-byte room frames sent
  // twice, 20 s apart, never ACKed. Per node, mean (0 = none).
  double extraEverySec = 0;
  double askEverySec = 0;     // "Get the last 5": 3 people ask within a minute, this often
  double homeEverySec = 0;    // a group message from the internet through one phone, mean
  double homeDmEverySec = 0;  // a DM with its receipt between somebody here and somebody at home
  bool door = false;          // those go to the bridge's board only, with just enough hops (§8.5)
  int layouts = 1;            // --compare: average of this many seeds
  double locEverySec = 0;    // one location list per board (PROTOCOL.md §3.11)
  int locPeople = 4;         // people in each list
  int locTtl = 0;            // hops for lists
  double minLoc = 0;         // fail if fewer lists arrive
  bool compare = false;      // run without and with images, same seed
  double maxTextDrop = 0;    // --compare: fail if room or DM delivery drops more (0 = no check)
  double maxLatencyRise = 0; // --compare: fail if room/DM p95 latency rises more (seconds)
  int imgBusyPermille = MeshConfig{}.imageBusyPermille;
  int imgSuppress = MeshConfig{}.imageSuppressAfter;
  int imgBudget = MeshConfig{}.imageBudgetFrames;
  bool relayCache = MeshConfig{}.relayCache;
  double awayMin = 0;  // every board is off once, for this many minutes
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
  TxState txState() override;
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

// When a phone ACKs a room text (PROTOCOL.md §5.11): nearer receivers first,
// so their ACKs (heard by the farther ones) stop the rest. 0 hops: 1-3 s,
// 1 hop: 2.5-4.5 s, 2 or more: 4-6 s.
inline uint32_t roomAckDelayMs(int hops, std::mt19937& rng) {
  std::uniform_int_distribution<uint32_t> spread(0, 2000);
  return 1000 + 1500 * static_cast<uint32_t>(std::min(hops, 2)) + spread(rng);
}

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
  std::vector<uint32_t> awayFrom, awayUntil;  // when each board is off
  bool away(int i) const { return now >= awayFrom[i] && now < awayUntil[i]; }
  uint64_t airtimeTotal = 0;
  std::vector<uint64_t> airtimeByNode;
  std::vector<uint64_t> busyAirByNode;  // time the channel at a node was in use
  std::vector<uint32_t> busyUntilByNode;
  std::vector<int> groupOf;              // phone -> group
  uint32_t crossDropped = 0;   // other groups' room messages the app dropped
  uint32_t crossRelayed = 0;   // frames relayed for another group
  std::map<uint32_t, std::set<int>> lists;  // location lists: msg_id -> who got it
  uint32_t announces = 0;
  uint32_t roomAcksSent = 0, roomAcksSkipped = 0, roomRetries = 0;
  uint32_t collisions = 0;
  uint32_t lost = 0;

  int indexOf(uint16_t id) const {
    for (size_t i = 0; i < ids.size(); i++) {
      if (ids[i] == id) return static_cast<int>(i);
    }
    return -1;
  }

  // Two packets at once keep the channel busy once, not twice.
  void addBusy(int node, uint32_t air) {
    const uint32_t from = std::max(now, busyUntilByNode[node]);
    if (now + air <= from) return;
    busyAirByNode[node] += now + air - from;
    busyUntilByNode[node] = now + air;
  }

  void startTx(int from, const uint8_t* d, size_t n) {
    const uint32_t air = airtimeMs(n);
    airtimeTotal += air;
    if (isImageType(d[0] & 0x0F)) imageAirtime += air;
    airtimeByNode[from] += air;
    addBusy(from, air);
    for (int to : neighbours[from]) addBusy(to, air);
    // Half duplex: anything we were receiving is lost.
    for (Reception& r : receptions) {
      if (r.to == from && !r.corrupt) {
        r.corrupt = true;
        collisions++;
      }
    }
    std::uniform_real_distribution<double> u(0, 1);
    for (int to : neighbours[from]) {
      if (away(to)) continue;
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
  if (world->opt.lbt == 1) {
    // LBT: the module holds off while it can hear someone transmitting.
    for (const Reception& r : world->receptions) {
      if (r.to == index && r.end > world->now) return false;
    }
  }
  return true;
}

TxState SimRadio::txState() { return world->now < txUntil ? TxState::Pending : TxState::Done; }

const RadioProfile& SimRadio::profile() const { return world->profile; }

bool SimRadio::transmit(const uint8_t* d, size_t n) {
  if (!ready()) return false;
  txUntil = world->now + world->airtimeMs(n);
  world->startTx(index, d, n);
  return true;
}

// Counts relays done for another group's frames (fix 7: boards relay them all).
struct SimObserver : MeshObserver {
  World* world;
  int index;
  SimObserver(World* w, int i) : world(w), index(i) {}
  void onTransmit(const Frame& f, bool relay, uint32_t) override {
    if (!relay) return;
    const int from = world->indexOf(f.src);
    if (from >= 0 && world->groupOf[from] != world->groupOf[index]) world->crossRelayed++;
  }
};

// The app's adaptive ANNOUNCE interval (DECISIONS #72): 10 min with up to 10
// peers, then 1 min more per extra peer, at most 30 min.
uint32_t announceIntervalMs(size_t peers) {
  const double f = std::min(3.0, std::max(1.0, peers / 10.0));
  return static_cast<uint32_t>(600000 * f);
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
    bool queued = false;  // the board still has it: no wait running yet
  };
  std::vector<Pending> pending;
  std::set<uint32_t> seenDms;
  std::set<uint16_t> peersHeard;  // nodes whose ANNOUNCE we got
  uint32_t nextAnnounceAt = 0;
  std::mt19937 annRand;  // own generator: announces don't disturb other traffic
  std::mt19937 ackRand;  // own generator for room ACKs and room retries

  // ---- room ACKs (PROTOCOL.md §5.11): ACK after 1-6 s unless 2 were heard;
  // the sender re-sends after 15 s and 30 s without an ACK.
  struct AckTimer {
    uint16_t src;
    uint32_t msgId;
    uint32_t at;
    int hops;  // relays the text took (our TTL setting - TTL left): the ACK's TTL
  };
  std::vector<AckTimer> ackTimers;
  std::map<std::pair<uint16_t, uint32_t>, std::set<uint16_t>> ackersHeard;
  struct RoomPending {
    uint32_t msgId;
    int attempts;
    uint32_t retryAt;
    bool queued;
  };
  std::vector<RoomPending> roomPending;
  std::map<uint16_t, uint32_t> directHeard;  // nodes heard with no relay -> when (10 min window)

  int directNeighbours() {
    int n = 0;
    for (auto it = directHeard.begin(); it != directHeard.end();) {
      if (world->now - it->second > 600000) {
        it = directHeard.erase(it);
      } else {
        n++;
        ++it;
      }
    }
    return n;
  }
  static constexpr uint32_t kRoomWaits[] = {15000, 30000};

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
  static constexpr uint32_t kNoTxDoneMs = 60000;  // the app: txDoneTimeout

  SimPhone(World* w, int i)
      : world(w), index(i), annRand(w->opt.seed * 7727 + i), ackRand(w->opt.seed * 6151 + i) {
    // Phones announce when they connect: spread over the first 10 s.
    nextAnnounceAt = annRand() % 10000;
  }
  bool connected() const override { return true; }

  void send(uint8_t type, uint16_t dst, uint32_t msgId, const std::vector<uint8_t>& payload,
            int ttl = -1) {
    BleMsg m;
    m.kind = BleKind::Send;
    m.type = type;
    m.dst = dst;
    m.ttl = static_cast<uint8_t>(ttl < 0 ? world->opt.ttl : ttl);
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

  // The board was switched off with these in its queue: no TX_DONE will come,
  // so the app's own wait runs out and it tries again.
  void boardGone() {
    for (auto& p : pending) {
      if (!p.queued) continue;
      p.queued = false;
      p.retryAt = world->now + kNoTxDoneMs;
    }
    for (RoomPending& r : roomPending) {
      if (!r.queued) continue;
      r.queued = false;
      r.retryAt = world->now + kNoTxDoneMs;
    }
  }

  // As in the app: the wait for an ACK starts when the board has sent the copy.
  // A first copy the board refuses fails at once; a refused retry is just lost.
  void startWaits(const BleMsg& m) {
    const bool sent = m.status == static_cast<uint8_t>(TxStatus::Sent);
    for (Pending& p : pending) {
      if (p.msgId != m.msgId || !p.queued) continue;
      p.queued = false;
      if (sent || p.attempts > 1) p.retryAt = world->now + kWaits[p.attempts - 1];
    }
    for (RoomPending& r : roomPending) {
      if (r.msgId != m.msgId || !r.queued) continue;
      r.queued = false;
      if (sent) r.retryAt = world->now + kRoomWaits[r.attempts];
    }
  }

  void onTxDone(const BleMsg& m) {
    startWaits(m);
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
    if (f.ttl >= world->opt.ttl) directHeard[f.src] = world->now;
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
    if (type == FrameType::Announce) {
      peersHeard.insert(f.src);
      return;
    }
    if (type == FrameType::RoomMsg && f.len >= 2 &&
        (f.payload[0] << 8 | f.payload[1]) != world->groupOf[index] + 1) {
      world->crossDropped++;  // wrong room tag: never shown (fix 7)
      return;
    }
    if (type == FrameType::RoomAck && f.len == 16) {
      if ((f.payload[0] << 8 | f.payload[1]) != world->groupOf[index] + 1) return;  // MAC fails
      const uint16_t ackedSrc = static_cast<uint16_t>(f.payload[2] << 8 | f.payload[3]);
      const uint32_t acked = static_cast<uint32_t>(f.payload[4]) << 24 |
                             static_cast<uint32_t>(f.payload[5]) << 16 |
                             static_cast<uint32_t>(f.payload[6]) << 8 | f.payload[7];
      ackersHeard[std::make_pair(ackedSrc, acked)].insert(f.src);
      if (ackedSrc == world->ids[index]) {
        auto s = world->sent.find(acked);
        if (s != world->sent.end() && s->second.from == index) s->second.acked = true;
        roomPending.erase(std::remove_if(roomPending.begin(), roomPending.end(),
                                         [&](const RoomPending& r) { return r.msgId == acked; }),
                          roomPending.end());
      }
      return;
    }
    if (f.type == kLocList) {
      world->lists[f.msgId].insert(index);
      return;
    }
    if (type == FrameType::RoomMsg && it != world->sent.end()) {
      if (it->second.gotBy.insert(index).second) {
        it->second.latency[index] = world->now - it->second.sentAt;
      }
      // Every copy the board passes on (first or retry) gets an ACK timer.
      const int hops = std::max(0, world->opt.ttl - static_cast<int>(f.ttl));
      const int near = std::max(1, directNeighbours());
      std::uniform_real_distribution<double> coin(0, 1);
      const bool chosen = coin(ackRand) * near < world->opt.roomAckTarget;
      if (world->opt.roomAcks && hops <= world->opt.roomAckHops && chosen &&
          std::none_of(ackTimers.begin(), ackTimers.end(),
                       [&](const AckTimer& t) { return t.src == f.src && t.msgId == f.msgId; })) {
        ackTimers.push_back(AckTimer{f.src, f.msgId, world->now + roomAckDelayMs(hops, ackRand), hops});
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
    std::vector<uint8_t> payload = randomBytes(2 + 12 + 8 + text(world->rng) + 16);
    const int tag = world->groupOf[index] + 1;  // the room tag (PROTOCOL §3.2)
    payload[0] = static_cast<uint8_t>(tag >> 8);
    payload[1] = static_cast<uint8_t>(tag);
    send(static_cast<uint8_t>(FrameType::RoomMsg), kBroadcastId, id, payload);
    if (world->opt.roomAcks) roomPending.push_back(RoomPending{id, 0, UINT32_MAX, true});
  }

  struct ExtraPending { uint32_t id; std::vector<uint8_t> payload; uint32_t at; };
  std::vector<ExtraPending> extras;

  void sendExtra(std::mt19937& rng) {
    std::vector<uint8_t> payload(58 - 16);
    for (auto& b : payload) b = static_cast<uint8_t>(rng());
    const int tag = world->groupOf[index] + 1;
    payload[0] = static_cast<uint8_t>(tag >> 8);
    payload[1] = static_cast<uint8_t>(tag);
    const uint32_t id = rng();
    send(static_cast<uint8_t>(FrameType::RoomMsg), kBroadcastId, id, payload);
    extras.push_back(ExtraPending{id, payload, world->now + 20000});
  }

  /// One frame of "Get the last 5" (PROTOCOL.md §3.6.6): the question with 20
  /// codes, or an answer with a 40-byte text.
  void sendCatchUp(std::mt19937& rng, bool question) {
    std::vector<uint8_t> payload(2 + 12 + 10 + (question ? 2 + 60 : 12 + 40) + 16);
    for (auto& b : payload) b = static_cast<uint8_t>(rng());
    const int tag = world->groupOf[index] + 1;
    payload[0] = static_cast<uint8_t>(tag >> 8);
    payload[1] = static_cast<uint8_t>(tag);
    send(static_cast<uint8_t>(FrameType::RoomMsg), kBroadcastId, rng(), payload);
  }

  /// An envelope with [inner] bytes in it. To [to], or to everyone.
  void sendEnvelope(std::mt19937& rng, size_t inner, int to, int hops) {
    std::vector<uint8_t> payload(5 + inner);
    for (auto& b : payload) b = static_cast<uint8_t>(rng());
    if (to < 0) {
      send(kBridged, kBroadcastId, rng(), payload);
    } else {
      send(kBridged, world->ids[to], rng(), payload, hops);
    }
  }

  // Encrypted, so only the size matters here: tag, nonce, 16 + 8 per person, tag.
  void sendList(std::mt19937& rng) {
    std::vector<uint8_t> payload(2 + 12 + 16 + 8 * world->opt.locPeople + 16);
    for (auto& b : payload) b = static_cast<uint8_t>(rng());
    const uint32_t id = rng();
    world->lists[id];
    send(kLocList, kBroadcastId, id, payload, world->opt.locTtl);
  }

  void extrasDue() {
    for (auto e = extras.begin(); e != extras.end();) {
      if (world->now < e->at) {
        ++e;
        continue;
      }
      send(static_cast<uint8_t>(FrameType::RoomMsg), kBroadcastId, e->id, e->payload);
      e = extras.erase(e);
    }
  }

  // Same msg_id, fresh nonce: new bytes, same length as before is not needed.
  void resendRoom(uint32_t id) {
    std::uniform_int_distribution<int> text(10, 100);
    std::vector<uint8_t> payload(2 + 12 + 8 + text(ackRand) + 16);
    for (auto& b : payload) b = static_cast<uint8_t>(ackRand());
    const int tag = world->groupOf[index] + 1;
    payload[0] = static_cast<uint8_t>(tag >> 8);
    payload[1] = static_cast<uint8_t>(tag);
    world->roomRetries++;
    send(static_cast<uint8_t>(FrameType::RoomMsg), kBroadcastId, id, payload);
  }

  void roomAcksDue() {
    for (auto t = ackTimers.begin(); t != ackTimers.end();) {
      if (world->now < t->at) {
        ++t;
        continue;
      }
      const auto key = std::make_pair(t->src, t->msgId);
      auto heard = ackersHeard.find(key);
      if (heard != ackersHeard.end() && heard->second.size() >= 2) {
        world->roomAcksSkipped++;
      } else {
        std::vector<uint8_t> ack(16);
        for (auto& b : ack) b = static_cast<uint8_t>(ackRand());  // mac
        const int tag = world->groupOf[index] + 1;
        ack[0] = static_cast<uint8_t>(tag >> 8);
        ack[1] = static_cast<uint8_t>(tag);
        ack[2] = t->src >> 8;
        ack[3] = t->src & 0xFF;
        ack[4] = t->msgId >> 24;
        ack[5] = (t->msgId >> 16) & 0xFF;
        ack[6] = (t->msgId >> 8) & 0xFF;
        ack[7] = t->msgId & 0xFF;
        world->roomAcksSent++;
        send(static_cast<uint8_t>(FrameType::RoomAck), kBroadcastId,
             world->nodes[index]->randomMsgId(), ack, t->hops);
      }
      t = ackTimers.erase(t);
    }
    std::vector<uint32_t> resend;
    for (auto r = roomPending.begin(); r != roomPending.end();) {
      if (world->now < r->retryAt) {
        ++r;
        continue;
      }
      const uint32_t id = r->msgId;
      r->attempts++;
      r->queued = true;
      r->retryAt = UINT32_MAX;
      if (r->attempts >= 2) {
        r = roomPending.erase(r);  // stays "on air"
      } else {
        ++r;
      }
      resend.push_back(id);
    }
    for (uint32_t id : resend) resendRoom(id);
    if (ackersHeard.size() > 2048) ackersHeard.clear();
  }

  int announcesSent = 0;
  void announceIfDue() {
    if (!world->opt.announce || world->now < nextAnnounceAt) return;
    std::uniform_real_distribution<double> jitter(0.8, 1.2);
    nextAnnounceAt = world->now +
                     static_cast<uint32_t>(announceIntervalMs(peersHeard.size()) * jitter(annRand));
    world->announces++;
    // Public key + nickname; signed: another key, time, board and signature.
    const bool isSigned = announcesSent++ % 3 == 0;
    std::vector<uint8_t> payload(32 + 8 + (isSigned ? 32 + 4 + 2 + 64 : 0));
    for (auto& b : payload) b = static_cast<uint8_t>(annRand());
    send(static_cast<uint8_t>(FrameType::Announce), kBroadcastId, world->nodes[index]->randomMsgId(),
         payload);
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
    pending.push_back(Pending{id, to, 1, UINT32_MAX, static_cast<uint8_t>(FrameType::Dm), true});
    transmitDm(id, to);
  }

  void transmitDm(uint32_t id, int to) {
    std::uniform_int_distribution<int> text(10, 100);
    send(static_cast<uint8_t>(FrameType::Dm), world->ids[to], id,
         randomBytes(4 + 12 + 8 + text(world->rng) + 16));  // fresh nonce = new bytes
  }

  void tick() {
    extrasDue();
    announceIfDue();
    roomAcksDue();
    for (Pending& p : pending) {
      if (world->now < p.retryAt) continue;
      if (p.attempts >= 4) {
        p.retryAt = UINT32_MAX;  // failed
        continue;
      }
      const bool offer = p.type == static_cast<uint8_t>(FrameType::ImgOffer);
      p.retryAt = offer ? world->now + kWaits[p.attempts] : UINT32_MAX;
      p.queued = !offer;
      p.attempts++;
      if (offer) {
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
      "  --radio rak|e220   (rak)      RAK3172 LoRa presets, or the E220\n"
      "  --lbt / --no-lbt              listen-before-talk (default on: E220 LBT, RAK CAD)\n"
      "  --no-announce                 phones don't ANNOUNCE\n"
      "  --no-relay-cache              boards keep no DMs for boards that are away\n"
      "  --away M           (0 = off)  every board is off once, for M minutes\n"
      "  --no-room-acks                no ROOM_ACKs or room retries (fix 4)\n"
      "  --groups G         (1)        split phones into G groups (fix 7)\n"
      "  crowd checks (exit 1): --max-tx-per-msg F  --max-busy PCT  --max-relays N  --min-dm F\n"
      "  images (DECISIONS #67):\n"
      "  --rate R           E220: 2.4 | 4.8 | 9.6 | 19.2 (2.4); RAK preset 0-3 (2 = SF7/125)\n"
      "  --shrink-range                higher rates hear less far (range x0.8 per doubling)\n"
      "  --img-every S      (0 = off)  per node, average; each to a random node\n"
      "  --extra-every S    (0 = off)  votes/pins per node, average, each sent twice\n"
      "  --home-every S     (0 = off)  a group message from the internet through one phone, mean\n"
      "  --home-dm-every S  (0 = off)  a DM and its receipt with somebody on the internet, mean\n"
      "  --door                        those DMs go straight to the bridge's board\n"
      "  --ask-every S      (0 = off)  3 phones tap \"Get the last 5\" within a minute, this often\n"
      "  --layouts N        (1)        --compare: average the effect over N seeds\n"
      "  --loc-every S      (0 = off)  one location list per board, on a fixed beat\n"
      "  --loc-people N (4)  --loc-ttl T (0)  --min-loc F: people and hops, lowest share that arrives\n"
      "  --img-bytes B      (900)      thumbnail size\n"
      "  --compare                     run without images, then with; same seed\n"
      "  --max-text-drop F  (0)        --compare: fail if room or DM delivery drops by more\n"
      "  --max-latency-rise S (0)      --compare: fail if room or DM p95 latency rises by more\n"
      "  tuning (defaults = firmware): --img-busy PERMILLE (0 = gate off) --img-suppress N\n"
      "                              --img-budget FRAMES (per source per 2 min)\n");
}

constexpr int kMaxNodes = 1000;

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
      o.lbt = 1;
    } else if (a == "--no-lbt") {
      o.lbt = 0;
    } else if (a == "--no-relay-cache") {
      o.relayCache = false;
    } else if (a == "--no-announce") {
      o.announce = false;
    } else if (a == "--no-room-acks") {
      o.roomAcks = false;
    } else if (a == "--radio" && i + 1 < argc) {
      o.radio = argv[++i];
      if (o.radio != "rak" && o.radio != "e220") return false;
    } else if (a == "--topology" && i + 1 < argc) {
      o.topology = argv[++i];
    } else if (a == "--shrink-range") {
      o.shrinkRange = true;
    } else if (a == "--door") {
      o.door = true;
    } else if (a == "--compare") {
      o.compare = true;
    } else if (a == "--rate" && i + 1 < argc) {
      const std::string r = argv[++i];
      if (r.size() == 1 && r[0] >= '0' && r[0] <= '3') o.rateCode = r[0] - '0';  // RAK preset
      else if (r == "2.4") o.rateCode = kAirRate2k4;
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
      else if (a == "--room-ack-hops") o.roomAckHops = static_cast<int>(v);
      else if (a == "--room-ack-target") o.roomAckTarget = static_cast<int>(v);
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
      else if (a == "--extra-every") o.extraEverySec = v;
      else if (a == "--ask-every") o.askEverySec = v;
      else if (a == "--home-every") o.homeEverySec = v;
      else if (a == "--home-dm-every") o.homeDmEverySec = v;
      else if (a == "--layouts") o.layouts = std::max(1, static_cast<int>(v));
      else if (a == "--loc-every") o.locEverySec = v;
      else if (a == "--loc-people") o.locPeople = static_cast<int>(v);
      else if (a == "--loc-ttl") o.locTtl = static_cast<int>(v);
      else if (a == "--min-loc") o.minLoc = v;
      else if (a == "--img-bytes") o.imgBytes = static_cast<int>(v);
      else if (a == "--max-text-drop") o.maxTextDrop = v;
      else if (a == "--max-latency-rise") o.maxLatencyRise = v;
      else if (a == "--img-busy") o.imgBusyPermille = static_cast<int>(v);
      else if (a == "--img-suppress") o.imgSuppress = static_cast<int>(v);
      else if (a == "--img-budget") o.imgBudget = static_cast<int>(v);
      else if (a == "--away") o.awayMin = v;
      else if (a == "--groups") o.groups = static_cast<int>(v);
      else if (a == "--max-tx-per-msg") o.maxTxPerMsg = v;
      else if (a == "--max-busy") o.maxBusy = v;
      else if (a == "--max-relays") o.maxRelays = static_cast<int>(v);
      else if (a == "--min-dm") o.minDm = v;
      else return false;
    } else {
      return false;
    }
  }
  if (o.rateCode < 0) {
    o.rateCode = o.radio == "rak" ? kRakPresetDefault : static_cast<uint8_t>(kAirRate2k4);
  }
  // Negative times and counts would wrap around to huge ones.
  if (o.minutes < 1 || o.nodes > kMaxNodes || o.suppressAfter < 0 || o.relayMinMs < 0 ||
      o.relayMaxMs < o.relayMinMs || o.backoffMaxMs < 0 || o.relaySlots < 0 ||
      o.imgBusyPermille < 0 || o.imgSuppress < 0 || o.imgBudget < 0 ||
      o.locPeople < 1 || o.locPeople > 16 || o.locTtl < 0 || o.locTtl > 7) {
    return false;
  }
  // Every board is away once, between minute 5 and 10 minutes before the end.
  if (o.awayMin < 0 || (o.awayMin > 0 && o.minutes <= o.awayMin + 15)) {
    std::printf("--away M needs --minutes above M + 15\n");
    return false;
  }
  // The average only looks at the effect on text.
  if (o.compare && o.layouts > 1 &&
      (o.minRoom > 0 || o.minDm > 0 || o.minDmAck > 0 || o.minLoc > 0 || o.maxLatencyRise > 0 ||
       o.maxTxPerMsg > 0 || o.maxBusy > 0 || o.maxRelays >= 0)) {
    std::printf("--layouts only goes with --max-text-drop\n");
    return false;
  }
  if (o.layouts > 1 && !o.compare) {
    std::printf("--layouts needs --compare\n");
    return false;
  }
  if (!o.compare && (o.maxTextDrop > 0 || o.maxLatencyRise > 0)) {
    std::printf("--max-text-drop and --max-latency-rise need --compare\n");
    return false;
  }
  // Each group needs at least 2 phones.
  return o.nodes >= 2 && o.groups >= 1 && (o.groups == 1 || o.groups <= o.nodes / 2) &&
         o.ttl >= 0 && o.ttl <= 7 && o.imgBytes >= 1 &&
         o.imgBytes <= static_cast<int>(kMaxImageBytes);
}

double percentile(std::vector<uint32_t> v, double p) {
  if (v.empty()) return 0;
  std::sort(v.begin(), v.end());
  return v[static_cast<size_t>(p * (v.size() - 1))];
}

struct Results {
  uint32_t cacheKept = 0, cacheSent = 0;
  bool ok = false;  // graph built
  double roomRate = 0, dmRate = 0, ackRate = 0;
  size_t lists = 0;
  double listRate = 0;  // location lists that arrived, of all other boards
  double roomAvg = 0, roomP95 = 0, dmAvg = 0, dmP95 = 0;  // seconds
  uint32_t rooms = 0, dms = 0;
  double airtimePct = 0, busiestPct = 0, imageAirPct = 0;
  uint32_t imgs = 0, imgOfferArrived = 0, imgComplete = 0, imgGaveUp = 0;
  double imgAvg = 0, imgP95 = 0;  // offer sent -> image complete, seconds
  double imgRequests = 0;         // average IMG_REQ per image
  MeshStats sum;
  uint32_t collisions = 0, lost = 0;
  double degree = 0;
  double txPerMsg = 0;   // transmissions per originated frame (storm check)
  double busyPct = 0;    // the busiest node: share of time the channel it hears is busy
  uint32_t crossDropped = 0, crossRelayed = 0, announces = 0;
  uint32_t crossShown = 0;  // messages that reached a phone of another group (must be 0)
  uint32_t roomAcksSent = 0, roomAcksSkipped = 0, roomRetries = 0;
  double roomAckedRate = 0;  // room texts (that reached anyone) whose sender heard an ACK
};

Results runOnce(const Options& opt) {
  Results res;
  World w;
  w.opt = opt;
  w.profile = opt.radio == "rak" ? rak3172Profile(static_cast<uint8_t>(opt.rateCode))
                                 : e220Profile(static_cast<uint8_t>(opt.rateCode));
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
  w.busyAirByNode.assign(n, 0);
  w.busyUntilByNode.assign(n, 0);
  for (int i = 0; i < n; i++) w.groupOf.push_back(i % w.opt.groups);
  std::vector<std::unique_ptr<SimObserver>> observers;
  std::vector<MeshConfig> cfgs;
  std::vector<std::unique_ptr<MeshNode>> off;  // boards before they were switched off
  for (int i = 0; i < n; i++) {
    uint8_t mac[6] = {0x02, 0, 0, 0, static_cast<uint8_t>(0x10 + i / 256), static_cast<uint8_t>(i)};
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
    cfg.relayCache = w.opt.relayCache;
    cfgs.push_back(cfg);
    observers.push_back(std::make_unique<SimObserver>(&w, i));
    w.nodes.push_back(std::make_unique<MeshNode>(cfg, *w.radios[i], *w.rngs[i], w.phones[i].get(),
                                                 observers.back().get()));
  }

  // Poisson traffic; the last 90 s only drain (a DM's last retry comes ~75 s after it) (images: the last 3 minutes,
  // so every transfer can finish or give up).
  const uint32_t end = static_cast<uint32_t>(w.opt.minutes) * 60000;
  const uint32_t stopSending = end > 180000 ? end - 90000 : end / 2;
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
  const bool extras = w.opt.extraEverySec > 0;
  std::exponential_distribution<double> extraGap(extras ? 1.0 / (w.opt.extraEverySec * 1000) : 1.0);
  std::mt19937 extraRng(w.opt.seed * 104729 + 5);
  std::vector<double> nextExtra(n);
  for (int i = 0; i < n; i++) nextExtra[i] = extras ? extraGap(extraRng) : 1e18;

  // "Get the last 5": 3 people ask within the same minute; somebody else
  // answers each with 5 texts, one every 6 s.
  std::vector<std::pair<double, std::pair<int, bool>>> catchUps;  // when, who, question
  if (w.opt.askEverySec > 0) {
    std::mt19937 askRng(w.opt.seed * 49979687 + 9);
    for (double t = 120000; t < stopSending; t += w.opt.askEverySec * 1000) {
      for (int k = 0; k < 3; k++) {
        const int who = static_cast<int>(askRng() % n);
        const int helper = (who + 1 + static_cast<int>(askRng() % (n - 1))) % n;
        const double at = t + askRng() % 60000;
        catchUps.push_back({at, {who, true}});
        const double first = at + 1000 + askRng() % 7000;
        for (int a = 0; a < 5; a++) catchUps.push_back({first + a * 6000, {helper, false}});
      }
    }
    std::sort(catchUps.begin(), catchUps.end());
  }
  std::mt19937 catchRng(w.opt.seed * 86028121 + 1);
  size_t nextCatchUp = 0;

  // Somebody's phone here has internet: node 0's (§8.4). Three people at home,
  // whose ANNOUNCEs it repeats every 30 minutes.
  std::mt19937 homeRng(w.opt.seed * 67867967 + 7);
  auto homeGap = [&](double everySec) {
    return everySec > 0 ? std::exponential_distribution<double>(1.0 / (everySec * 1000))(homeRng) : 1e18;
  };
  double nextHome = homeGap(w.opt.homeEverySec), nextHomeDm = homeGap(w.opt.homeDmEverySec);
  double nextHello = w.opt.homeEverySec > 0 || w.opt.homeDmEverySec > 0 ? 60000 : 1e18;
  std::vector<int> away0(n, -1);  // relays between node 0 and each
  std::queue<int> todo;
  away0[0] = 0;
  for (todo.push(0); !todo.empty(); todo.pop()) {
    for (int v : w.neighbours[todo.front()]) {
      if (away0[v] >= 0) continue;
      away0[v] = todo.front() == 0 ? 0 : away0[todo.front()] + 1;
      todo.push(v);
    }
  }
  std::vector<std::pair<double, int>> homeAcks;  // when, for whom

  // Lists go out on a fixed beat, each board from its own moment.
  std::mt19937 locRng(w.opt.seed * 15485863 + 3);
  std::uniform_real_distribution<double> locPhase(0, w.opt.locEverySec * 1000);
  std::vector<double> nextList(n, 1e18);
  if (w.opt.locEverySec > 0) {
    for (double& t : nextList) t = locPhase(locRng);
  }

  // A board is off once, somewhere between minute 5 and 10 minutes before the
  // end, so what waited for it has time to arrive.
  w.awayFrom.assign(n, 0);
  w.awayUntil.assign(n, 0);
  const uint32_t awayMs = static_cast<uint32_t>(w.opt.awayMin * 60000);
  if (awayMs > 0 && end > awayMs + 900000) {
    std::mt19937 awayRng(w.opt.seed * 32452843 + 1);
    for (int i = 0; i < n; i++) {
      w.awayFrom[i] = 300000 + awayRng() % (end - awayMs - 900000 + 1);
      w.awayUntil[i] = w.awayFrom[i] + awayMs;
    }
  }

  for (w.now = 0; w.now < end; w.now++) {
    w.finishReceptions();
    while (!w.deliveries.empty() && w.deliveries.top().at <= w.now) {
      Delivery d = w.deliveries.top();
      w.deliveries.pop();
      if (w.away(d.to)) continue;
      w.nodes[d.to]->onRadioPacket(d.bytes.data(), d.bytes.size(), d.rssi, w.now);
    }
    for (; nextCatchUp < catchUps.size() && catchUps[nextCatchUp].first <= w.now; nextCatchUp++) {
      const auto& c = catchUps[nextCatchUp].second;
      if (!w.away(c.first)) w.phones[c.first]->sendCatchUp(catchRng, c.second);
    }
    if (w.now < stopSending) {
      if (w.now >= nextHello) {
        for (int k = 0; k < 3 && !w.away(0); k++) w.phones[0]->sendEnvelope(homeRng, 150, -1, 0);
        nextHello += 1800000;
      }
      if (w.now >= nextHome) {
        if (!w.away(0)) w.phones[0]->sendEnvelope(homeRng, 2 + 12 + 9 + 40 + 16, -1, 0);
        nextHome += homeGap(w.opt.homeEverySec);
      }
      if (w.now >= nextHomeDm) {
        const int who = 1 + static_cast<int>(homeRng() % (n - 1));
        if (!w.away(who)) {
          w.phones[who]->sendEnvelope(homeRng, 4 + 12 + 9 + 40 + 16, w.opt.door ? 0 : -1, away0[who]);
          if (!w.away(0)) homeAcks.push_back({w.now + 2500.0, who});
        }
        nextHomeDm += homeGap(w.opt.homeDmEverySec);
      }
    }
    for (auto a = homeAcks.begin(); a != homeAcks.end();) {
      if (w.now < a->first) {
        ++a;
        continue;
      }
      if (!w.away(0)) w.phones[0]->sendEnvelope(homeRng, 16, w.opt.door ? a->second : -1, away0[a->second]);
      a = homeAcks.erase(a);
    }
    for (int i = 0; i < n; i++) {
      if (w.now < stopSending) {
        if (w.now >= nextRoom[i]) {
          if (!w.away(i)) w.phones[i]->sendRoom();
          nextRoom[i] += roomGap(sched);
        }
        if (w.now >= nextDm[i]) {
          int to = pick(sched);
          while (to == i || w.groupOf[to] != w.groupOf[i]) to = pick(sched);
          if (!w.away(i)) w.phones[i]->sendDm(to);
          nextDm[i] += dmGap(sched);
        }
      }
      if (w.now < stopSending && w.now >= nextList[i]) {
        if (!w.away(i)) w.phones[i]->sendList(locRng);
        nextList[i] += w.opt.locEverySec * 1000;
      }
      if (extras && w.now < stopSending && w.now >= nextExtra[i]) {
        if (!w.away(i)) w.phones[i]->sendExtra(extraRng);
        nextExtra[i] += extraGap(extraRng);
      }
      if (images && w.now < stopImages && w.now >= nextImg[i]) {
        int to = static_cast<int>(imgRng() % n);
        while (to == i || w.groupOf[to] != w.groupOf[i]) to = static_cast<int>(imgRng() % n);
        if (!w.away(i)) w.phones[i]->sendImage(to);
        nextImg[i] += imgGap(imgRng);
      }
      if (awayMs > 0 && w.now == w.awayFrom[i]) {
        // Switched off: what it kept in RAM is gone.
        w.phones[i]->boardGone();
        off.push_back(std::move(w.nodes[i]));
        w.nodes[i] = std::make_unique<MeshNode>(cfgs[i], *w.radios[i], *w.rngs[i],
                                                w.phones[i].get(), observers[i].get());
      }
      if (w.away(i)) continue;
      if (awayMs > 0 && w.now == w.awayUntil[i]) w.phones[i]->nextAnnounceAt = w.now;
      w.phones[i]->tick();
      w.nodes[i]->tick(w.now);
    }
  }

  // ---------------------------------------------------------------- results
  uint64_t roomExpected = 0, roomGot = 0, roomReached = 0, roomAcked = 0;
  uint32_t dmGot = 0, dmAcked = 0;
  std::vector<uint32_t> roomLat, dmLat, imgLat;
  for (const auto& kv : w.sent) {
    const SentMsg& s = kv.second;
    if (s.type == static_cast<uint8_t>(FrameType::RoomMsg)) {
      res.rooms++;
      // Everyone else in the sender's group should get it.
      roomExpected += std::count(w.groupOf.begin(), w.groupOf.end(), w.groupOf[s.from]) - 1;
      roomGot += s.gotBy.size();
      if (!s.gotBy.empty()) {
        roomReached++;
        roomAcked += s.acked ? 1 : 0;
      }
      for (int to : s.gotBy) res.crossShown += w.groupOf[to] != w.groupOf[s.from] ? 1 : 0;
      for (const auto& l : s.latency) roomLat.push_back(l.second);
    } else if (s.type == static_cast<uint8_t>(FrameType::Dm)) {
      res.dms++;
      for (int to : s.gotBy) res.crossShown += w.groupOf[to] != w.groupOf[s.from] ? 1 : 0;
      if (s.gotBy.count(s.dmTo) != 0) {
        dmGot++;
        dmLat.push_back(s.latency.at(s.dmTo));
      }
      if (s.acked) dmAcked++;
    }
  }
  res.lists = w.lists.size();
  size_t listGot = 0;
  for (const auto& l : w.lists) listGot += l.second.size();
  if (res.lists > 0 && n > 1) res.listRate = static_cast<double>(listGot) / (res.lists * (n - 1));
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
  for (auto& node : off) w.nodes.push_back(std::move(node));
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
    res.sum.relayQueued += s.relayQueued;
    res.sum.rxFrames += s.rxFrames;
    res.sum.relayRateDrops += s.relayRateDrops;
    res.sum.relayAlone += s.relayAlone;
    res.sum.evicted += s.evicted;
    res.cacheKept += node->cache().kept();
    res.cacheSent += node->cache().sent();
  }
  uint64_t busiestHeard = 0;
  for (int i = 0; i < n; i++) {
    busiestHeard = std::max(busiestHeard, w.busyAirByNode[i]);
  }
  res.busyPct = 100.0 * busiestHeard / end;
  res.txPerMsg = res.sum.originated
                     ? static_cast<double>(res.sum.originated + res.sum.relayed) / res.sum.originated
                     : 0;
  res.crossDropped = w.crossDropped;
  res.crossRelayed = w.crossRelayed;
  res.announces = w.announces;
  res.roomAcksSent = w.roomAcksSent;
  res.roomAcksSkipped = w.roomAcksSkipped;
  res.roomRetries = w.roomRetries;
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
  res.roomAckedRate = roomReached ? static_cast<double>(roomAcked) / roomReached : 1;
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
  const bool rak = o.radio == "rak";
  const RadioProfile prof = rak ? rak3172Profile(static_cast<uint8_t>(o.rateCode))
                                : e220Profile(static_cast<uint8_t>(o.rateCode));
  char rate[48];
  if (rak) {
    std::snprintf(rate, sizeof(rate), "RAK3172 SF%u/%lu", prof.loraSf,
                  static_cast<unsigned long>(prof.loraBwHz / 1000));
  } else {
    std::snprintf(rate, sizeof(rate), "E220 %s kbps%s", rateName(static_cast<uint8_t>(o.rateCode)),
                  o.lbt ? " LBT" : "");
  }
  std::printf("LoRaChat mesh sim%s | fw %s | %d nodes%s (%s, avg %.1f neighbours) | ttl %d | %s"
              " (200 B frame %u ms) | %d min | seed %u\n",
              label, kFirmwareVersion, o.nodes,
              o.groups > 1 ? (" in " + std::to_string(o.groups) + " groups").c_str() : "",
              o.topology.c_str(), r.degree, o.ttl, rate, prof.airtimeMs(200), o.minutes, o.seed);
  std::printf("  room messages : %u sent, reached %.1f%% of recipients, latency avg %.2f s, p95 %.2f s\n",
              r.rooms, 100 * r.roomRate, r.roomAvg, r.roomP95);
  std::printf("  DMs           : %u sent, delivered %.1f%%, ACK back %.1f%% (with app retries), latency avg %.2f s, p95 %.2f s\n",
              r.dms, 100 * r.dmRate, 100 * r.ackRate, r.dmAvg, r.dmP95);
  std::printf("  relay cache   : %s, %u DMs kept, %u frames sent from it\n", o.relayCache ? "on" : "off",
              r.cacheKept, r.cacheSent);
  if (r.lists > 0) {
    std::printf("  location lists: %zu sent (%d people each), reached %.1f%% of the other boards\n",
                r.lists, o.locPeople, 100 * r.listRate);
  }
  if (r.imgs > 0) {
    std::printf("  thumbnails    : %u sent (%d B), offer arrived %.1f%%, complete %.1f%%, gave up %u, "
                "offer-to-image avg %.1f s, p95 %.1f s, %.1f requests each\n",
                r.imgs, o.imgBytes, 100.0 * r.imgOfferArrived / r.imgs,
                100.0 * r.imgComplete / r.imgs, r.imgGaveUp, r.imgAvg, r.imgP95, r.imgRequests);
  }
  if (o.roomAcks) {
    std::printf("  room ACKs     : %u sent, %u skipped (2 already heard), %u room retries; "
                "%.1f%% of room texts that arrived were ACKed back to the sender\n",
                r.roomAcksSent, r.roomAcksSkipped, r.roomRetries, 100 * r.roomAckedRate);
  }
  std::printf("  airtime       : %.1f%% of the time on air per node (avg), busiest node %.1f%%%s\n",
              r.airtimePct, r.busiestPct,
              r.imgs > 0 ? "" : "");
  if (r.imgs > 0) std::printf("                  %.1f%% of all airtime was image frames\n", r.imageAirPct);
  std::printf("                  busiest node hears the channel busy %.1f%% of the time\n", r.busyPct);
  std::printf("  mesh          : %u originated (%u announces), %u relayed, %u relays suppressed, %u duplicates dropped\n",
              r.sum.originated, r.announces, r.sum.relayed, r.sum.suppressed, r.sum.rxDuplicate);
  std::printf("                  %.2f copies heard per new frame (density)\n",
              r.sum.rxFrames > r.sum.rxDuplicate
                  ? static_cast<double>(r.sum.rxFrames) / (r.sum.rxFrames - r.sum.rxDuplicate)
                  : 0.0);
  std::printf("                  %.2f transmissions per originated frame | relays: %u queued, %u rate-limited, "
              "%u skipped (no one else around), %u evicted\n",
              r.txPerMsg, r.sum.relayQueued, r.sum.relayRateDrops, r.sum.relayAlone, r.sum.evicted);
  if (o.groups > 1) {
    std::printf("  groups        : %u other-group room messages dropped by the app, %u shown to "
                "another group, %u frames relayed for another group\n",
                r.crossDropped, r.crossShown, r.crossRelayed);
  }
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
  if (opt.compare && opt.layouts > 1) {
    // One layout alone swings by a few points: only the average says something.
    double room = 0, dm = 0;
    for (int i = 0; i < opt.layouts; i++) {
      Options with = opt;
      with.seed = opt.seed + i;
      Options without = with;
      without.imgEverySec = without.extraEverySec = without.locEverySec = without.askEverySec =
          without.homeEverySec = without.homeDmEverySec = 0;
      const Results a = runOnce(without), b = runOnce(with);
      if (!a.ok || !b.ok) {
        std::printf("Couldn't place %d nodes; widen --range.\n", opt.nodes);
        return 2;
      }
      std::printf("  seed %u: room delivery %.1f%% -> %.1f%%, DM ACK %.1f%% -> %.1f%%, busy %.1f%% -> %.1f%%\n",
                  static_cast<unsigned>(with.seed), 100 * a.roomRate, 100 * b.roomRate, 100 * a.ackRate,
                  100 * b.ackRate, a.busyPct, b.busyPct);
      room += (a.roomRate - b.roomRate) / opt.layouts;
      dm += (a.ackRate - b.ackRate) / opt.layouts;
    }
    std::printf("  average effect on text over %d layouts: room delivery %+.1f pts, DM ACK %+.1f pts\n",
                opt.layouts, -100 * room, -100 * dm);
    if (opt.maxTextDrop > 0 && (room > opt.maxTextDrop || dm > opt.maxTextDrop)) {
      std::printf("FAIL: text delivery dropped more than %.1f pts on average\n", 100 * opt.maxTextDrop);
      return 1;
    }
    return 0;
  }
  if (opt.compare) {
    Options noImg = opt;
    noImg.imgEverySec = 0;
    noImg.extraEverySec = 0;
    noImg.locEverySec = 0;
    noImg.askEverySec = 0;
    noImg.homeEverySec = noImg.homeDmEverySec = 0;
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
  report(opt, r, opt.compare ? (opt.imgEverySec > 0 ? " [text + thumbnails]"
                                            : opt.locEverySec > 0 ? " [text + location lists]"
                                            : opt.askEverySec > 0 ? " [text + get the last 5]" : " [text + votes and pins]") : "");

  if (opt.compare) {
    const double roomDrop = base.roomRate - r.roomRate, dmDrop = base.ackRate - r.ackRate;
    const double roomRise = r.roomP95 - base.roomP95, dmRise = r.dmP95 - base.dmP95;
    std::printf("  effect on text: room delivery %+.1f pts, DM ACK %+.1f pts, "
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
  if (opt.minLoc > 0 && (r.lists == 0 || r.listRate < opt.minLoc)) {
    std::printf("FAIL: location lists reached %.1f%%, below %.1f%%\n", 100 * r.listRate, 100 * opt.minLoc);
    ok = false;
  }
  // No traffic is no proof.
  if ((opt.minRoom > 0 && r.rooms == 0) || ((opt.minDm > 0 || opt.minDmAck > 0) && r.dms == 0)) {
    std::printf("FAIL: nothing was sent, so there is nothing to check (more --minutes?)\n");
    return 1;
  }
  if (opt.minRoom > 0 && r.roomRate < opt.minRoom) {
    std::printf("FAIL: room delivery %.1f%% < %.1f%%\n", 100 * r.roomRate, 100 * opt.minRoom);
    ok = false;
  }
  if (opt.minDmAck > 0 && r.ackRate < opt.minDmAck) {
    std::printf("FAIL: DM ACK rate %.1f%% < %.1f%%\n", 100 * r.ackRate, 100 * opt.minDmAck);
    ok = false;
  }
  if (opt.minDm > 0 && r.dmRate < opt.minDm) {
    std::printf("FAIL: DM delivery %.1f%% < %.1f%%\n", 100 * r.dmRate, 100 * opt.minDm);
    ok = false;
  }
  if (opt.maxTxPerMsg > 0 && r.txPerMsg > opt.maxTxPerMsg) {
    std::printf("FAIL: broadcast storm: %.2f transmissions per frame > %.2f\n", r.txPerMsg,
                opt.maxTxPerMsg);
    ok = false;
  }
  if (opt.maxBusy > 0 && r.busyPct > opt.maxBusy) {
    std::printf("FAIL: airtime over budget: busiest node hears %.1f%% > %.1f%%\n", r.busyPct,
                opt.maxBusy);
    ok = false;
  }
  if (opt.maxRelays >= 0 && r.sum.relayQueued > static_cast<uint32_t>(opt.maxRelays)) {
    std::printf("FAIL: %u relays queued > %d\n", r.sum.relayQueued, opt.maxRelays);
    ok = false;
  }
  if (r.crossShown > 0) {
    std::printf("FAIL: %u messages reached a phone in another group\n", r.crossShown);
    ok = false;
  }
  if (opt.groups > 1 && r.crossRelayed == 0) {
    std::printf("FAIL: no frames were relayed across groups (boards should relay everything)\n");
    ok = false;
  }
  const bool checked = opt.minRoom > 0 || opt.minDmAck > 0 || opt.maxTextDrop > 0 ||
                       opt.maxLatencyRise > 0 || opt.minDm > 0 || opt.minLoc > 0 || opt.maxTxPerMsg > 0 ||
                       opt.maxBusy > 0 || opt.maxRelays >= 0 || opt.groups > 1;
  if (ok && checked) std::printf("PASS\n");
  return ok ? 0 : 1;
}
