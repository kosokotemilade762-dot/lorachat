// LoRaChat mesh simulator (PLAN.md §10 Phase 3).
//
// Runs N copies of the real mesh_core MeshNode against a simulated radio
// (--radio rak3172, the default, or e220 for v1 boards):
// - nodes on a range graph (random placement or a line);
// - airtime: LoRa time on air at the RAK3172's SF/BW (default SF7/125 kHz), or
//   2.4 kbps for the E220; half duplex;
// - collisions: two packets overlapping at a receiver are both lost (no capture);
// - the module hands a packet to the MCU after it's received: RAK3172 as a hex
//   event line at 115200 baud, E220 over 9600 baud plus the driver's 20 ms gap;
// - listen before talk: RAK3172 CAD / E220 LBT (both hold off while a packet is
//   being heard);
// - every node has a simulated phone running the app's traffic pattern:
//   room messages, DMs with DM_ACK and the app's retries (PLAN §7.2).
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
  bool lbt = true;          // listen before talk: RAK3172 CAD / E220 LBT (DECISIONS #53, #77)
  std::string radio = "rak3172";  // rak3172 | e220
  int sf = 7;               // RAK3172 only
  int bwKhz = 125;
};

// Set from the options before the run.
bool g_e220 = false;
LoraParams g_lora;

// ---------------------------------------------------------------- timings

// LoRa at 2.4 kbps air rate plus ~30 ms of preamble/header: a 200-byte frame
// holds the channel for ~0.7 s (PLAN §3).
// RAK3172: LoRa time on air at the configured SF/BW.
uint32_t airtimeMs(size_t n) {
  if (g_e220) return 30 + static_cast<uint32_t>(n * 8 * 1000 / 2400);
  return loraAirtimeMs(g_lora, n);
}
// E220 -> MCU over 9600 8N1 (~1.04 ms per byte) plus the driver's 20 ms end gap.
// RAK3172 -> MCU: "+EVT:RXP2P:..." with the frame as hex at 115200 (~0.17 ms/byte).
uint32_t uartOutMs(size_t n) {
  if (g_e220) return static_cast<uint32_t>((n + 1) * 1042 / 1000) + 20;
  return static_cast<uint32_t>((n + 1) * 174 / 1000) + 5;
}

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

struct World {
  Options opt;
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
      if (!rx.corrupt && u(rng) < opt.linkLoss) {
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

bool SimRadio::transmit(const uint8_t* d, size_t n) {
  if (!ready()) return false;
  txUntil = world->now + airtimeMs(n);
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
  };
  std::vector<Pending> pending;
  std::set<uint32_t> seenDms;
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

  std::vector<uint8_t> randomBytes(size_t n) {
    std::uniform_int_distribution<int> b(0, 255);
    std::vector<uint8_t> v(n);
    for (auto& x : v) x = static_cast<uint8_t>(b(world->rng));
    return v;
  }

  void notify(const uint8_t* d, size_t n) override {
    BleMsg m;
    if (decodeBle(d, n, m) != BleError::Ok || m.kind != BleKind::Recv) return;
    Frame f;
    if (decodeFrame(m.data, m.dataLen, f) != FrameError::Ok) return;
    auto it = world->sent.find(f.msgId);
    const auto type = static_cast<FrameType>(f.type);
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
      transmitDm(p.msgId, p.to);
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
      "  --radio rak3172|e220  radio model (default rak3172)\n"
      "  --sf N --bw KHZ    RAK3172 spreading factor (7-12) and bandwidth (default 7, 125)\n");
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
    } else if (a == "--radio" && i + 1 < argc) {
      o.radio = argv[++i];
      if (o.radio != "rak3172" && o.radio != "e220") return false;
    } else if (a == "--sf" && i + 1 < argc) {
      o.sf = std::atoi(argv[++i]);
    } else if (a == "--bw" && i + 1 < argc) {
      o.bwKhz = std::atoi(argv[++i]);
    } else if (a == "--topology" && i + 1 < argc) {
      o.topology = argv[++i];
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
      else return false;
    } else {
      return false;
    }
  }
  return o.nodes >= 2 && o.ttl >= 0 && o.ttl <= 7;
}

double percentile(std::vector<uint32_t> v, double p) {
  if (v.empty()) return 0;
  std::sort(v.begin(), v.end());
  return v[static_cast<size_t>(p * (v.size() - 1))];
}

}  // namespace

int main(int argc, char** argv) {
  World w;
  if (!parse(argc, argv, w.opt)) {
    usage();
    return 2;
  }
  w.rng.seed(w.opt.seed);
  g_e220 = w.opt.radio == "e220";
  g_lora.sf = static_cast<uint8_t>(w.opt.sf);
  g_lora.bwHz = static_cast<uint32_t>(w.opt.bwKhz) * 1000;
  if (!g_e220 && loraAirtimeMs(g_lora, 13) == 0) {
    std::printf("Bad --sf/--bw\n");
    return 2;
  }
  int attempts = 0;
  while (!buildGraph(w)) {
    if (++attempts > 1000) {
      std::printf("Couldn't place %d nodes so that all are within %d hops; widen --range.\n",
                  w.opt.nodes, w.opt.ttl + 1);
      return 2;
    }
  }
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
    if (g_e220) {
      cfg.airRateBps = 2400;
      cfg.rxHandoffMs = 20;
      cfg.rxHandoffUsPerByte = 1042;
    } else {
      cfg.lora = g_lora;
    }
    w.nodes.push_back(std::make_unique<MeshNode>(cfg, *w.radios[i], *w.rngs[i], w.phones[i].get()));
  }

  // Poisson traffic; the last minute only drains.
  const uint32_t end = static_cast<uint32_t>(w.opt.minutes) * 60000;
  const uint32_t stopSending = end > 60000 ? end - 60000 : end;
  std::exponential_distribution<double> roomGap(1.0 / (w.opt.roomEverySec * 1000));
  std::exponential_distribution<double> dmGap(1.0 / (w.opt.dmEverySec * 1000));
  std::vector<double> nextRoom(n), nextDm(n);
  for (int i = 0; i < n; i++) {
    nextRoom[i] = roomGap(w.rng);
    nextDm[i] = dmGap(w.rng);
  }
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
          nextRoom[i] += roomGap(w.rng);
        }
        if (w.now >= nextDm[i]) {
          int to = pick(w.rng);
          while (to == i) to = pick(w.rng);
          w.phones[i]->sendDm(to);
          nextDm[i] += dmGap(w.rng);
        }
      }
      w.phones[i]->tick();
      w.nodes[i]->tick(w.now);
    }
  }

  // ---------------------------------------------------------------- report
  uint64_t roomExpected = 0, roomGot = 0;
  uint32_t dms = 0, dmGot = 0, dmAcked = 0, rooms = 0;
  std::vector<uint32_t> roomLat, dmLat;
  for (const auto& kv : w.sent) {
    const SentMsg& s = kv.second;
    if (s.type == static_cast<uint8_t>(FrameType::RoomMsg)) {
      rooms++;
      roomExpected += n - 1;
      roomGot += s.gotBy.size();
      for (const auto& l : s.latency) roomLat.push_back(l.second);
    } else if (s.type == static_cast<uint8_t>(FrameType::Dm)) {
      dms++;
      if (s.gotBy.count(s.dmTo) != 0) {
        dmGot++;
        dmLat.push_back(s.latency.at(s.dmTo));
      }
      if (s.acked) dmAcked++;
    }
  }
  MeshStats sum;
  for (const auto& node : w.nodes) {
    const MeshStats& s = node->stats();
    sum.relayed += s.relayed;
    sum.suppressed += s.suppressed;
    sum.queueDrops += s.queueDrops;
    sum.queueFull += s.queueFull;
    sum.originated += s.originated;
    sum.rxDuplicate += s.rxDuplicate;
  }
  int degreeSum = 0;
  for (const auto& nb : w.neighbours) degreeSum += static_cast<int>(nb.size());
  const double roomRate = roomExpected ? static_cast<double>(roomGot) / roomExpected : 1;
  const double dmRate = dms ? static_cast<double>(dmGot) / dms : 1;
  const double ackRate = dms ? static_cast<double>(dmAcked) / dms : 1;
  const uint64_t busiest = *std::max_element(w.airtimeByNode.begin(), w.airtimeByNode.end());

  std::printf("LoRaChat mesh sim | fw %s | %d nodes (%s, avg %.1f neighbours) | ttl %d | %d min | seed %u\n",
              kFirmwareVersion, n, w.opt.topology.c_str(), static_cast<double>(degreeSum) / n,
              w.opt.ttl, w.opt.minutes, w.opt.seed);
  auto avg = [](const std::vector<uint32_t>& v) {
    if (v.empty()) return 0.0;
    uint64_t t = 0;
    for (uint32_t x : v) t += x;
    return static_cast<double>(t) / v.size() / 1000;
  };
  std::printf("  room messages : %u sent, reached %.1f%% of recipients, latency avg %.2f s, p95 %.2f s\n",
              rooms, 100 * roomRate, avg(roomLat), percentile(roomLat, 0.95) / 1000);
  std::printf("  DMs           : %u sent, delivered %.1f%%, ACK back %.1f%% (with app retries), latency avg %.2f s, p95 %.2f s\n",
              dms, 100 * dmRate, 100 * ackRate, avg(dmLat), percentile(dmLat, 0.95) / 1000);
  std::printf("  airtime       : %.1f%% of the time on air per node (avg), busiest node %.1f%%\n",
              100.0 * w.airtimeTotal / n / end, 100.0 * busiest / end);
  std::printf("  mesh          : %u originated, %u relayed, %u relays suppressed, %u duplicates dropped\n",
              sum.originated, sum.relayed, sum.suppressed, sum.rxDuplicate);
  std::printf("  losses        : %u collisions, %u random link losses, %u relays dropped (queue full), %u sends refused\n",
              w.collisions, w.lost, sum.queueDrops, sum.queueFull);

  bool ok = true;
  if (w.opt.minRoom > 0 && roomRate < w.opt.minRoom) {
    std::printf("FAIL: room delivery %.1f%% < %.1f%%\n", 100 * roomRate, 100 * w.opt.minRoom);
    ok = false;
  }
  if (w.opt.minDmAck > 0 && ackRate < w.opt.minDmAck) {
    std::printf("FAIL: DM ACK rate %.1f%% < %.1f%%\n", 100 * ackRate, 100 * w.opt.minDmAck);
    ok = false;
  }
  if (ok && (w.opt.minRoom > 0 || w.opt.minDmAck > 0)) std::printf("PASS\n");
  return ok ? 0 : 1;
}
