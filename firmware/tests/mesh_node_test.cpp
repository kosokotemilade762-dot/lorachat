// MeshNode behaviour (PLAN.md §5, PROTOCOL.md §4) with a fake radio, phone and clock.
#include <doctest/doctest.h>

#include <cstring>
#include <string>
#include <vector>

#include "ble_msg.h"
#include "frame.h"
#include "mesh_node.h"
#include "node_id.h"

using namespace mesh;
using Bytes = std::vector<uint8_t>;

namespace {

struct FakeRadio : Radio {
  bool isReady = true;
  bool fail = false;
  std::vector<Bytes> sent;
  TxState state = TxState::Done;
  TxState txState() override { return state; }
  bool ready() override { return isReady; }
  bool transmit(const uint8_t* d, size_t n) override {
    if (fail) return false;
    sent.emplace_back(d, d + n);
    return true;
  }
};

struct FakePhone : PhoneLink {
  bool isConnected = true;
  std::vector<BleMsg> got;
  bool connected() const override { return isConnected; }
  void notify(const uint8_t* d, size_t n) override {
    BleMsg m;
    REQUIRE(decodeBle(d, n, m) == BleError::Ok);
    got.push_back(m);
  }
  std::vector<BleMsg> of(BleKind k) const {
    std::vector<BleMsg> out;
    for (const auto& m : got) {
      if (m.kind == k) out.push_back(m);
    }
    return out;
  }
};

// Always 0: shortest relay delay and no backoff, so timings are exact.
struct ZeroRng : Rng {
  uint32_t n = 0;
  uint32_t next() override {
    n++;
    return 0;
  }
};

Bytes frameBytes(uint8_t type, uint16_t src, uint16_t dst, uint32_t msgId, uint8_t ttl,
                 const Bytes& payload) {
  Frame f;
  f.type = type;
  f.ttl = ttl;
  f.src = src;
  f.dst = dst;
  f.msgId = msgId;
  f.len = static_cast<uint8_t>(payload.size());
  if (f.len > 0) std::memcpy(f.payload, payload.data(), payload.size());
  Bytes out(kMaxFrame);
  out.resize(encodeFrame(f, out.data(), out.size()));
  return out;
}

Frame decoded(const Bytes& b) {
  Frame f;
  REQUIRE(decodeFrame(b.data(), b.size(), f) == FrameError::Ok);
  return f;
}

struct Rig {
  FakeRadio radio;
  FakePhone phone;
  ZeroRng rng;
  MeshConfig cfg;
  MeshNode node;
  uint32_t now = 1000;

  explicit Rig(uint16_t id = 0x1A2B, MeshConfig c = plain())
      : cfg(withId(c, id)), node(cfg, radio, rng, &phone) {}

  // Tests use the plain random delay (200 ms with ZeroRng) unless they opt in.
  static MeshConfig plain() {
    MeshConfig c;
    c.relaySlots = 0;
    // The crowd limits (DECISIONS #72) have their own tests in crowd_test.cpp.
    c.othersWindowMs = 0;
    c.relayBurst = 255;
    return c;
  }

  static MeshConfig withId(MeshConfig c, uint16_t id) {
    c.nodeId = id;
    c.fwVersion = "0.2.0";
    return c;
  }

  void hear(const Bytes& b, int8_t rssi = -90) { node.onRadioPacket(b.data(), b.size(), rssi, now); }

  // Advance the clock in 1 ms steps, ticking the node.
  void run(uint32_t ms) {
    for (uint32_t i = 0; i < ms; i++) {
      now++;
      node.tick(now);
    }
  }

  void phoneSend(uint8_t type, uint16_t dst, uint32_t msgId, const Bytes& payload, uint8_t ttl = 3) {
    BleMsg m;
    m.kind = BleKind::Send;
    m.type = type;
    m.dst = dst;
    m.ttl = ttl;
    m.msgId = msgId;
    std::memcpy(m.data, payload.data(), payload.size());
    m.dataLen = static_cast<uint8_t>(payload.size());
    uint8_t buf[kMaxBleMsg];
    const size_t n = encodeBle(m, buf, sizeof(buf));
    REQUIRE(n > 0);
    node.onPhoneMessage(buf, n, now);
  }

  void phoneCmd(BleKind kind, uint8_t ttl = 0) {
    BleMsg m;
    m.kind = kind;
    m.ttl = ttl;
    uint8_t buf[kMaxBleMsg];
    const size_t n = encodeBle(m, buf, sizeof(buf));
    REQUIRE(n > 0);
    node.onPhoneMessage(buf, n, now);
  }
};

const Bytes kPayload = {1, 2, 3, 4, 5};
constexpr uint8_t kRoom = static_cast<uint8_t>(FrameType::RoomMsg);
constexpr uint8_t kDm = static_cast<uint8_t>(FrameType::Dm);
constexpr uint8_t kPing = static_cast<uint8_t>(FrameType::Ping);
constexpr uint8_t kAnnounce = static_cast<uint8_t>(FrameType::Announce);

}  // namespace

TEST_CASE("broadcast is delivered to the phone and relayed with ttl-1 and a fresh CRC") {
  Rig r;
  const Bytes in = frameBytes(kRoom, 0x0C0D, kBroadcastId, 0xAABBCCDD, 3, kPayload);
  r.hear(in, -97);
  auto recv = r.phone.of(BleKind::Recv);
  REQUIRE(recv.size() == 1);
  CHECK(recv[0].rssi == -97);
  CHECK(Bytes(recv[0].data, recv[0].data + recv[0].dataLen) == in);  // exactly as received

  r.run(199);
  CHECK(r.radio.sent.empty());  // relay delay is at least 200 ms
  r.run(2);
  REQUIRE(r.radio.sent.size() == 1);
  const Bytes& out = r.radio.sent[0];
  const Frame f = decoded(out);  // CRC valid
  CHECK(f.ttl == 2);
  CHECK(f.src == 0x0C0D);
  CHECK(f.msgId == 0xAABBCCDD);
  // Every byte except ttl and CRC is unchanged (PROTOCOL §2).
  CHECK(Bytes(out.begin() + 2, out.end() - 2) == Bytes(in.begin() + 2, in.end() - 2));
  CHECK(r.node.stats().relayed == 1);
}

TEST_CASE("ttl 0 is delivered but not relayed; frames for us are not relayed") {
  Rig r;
  r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, 1, 0, kPayload));
  r.hear(frameBytes(kDm, 0x0C0D, 0x1A2B, 2, 5, kPayload));
  r.run(3000);
  CHECK(r.radio.sent.empty());
  CHECK(r.phone.of(BleKind::Recv).size() == 2);
}

TEST_CASE("envelopes and location lists reach the phone unchanged and are relayed") {
  for (const uint8_t type : {uint8_t{10}, uint8_t{11}}) {
    Rig r;
    const Bytes in = frameBytes(type, 0x0C0D, kBroadcastId, 0x01020304, 3, Bytes(187, 0x5A));
    r.hear(in);
    const auto recv = r.phone.of(BleKind::Recv);
    REQUIRE(recv.size() == 1);
    CHECK(Bytes(recv[0].data, recv[0].data + recv[0].dataLen) == in);
    r.run(3000);
    REQUIRE(r.radio.sent.size() == 1);
    CHECK(decoded(r.radio.sent[0]).ttl == 2);
  }
}

TEST_CASE("DMs for other nodes are relayed but not delivered to our phone") {
  Rig r;
  r.hear(frameBytes(kDm, 0x0C0D, 0x7777, 3, 2, kPayload));
  CHECK(r.phone.of(BleKind::Recv).empty());
  r.run(2000);
  CHECK(r.radio.sent.size() == 1);
}

TEST_CASE("duplicates are dropped; a DM retry with a new payload passes (DECISIONS #44)") {
  Rig r;
  const Bytes first = frameBytes(kDm, 0x0C0D, 0x1A2B, 42, 3, {9, 9, 9});
  r.hear(first);
  r.hear(first);  // relayed copy of the same transmission
  CHECK(r.phone.of(BleKind::Recv).size() == 1);
  CHECK(r.node.stats().rxDuplicate == 1);
  // Retry: same src + msg_id, fresh nonce -> different payload.
  r.hear(frameBytes(kDm, 0x0C0D, 0x1A2B, 42, 3, {7, 7, 7}));
  CHECK(r.phone.of(BleKind::Recv).size() == 2);
  // Same copy relayed with a lower ttl is still a duplicate (ttl isn't in the key).
  r.hear(frameBytes(kDm, 0x0C0D, 0x1A2B, 42, 1, {7, 7, 7}));
  CHECK(r.phone.of(BleKind::Recv).size() == 2);
}

TEST_CASE("hearing a frame relayed twice while waiting cancels our relay") {
  Rig r;
  const Bytes in = frameBytes(kRoom, 0x0C0D, kBroadcastId, 5, 3, kPayload);
  r.hear(in);
  r.run(100);
  r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, 5, 2, kPayload));
  r.run(10);
  r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, 5, 2, kPayload));
  r.run(3000);
  CHECK(r.radio.sent.empty());
  CHECK(r.node.stats().suppressed == 1);
}

TEST_CASE("one relayed copy heard is not enough to cancel") {
  Rig r;
  r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, 5, 3, kPayload));
  r.run(100);
  r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, 5, 2, kPayload));
  r.run(3000);
  CHECK(r.radio.sent.size() == 1);
}

TEST_CASE("phone SEND: frame gets our src, TX_DONE comes after transmission") {
  Rig r;
  r.phoneSend(kRoom, kBroadcastId, 0x11223344, kPayload, 7);
  CHECK(r.phone.of(BleKind::TxDone).empty());
  r.run(1);
  REQUIRE(r.radio.sent.size() == 1);
  const Frame f = decoded(r.radio.sent[0]);
  CHECK(f.src == 0x1A2B);
  CHECK(f.ttl == kTtlCap);  // the phone asked for 7: capped at 4
  CHECK(f.flags == 0);
  CHECK(f.msgId == 0x11223344);
  auto done = r.phone.of(BleKind::TxDone);
  REQUIRE(done.size() == 1);
  CHECK(done[0].msgId == 0x11223344);
  CHECK(done[0].status == static_cast<uint8_t>(TxStatus::Sent));
}

TEST_CASE("our own frame relayed back to us is not relayed again") {
  Rig r;
  r.phoneSend(kRoom, kBroadcastId, 77, kPayload);
  r.run(1);
  REQUIRE(r.radio.sent.size() == 1);
  Frame echo = decoded(r.radio.sent[0]);
  echo.ttl = 2;
  Bytes b(kMaxFrame);
  b.resize(encodeFrame(echo, b.data(), b.size()));
  r.hear(b);
  r.run(3000);
  CHECK(r.radio.sent.size() == 1);
  CHECK(r.phone.of(BleKind::Recv).empty());
}

TEST_CASE("channel access: waits for 50 ms of quiet and for AUX") {
  Rig r;
  r.hear(frameBytes(kRoom, 0x0C0D, 0x7777, 1, 0, kPayload));  // heard just now
  r.phoneSend(kRoom, kBroadcastId, 8, kPayload);
  r.run(49);
  CHECK(r.radio.sent.empty());
  r.radio.isReady = false;
  r.run(100);
  CHECK(r.radio.sent.empty());
  r.radio.isReady = true;
  r.run(1);
  CHECK(r.radio.sent.size() == 1);
}

TEST_CASE("airtime guard: a burst of 3, then 1 originated frame per 2 s") {
  Rig r;
  for (uint32_t id = 1; id <= 5; id++) r.phoneSend(kRoom, kBroadcastId, id, kPayload);
  r.run(10);
  CHECK(r.radio.sent.size() == 3);
  r.run(1980);
  CHECK(r.radio.sent.size() == 3);
  r.run(20);
  CHECK(r.radio.sent.size() == 4);
  r.run(2000);
  CHECK(r.radio.sent.size() == 5);
  CHECK(r.phone.of(BleKind::TxDone).size() == 5);
}

TEST_CASE("relays don't use airtime tokens") {
  Rig r;
  for (uint32_t id = 1; id <= 3; id++) r.phoneSend(kRoom, kBroadcastId, id, kPayload);
  r.run(10);
  REQUIRE(r.radio.sent.size() == 3);  // tokens used up
  r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, 99, 3, kPayload));
  r.run(300);
  CHECK(r.radio.sent.size() == 4);
}

TEST_CASE("queue of 16: oldest relay dropped first; QUEUE_FULL when only our own remain") {
  Rig r;
  r.radio.isReady = false;  // nothing leaves
  for (uint32_t id = 1; id <= 16; id++) {
    r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, id, 3, kPayload));
  }
  CHECK(r.node.queueDepth() == 16);
  r.phoneSend(kRoom, kBroadcastId, 1000, kPayload);
  CHECK(r.node.queueDepth() == 16);
  CHECK(r.node.stats().queueDrops == 1);
  for (uint32_t id = 1001; id < 1016; id++) r.phoneSend(kRoom, kBroadcastId, id, kPayload);
  CHECK(r.node.stats().queueDrops == 16);  // every relay is gone
  r.phoneSend(kRoom, kBroadcastId, 2000, kPayload);
  auto done = r.phone.of(BleKind::TxDone);
  REQUIRE(done.size() == 1);
  CHECK(done[0].msgId == 2000);
  CHECK(done[0].status == static_cast<uint8_t>(TxStatus::QueueFull));
}

TEST_CASE("radio error is reported to the phone") {
  Rig r;
  r.radio.fail = true;
  r.phoneSend(kRoom, kBroadcastId, 5, kPayload);
  r.run(1);
  auto done = r.phone.of(BleKind::TxDone);
  REQUIRE(done.size() == 1);
  CHECK(done[0].status == static_cast<uint8_t>(TxStatus::RadioError));
}

TEST_CASE("a battery change of 50 mV or more is pushed to the phone (fix 8)") {
  Rig r;
  r.node.setBatteryMv(4000);  // from unknown: pushed
  REQUIRE(r.phone.of(BleKind::NodeInfo).size() == 1);
  r.node.setBatteryMv(3970);  // -30 mV: kept, not pushed
  r.node.setBatteryMv(3955);
  CHECK(r.phone.of(BleKind::NodeInfo).size() == 1);
  r.node.setBatteryMv(3945);  // slow drain: -55 mV since the phone was told
  auto info = r.phone.of(BleKind::NodeInfo);
  REQUIRE(info.size() == 2);
  CHECK(info[1].batteryMv == 3945);
  r.node.setBatteryMv(3920);  // -25 mV since then: not pushed
  CHECK(r.phone.of(BleKind::NodeInfo).size() == 2);
}

TEST_CASE("GET_INFO, SET_TTL and GET_PEERS") {
  Rig r;
  r.node.setBatteryMv(3900);
  r.phone.got.clear();  // the battery push above
  r.phoneCmd(BleKind::GetInfo);
  auto info = r.phone.of(BleKind::NodeInfo);
  REQUIRE(info.size() == 1);
  CHECK(info[0].nodeId == 0x1A2B);
  CHECK(info[0].protoVer == 1);
  CHECK(info[0].defaultTtl == 3);
  CHECK(info[0].batteryMv == 3900);
  CHECK(std::string(info[0].fwVersion) == "0.2.0");

  r.phoneCmd(BleKind::SetTtl, 5);
  CHECK(r.node.defaultTtl() == kTtlCap);  // 5 is above the cap
  CHECK(r.phone.of(BleKind::NodeInfo).back().defaultTtl == kTtlCap);
  r.phoneCmd(BleKind::SetTtl, 2);
  CHECK(r.node.defaultTtl() == 2);

  Bytes ann(32, 0x42);
  const char* nick = "Ada";
  ann.insert(ann.end(), nick, nick + 3);
  const Bytes a1 = frameBytes(kAnnounce, 0x2E11, kBroadcastId, 10, 0, ann);
  r.hear(a1, -80);
  r.now += 5000;
  const Bytes a2 = frameBytes(kAnnounce, 0x5A0C, kBroadcastId, 11, 0, ann);
  r.hear(a2, -100);
  r.now += 2000;
  r.phoneCmd(BleKind::GetPeers);
  auto peers = r.phone.of(BleKind::Peer);
  REQUIRE(peers.size() == 2);
  CHECK(peers[0].ageS == 7);
  CHECK(peers[0].rssi == -80);
  CHECK(Bytes(peers[0].data, peers[0].data + peers[0].dataLen) == a1);
  CHECK(peers[1].ageS == 2);
}

TEST_CASE("board name: told to the phone, saved once, kept after a restart") {
  struct Names : MeshObserver {
    std::vector<std::string> saved;
    void onNameChanged(const char* n) override { saved.push_back(n); }
  } obs;
  FakeRadio radio;
  FakePhone phone;
  ZeroRng rng;
  MeshNode node(Rig::withId(Rig::plain(), 0x1A2B), radio, rng, &phone, &obs);
  auto write = [&](const std::string& body) {
    const Bytes raw(body.begin(), body.end());
    node.onPhoneMessage(raw.data(), raw.size(), 0);
  };
  auto told = [&] { return std::string(phone.of(BleKind::NodeName).back().name); };
  write("\x02");  // GET_INFO: NODE_INFO first, then the name
  REQUIRE(phone.got.size() == 2);
  CHECK(phone.got[0].kind == BleKind::NodeInfo);
  CHECK(told().empty());

  write("\x08" "Temi's board");
  CHECK(told() == "Temi's board");
  write("\x08" "Temi's board");  // the same again: answered, not saved again
  CHECK(phone.of(BleKind::NodeName).size() == 3);
  write("\x08" "this name is much too long");
  write("\x08" "two\nlines");
  CHECK(phone.of(BleKind::NodeName).size() == 3);
  CHECK(std::string(node.name()) == "Temi's board");
  write("\x08");
  CHECK(told().empty());
  CHECK(obs.saved == std::vector<std::string>{"Temi's board", ""});

  node.loadName("Kofi");  // as at start-up: nobody is told
  CHECK(std::string(node.name()) == "Kofi");
  node.loadName("damaged\x01");
  CHECK(std::string(node.name()) == "Kofi");
  CHECK(obs.saved.size() == 2);
}

TEST_CASE("a newer announce replaces the cached one for that node") {
  Rig r;
  Bytes ann(35, 0x01);
  r.hear(frameBytes(kAnnounce, 0x2E11, kBroadcastId, 10, 0, ann));
  r.hear(frameBytes(kAnnounce, 0x2E11, kBroadcastId, 11, 0, ann));
  r.phoneCmd(BleKind::GetPeers);
  auto peers = r.phone.of(BleKind::Peer);
  REQUIRE(peers.size() == 1);
  CHECK(decoded(Bytes(peers[0].data, peers[0].data + peers[0].dataLen)).msgId == 11);
}

TEST_CASE("nodes answer pings with the request's msg_id") {
  Rig r;
  r.hear(frameBytes(kPing, 0x0C0D, kBroadcastId, 0xCAFEF00D, 0, {}));
  r.run(60);  // 50 ms of quiet after what we just heard
  REQUIRE(r.radio.sent.size() == 1);
  const Frame f = decoded(r.radio.sent[0]);
  CHECK(f.type == kPing);
  CHECK(f.src == 0x1A2B);
  CHECK(f.dst == 0x0C0D);
  REQUIRE(f.len == 4);
  CHECK(f.payload[0] == 0xCA);
  CHECK(f.payload[3] == 0x0D);
  CHECK(r.phone.of(BleKind::TxDone).empty());  // not the phone's frame
}

TEST_CASE("no phone connected: frames still relay, nothing is notified") {
  Rig r;
  r.phone.isConnected = false;
  r.hear(frameBytes(kRoom, 0x0C0D, kBroadcastId, 1, 2, kPayload));
  r.run(2000);
  CHECK(r.phone.got.empty());
  CHECK(r.radio.sent.size() == 1);
}

TEST_CASE("bad frames are counted and ignored") {
  Rig r;
  Bytes b = frameBytes(kRoom, 0x0C0D, kBroadcastId, 1, 2, kPayload);
  b[12] ^= 0xFF;
  r.hear(b);
  r.run(2000);
  CHECK(r.node.stats().rxBad == 1);
  CHECK(r.radio.sent.empty());
  CHECK(r.phone.got.empty());
}

TEST_CASE("slotted relays: a far (weak) node relays before a near (strong) one") {
  MeshConfig c = Rig::plain();
  c.relaySlots = MeshConfig{}.relaySlots;  // firmware default: 8 slots
  Rig far(0x1A2B, c);
  Rig near(0x1A2B, c);
  const Bytes in = frameBytes(kRoom, 0x0C0D, kBroadcastId, 9, 3, kPayload);
  far.hear(in, -118);
  near.hear(in, -62);
  uint32_t farAt = 0, nearAt = 0;
  for (uint32_t t = 0; t < 10000 && (farAt == 0 || nearAt == 0); t++) {
    far.run(1);
    near.run(1);
    if (farAt == 0 && !far.radio.sent.empty()) farAt = t + 1;
    if (nearAt == 0 && !near.radio.sent.empty()) nearAt = t + 1;
  }
  REQUIRE(farAt > 0);
  REQUIRE(nearAt > farAt);
  // A whole slot apart at least: one packet's airtime + UART hand-off.
  CHECK(nearAt - farAt >= far.node.airtimeMs(in.size()));
  CHECK(farAt >= 200);
}

TEST_CASE("airtime estimate: a full 200-byte frame holds the channel ~0.7 s") {
  Rig r;
  CHECK(r.node.airtimeMs(200) == 696);
  CHECK(r.node.airtimeMs(13) == 73);
}

TEST_CASE("TX_DONE waits until the radio has really sent the frame") {
  Rig r;
  r.radio.state = TxState::Pending;
  r.phoneSend(kRoom, kBroadcastId, 0x55, kPayload);
  r.run(3000);
  CHECK(r.radio.sent.size() == 1);
  CHECK(r.phone.of(BleKind::TxDone).empty());
  r.radio.state = TxState::Done;
  r.run(1);
  REQUIRE(r.phone.of(BleKind::TxDone).size() == 1);
  CHECK(r.phone.of(BleKind::TxDone)[0].status == static_cast<uint8_t>(TxStatus::Sent));

  r.radio.state = TxState::Pending;
  r.phoneSend(kRoom, kBroadcastId, 0x56, kPayload);
  r.run(3000);
  r.radio.state = TxState::Failed;
  r.run(1);
  REQUIRE(r.phone.of(BleKind::TxDone).size() == 2);
  CHECK(r.phone.of(BleKind::TxDone)[1].msgId == 0x56);
  CHECK(r.phone.of(BleKind::TxDone)[1].status == static_cast<uint8_t>(TxStatus::RadioError));
}

TEST_CASE("sending still works after weeks of silence") {
  Rig r;
  r.now = 1000;
  r.hear(frameBytes(kRoom, 0x0C0D, 0x7777, 1, 0, kPayload));
  r.now += 0x80000032u;  // ~25 days: a stored deadline would look like the future
  r.phoneSend(kRoom, kBroadcastId, 0x57, kPayload);
  r.run(3000);
  CHECK(r.radio.sent.size() == 1);
}

TEST_CASE("the peer cache keeps a signed announce when a short one follows") {
  Rig r;
  Bytes key(32, 7);
  Bytes full = key, brief = key;
  full.resize(140, 1);
  brief.push_back('A');
  r.hear(frameBytes(kAnnounce, 0x0C0D, kBroadcastId, 1, 0, full));
  r.now += 5000;
  r.hear(frameBytes(kAnnounce, 0x0C0D, kBroadcastId, 2, 0, brief));
  r.phoneCmd(BleKind::GetPeers);
  auto peers = r.phone.of(BleKind::Peer);
  REQUIRE(peers.size() == 1);
  CHECK(peers[0].dataLen == full.size() + kFrameOverhead);
  CHECK(peers[0].ageS == 0);
  // Somebody else on that board: the newest counts.
  brief[0] = 8;
  r.hear(frameBytes(kAnnounce, 0x0C0D, kBroadcastId, 3, 0, brief));
  r.phoneCmd(BleKind::GetPeers);
  CHECK(r.phone.of(BleKind::Peer).back().dataLen == brief.size() + kFrameOverhead);
}
