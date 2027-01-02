// Scheduling of image frames in MeshNode (protocol/PROTOCOL.md §6.2):
// priority, pacing, per-source budget, queue limits, STATUS backpressure.
#include <doctest/doctest.h>

#include <algorithm>
#include <cstring>
#include <vector>

#include "ble_msg.h"
#include "frame.h"
#include "mesh_node.h"
#include "node_id.h"

using namespace mesh;
using Bytes = std::vector<uint8_t>;

namespace {

constexpr uint8_t kDm = 3, kAck = 4, kRoom = 2, kAnnounce = 1;
constexpr uint8_t kOffer = 6, kChunk = 7, kReq = 8;

struct Radio9k6 : Radio {
  RadioProfile p = e220Profile(kAirRate9k6);
  bool isReady = true;
  std::vector<Bytes> sent;
  bool ready() override { return isReady; }
  bool transmit(const uint8_t* d, size_t n) override {
    sent.emplace_back(d, d + n);
    return true;
  }
  const RadioProfile& profile() const override { return p; }
  std::vector<uint8_t> types() const {
    std::vector<uint8_t> t;
    for (const auto& b : sent) t.push_back(b[0] & 0x0F);
    return t;
  }
};

struct Phone : PhoneLink {
  bool on = true;
  std::vector<BleMsg> got;
  bool connected() const override { return on; }
  void notify(const uint8_t* d, size_t n) override {
    BleMsg m;
    REQUIRE(decodeBle(d, n, m) == BleError::Ok);
    got.push_back(m);
  }
  std::vector<BleMsg> of(BleKind k) const {
    std::vector<BleMsg> out;
    for (const auto& m : got)
      if (m.kind == k) out.push_back(m);
    return out;
  }
};

struct ZeroRng : Rng {
  uint32_t next() override { return 0; }
};

Bytes frameBytes(uint8_t type, uint16_t src, uint16_t dst, uint32_t msgId, uint8_t ttl,
                 size_t payloadLen = 40) {
  Frame f;
  f.type = type;
  f.ttl = ttl;
  f.src = src;
  f.dst = dst;
  f.msgId = msgId;
  f.len = static_cast<uint8_t>(payloadLen);
  for (size_t i = 0; i < payloadLen; i++) f.payload[i] = static_cast<uint8_t>(msgId + i);
  Bytes out(kMaxFrame);
  out.resize(encodeFrame(f, out.data(), out.size()));
  return out;
}

Bytes sendMsg(uint8_t type, uint16_t dst, uint32_t msgId, size_t payloadLen = 40) {
  Bytes b = {0x01, type, static_cast<uint8_t>(dst >> 8), static_cast<uint8_t>(dst), 3,
             static_cast<uint8_t>(msgId >> 24), static_cast<uint8_t>(msgId >> 16),
             static_cast<uint8_t>(msgId >> 8), static_cast<uint8_t>(msgId)};
  for (size_t i = 0; i < payloadLen; i++) b.push_back(static_cast<uint8_t>(i));
  return b;
}

struct Rig {
  Radio9k6 radio;
  Phone phone;
  ZeroRng rng;
  MeshConfig cfg;
  MeshNode node;
  uint32_t now = 1000;

  static MeshConfig config() {
    MeshConfig c;
    c.nodeId = 0x1A2B;
    c.relaySlots = 0;     // relays wait exactly relayDelayMinMs (200 ms)
    c.backoffMaxMs = 0;   // ZeroRng: no random backoff
    c.othersWindowMs = 0;  // crowd limits: crowd_test.cpp
    c.relayBurst = 255;
    return c;
  }
  explicit Rig(MeshConfig c = config()) : cfg(c), node(cfg, radio, rng, &phone) {}

  void fromPhone(uint8_t type, uint16_t dst, uint32_t id, size_t len = 40) {
    const Bytes b = sendMsg(type, dst, id, len);
    node.onPhoneMessage(b.data(), b.size(), now);
  }
  void hear(const Bytes& b) { node.onRadioPacket(b.data(), b.size(), -80, now); }
  void run(uint32_t ms) {
    for (uint32_t i = 0; i < ms; i++) node.tick(++now);
  }
  TxStatus lastStatusFor(uint32_t id) const {
    for (auto it = phone.got.rbegin(); it != phone.got.rend(); ++it) {
      if (it->kind == BleKind::TxDone && it->msgId == id) return static_cast<TxStatus>(it->status);
    }
    FAIL("no TX_DONE");
    return TxStatus::Invalid;
  }
};

}  // namespace

TEST_CASE("priority: ACK > DM > room > announce > image, whatever the queue order") {
  MeshConfig c = Rig::config();
  c.originBurst = 10;  // keep the text origin guard out of this test
  Rig r(c);
  r.radio.isReady = false;  // let everything queue up first
  r.fromPhone(kChunk, 0x0B0B, 1);
  r.fromPhone(kAnnounce, kBroadcastId, 2);
  r.fromPhone(kRoom, kBroadcastId, 3);
  r.fromPhone(kDm, 0x0B0B, 4);
  r.fromPhone(kAck, 0x0B0B, 5);
  r.run(10);
  CHECK(r.radio.sent.empty());
  r.radio.isReady = true;
  r.run(10000);
  CHECK(r.radio.types() == std::vector<uint8_t>{kAck, kDm, kRoom, kAnnounce, kChunk});
}

// The bridge needs no new firmware (DECISIONS #118): boards must go on treating
// envelopes (10) and location lists (11) as types they don't know.
TEST_CASE("envelopes and location lists go out after text and before images") {
  for (const uint8_t type : {uint8_t{10}, uint8_t{11}}) {
    MeshConfig c = Rig::config();
    c.originBurst = 10;
    Rig r(c);
    r.radio.isReady = false;
    r.fromPhone(kChunk, 0x0B0B, 1);
    r.fromPhone(type, kBroadcastId, 2);
    r.fromPhone(kRoom, kBroadcastId, 3);
    r.fromPhone(kDm, 0x0B0B, 4);
    r.run(10);
    r.radio.isReady = true;
    r.run(10000);
    CHECK(r.radio.types() == std::vector<uint8_t>{kDm, kRoom, type, kChunk});
  }
}

TEST_CASE("pacing: one full-frame slot between image frames, text goes in between") {
  Rig r;
  for (uint32_t i = 1; i <= 3; i++) r.fromPhone(kChunk, 0x0B0B, i, 180);
  r.run(1);
  REQUIRE(r.radio.sent.size() == 1);
  // A DM arriving now goes before the next chunk.
  r.fromPhone(kDm, 0x0B0B, 10);
  r.run(1);
  CHECK(r.radio.types() == std::vector<uint8_t>{kChunk, kDm});
  // The second chunk waits airtime(200) + hand-off(200) at 9.6 kbps.
  const RadioProfile p = e220Profile(kAirRate9k6);
  const uint32_t slot = p.airtimeMs(200) + p.handoffMs(200);
  r.run(slot - 5);
  CHECK(r.radio.sent.size() == 2);
  r.run(10);
  CHECK(r.radio.sent.size() == 3);
  r.run(slot + 10);
  CHECK(r.radio.types() == std::vector<uint8_t>{kChunk, kDm, kChunk, kChunk});
}

TEST_CASE("image frames don't use the text origin guard") {
  Rig r;
  for (uint32_t i = 1; i <= 4; i++) r.fromPhone(kChunk, 0x0B0B, i);
  r.run(5000);
  REQUIRE(r.radio.sent.size() == 4);
  // The text burst of 3 is still all there.
  for (uint32_t i = 10; i < 13; i++) r.fromPhone(kRoom, kBroadcastId, i);
  r.run(5);
  CHECK(r.radio.sent.size() == 7);
}

// A budget of 2 frames per 2 minutes makes the arithmetic exact
// (the firmware default is 12).
MeshConfig smallBudget() {
  MeshConfig c = Rig::config();
  c.imageBudgetFrames = 2;
  c.imageQueueCap = 16;
  return c;
}

TEST_CASE("per-source budget at the origin: over budget = RATE_LIMITED, then refills") {
  Rig r(smallBudget());
  r.radio.isReady = false;
  r.fromPhone(kChunk, 0x0B0B, 1);
  r.fromPhone(kChunk, 0x0B0B, 2);
  r.fromPhone(kChunk, 0x0B0B, 3);
  CHECK(r.node.imageQueued() == 2);
  CHECK(r.lastStatusFor(3) == TxStatus::RateLimited);
  // One frame's worth refills in 120 s / 2 = 60 s.
  r.run(59000);
  r.fromPhone(kChunk, 0x0B0B, 4);
  CHECK(r.lastStatusFor(4) == TxStatus::RateLimited);
  r.run(1100);
  r.fromPhone(kChunk, 0x0B0B, 5);
  CHECK(r.node.imageQueued() == 3);
  CHECK(r.node.stats().imageBudgetDrops == 2);
}

TEST_CASE("the default budget allows a 900 B thumbnail with resends (12 frames)") {
  Rig r;
  for (uint32_t id = 1; id <= 12; id++) {
    r.fromPhone(id == 1 ? kOffer : kChunk, 0x0B0B, id);
    r.run(430);  // one image slot at 9.6 kbps
  }
  CHECK(r.node.stats().imageBudgetDrops == 0);
  r.fromPhone(kChunk, 0x0B0B, 13);
  CHECK(r.lastStatusFor(13) == TxStatus::RateLimited);
}

TEST_CASE("IMG_REQ costs a quarter of a frame") {
  MeshConfig c = smallBudget();
  c.imageBudgetFrames = 1;
  Rig r(c);
  r.radio.isReady = false;
  for (uint32_t id = 1; id <= 4; id++) r.fromPhone(kReq, 0x0B0B, id, 15);
  CHECK(r.node.imageQueued() == 4);
  r.fromPhone(kReq, 0x0B0B, 5, 15);
  CHECK(r.lastStatusFor(5) == TxStatus::RateLimited);
}

TEST_CASE("relays enforce the budget per source; other sources still pass") {
  Rig r(smallBudget());
  r.radio.isReady = false;
  for (uint32_t id = 1; id <= 3; id++) r.hear(frameBytes(kChunk, 0x0C0C, 0x0D0D, id, 3));
  for (uint32_t id = 10; id <= 11; id++) r.hear(frameBytes(kChunk, 0x0E0E, 0x0D0D, id, 3));
  CHECK(r.node.imageQueued() == 4);  // 2 from each source
  CHECK(r.node.stats().imageBudgetDrops == 1);
  // Text from the same source isn't limited by the image budget.
  r.hear(frameBytes(kRoom, 0x0C0C, kBroadcastId, 20, 3));
  CHECK(r.node.queueDepth() == 5);
}

TEST_CASE("a frame refused for lack of queue room doesn't use budget") {
  MeshConfig c = smallBudget();
  c.imageQueueCap = 1;
  Rig r(c);
  r.radio.isReady = false;
  r.hear(frameBytes(kChunk, 0x0C0C, 0x0D0D, 1, 3));
  r.hear(frameBytes(kChunk, 0x0C0C, 0x0D0D, 2, 3));  // no room: dropped
  CHECK(r.node.stats().imageQueueDrops == 1);
  r.radio.isReady = true;
  r.run(1000);
  r.hear(frameBytes(kChunk, 0x0C0C, 0x0D0D, 3, 3));  // budget left for it
  CHECK(r.node.stats().imageBudgetDrops == 0);
}

TEST_CASE("at most 4 image frames queued; text still gets in") {
  Rig r;
  r.radio.isReady = false;
  for (uint32_t id = 1; id <= 5; id++) r.fromPhone(kChunk, 0x0B0B, id);
  CHECK(r.node.imageQueued() == 4);
  CHECK(r.lastStatusFor(5) == TxStatus::QueueFull);
  CHECK(r.node.stats().imageQueueDrops == 1);
  // Relayed images too.
  r.hear(frameBytes(kChunk, 0x0C0C, 0x0D0D, 77, 3));
  CHECK(r.node.imageQueued() == 4);
}

TEST_CASE("a full queue drops an image frame before any text") {
  Rig r;
  r.radio.isReady = false;
  for (uint32_t id = 1; id <= 4; id++) r.fromPhone(kChunk, 0x0B0B, id);
  // 12 relayed room messages fill the queue to 16.
  for (uint32_t id = 100; id < 112; id++) r.hear(frameBytes(kRoom, 0x0C0C, kBroadcastId, id, 3));
  REQUIRE(r.node.queueDepth() == 16);
  // One more text frame: the oldest image frame makes room, and the phone hears
  // QUEUE_FULL for it so the app sends it again later.
  r.hear(frameBytes(kRoom, 0x0C0C, kBroadcastId, 200, 3));
  CHECK(r.node.queueDepth() == 16);
  CHECK(r.node.imageQueued() == 3);
  CHECK(r.lastStatusFor(1) == TxStatus::QueueFull);
  CHECK(r.node.stats().queueDrops == 0);  // no text was dropped
}

TEST_CASE("text frames are relayed byte for byte while images are queued") {
  Rig r;
  for (uint32_t id = 1; id <= 4; id++) r.fromPhone(kChunk, 0x0B0B, id, 180);
  const Bytes dm = frameBytes(kDm, 0x0C0C, 0x0D0D, 500, 3);
  r.hear(dm);
  r.run(3000);
  Bytes relayedDm;
  for (const auto& b : r.radio.sent)
    if ((b[0] & 0x0F) == kDm) relayedDm = b;
  REQUIRE(!relayedDm.empty());
  Frame in, out;
  REQUIRE(decodeFrame(dm.data(), dm.size(), in) == FrameError::Ok);
  REQUIRE(decodeFrame(relayedDm.data(), relayedDm.size(), out) == FrameError::Ok);
  CHECK(out.ttl == in.ttl - 1);
  CHECK(std::memcmp(out.payload, in.payload, in.len) == 0);
  CHECK(out.msgId == in.msgId);
  // And it went out within one image slot of being due, not after all 4 images.
  size_t dmPos = 0;
  for (size_t i = 0; i < r.radio.sent.size(); i++)
    if ((r.radio.sent[i][0] & 0x0F) == kDm) dmPos = i;
  CHECK(dmPos <= 1);
}

TEST_CASE("STATUS is pushed when image frames come and go, not for text alone") {
  Rig r;
  r.fromPhone(kRoom, kBroadcastId, 1);
  r.run(500);
  CHECK(r.phone.of(BleKind::Status).empty());
  r.radio.isReady = false;
  r.fromPhone(kChunk, 0x0B0B, 2);
  r.fromPhone(kChunk, 0x0B0B, 3);
  r.run(1);
  auto st = r.phone.of(BleKind::Status);
  REQUIRE(st.size() == 1);
  CHECK(st[0].imgQueued == 2);
  CHECK(st[0].airRate == kAirRate9k6);
  r.radio.isReady = true;
  r.run(3000);
  st = r.phone.of(BleKind::Status);
  CHECK(st.back().imgQueued == 0);
  CHECK(st.size() <= 4);  // rate-limited
}

// ---------------------------------------------------------------- channel busy

namespace {
// Fills the channel: hears [n] full-size room frames (TTL 0, so nothing is
// relayed), one every [gapMs].
void fillChannel(Rig& r, int n, uint32_t gapMs, uint32_t firstId = 0x7000) {
  for (int i = 0; i < n; i++) {
    r.hear(frameBytes(kRoom, 0x0BBB, kBroadcastId, firstId + i, 0, 187));
    r.run(gapMs);
  }
}
}  // namespace

TEST_CASE("channel busy: share of the last ~20 s spent hearing or sending") {
  Rig r;
  CHECK(r.node.channelBusyPermille(r.now) == 0);
  // 200-byte frames take 196 ms at 9.6 kbps: one per second is ~20 % busy.
  fillChannel(r, 20, 1000);
  const uint16_t busy = r.node.channelBusyPermille(r.now);
  CHECK(busy >= 170);
  CHECK(busy <= 230);
  // Quiet for longer than the window: back to idle.
  r.run(25000);
  CHECK(r.node.channelBusyPermille(r.now) == 0);
}

TEST_CASE("channel busy: chunks and requests wait, offers and text still go") {
  MeshConfig c = Rig::config();
  c.imageBusyPermille = 100;
  Rig r(c);
  fillChannel(r, 20, 1000);
  REQUIRE(r.node.channelBusyPermille(r.now) > 100);

  r.fromPhone(kChunk, 0x2E11, 0xC1, 60);
  CHECK(r.lastStatusFor(0xC1) == TxStatus::RateLimited);
  r.fromPhone(kReq, 0x2E11, 0xC2, 15);
  CHECK(r.lastStatusFor(0xC2) == TxStatus::RateLimited);
  CHECK(r.node.stats().imageBusyDrops == 2);

  // The offer (DM-sized, ACKed) and text aren't gated.
  r.fromPhone(kOffer, 0x2E11, 0xC3, 120);
  r.fromPhone(kDm, 0x2E11, 0xC4, 60);
  r.run(3000);
  CHECK(r.lastStatusFor(0xC3) == TxStatus::Sent);
  CHECK(r.lastStatusFor(0xC4) == TxStatus::Sent);

  // A relayed chunk is dropped too.
  const size_t before = r.radio.sent.size();
  r.hear(frameBytes(kChunk, 0x0CCC, 0x0DDD, 0xC5, 3, 60));
  r.run(3000);
  CHECK(r.radio.sent.size() == before);
  CHECK(r.node.stats().imageBusyDrops == 3);

  // Once the channel is quiet again, chunks go.
  r.run(25000);
  r.fromPhone(kChunk, 0x2E11, 0xC6, 60);
  r.run(3000);
  CHECK(r.lastStatusFor(0xC6) == TxStatus::Sent);
}

TEST_CASE("image relays are cancelled after one other copy; text needs more") {
  Rig r;
  REQUIRE(r.cfg.imageSuppressAfter == 1);
  REQUIRE(r.cfg.suppressAfter >= 2);
  // A chunk to relay, then another relay's copy before our delay is over.
  r.hear(frameBytes(kChunk, 0x0CCC, 0x0DDD, 0xD1, 3, 60));
  r.hear(frameBytes(kChunk, 0x0CCC, 0x0DDD, 0xD1, 2, 60));
  // A room message with one extra copy is still relayed.
  r.hear(frameBytes(kRoom, 0x0CCC, kBroadcastId, 0xD2, 3, 60));
  r.hear(frameBytes(kRoom, 0x0CCC, kBroadcastId, 0xD2, 2, 60));
  r.run(5000);
  const auto t = r.radio.types();
  CHECK(std::count(t.begin(), t.end(), kChunk) == 0);
  CHECK(std::count(t.begin(), t.end(), kRoom) == 1);
}
