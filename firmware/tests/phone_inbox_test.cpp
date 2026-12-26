// Board inbox (fix 3, PROTOCOL.md §4.2, DECISIONS #77): frames heard while no
// phone is connected are kept (32, 1 hour) and handed over oldest first as
// STORED when a phone connects; overflow drops the least important first.
#include <doctest/doctest.h>

#include <cstring>
#include <vector>

#include "ble_msg.h"
#include "frame.h"
#include "mesh_node.h"
#include "node_id.h"
#include "phone_inbox.h"

using namespace mesh;
using Bytes = std::vector<uint8_t>;

namespace {

constexpr uint16_t kMe = 0x1A2B;
constexpr uint8_t kAnnounce = 1, kRoom = 2, kDm = 3, kPing = 5, kRoomAck = 9;

Bytes frame(uint8_t type, uint16_t src, uint32_t msgId, uint16_t dst = kBroadcastId,
            uint8_t ttl = 0) {
  Frame f;
  f.type = type;
  f.ttl = ttl;
  f.src = src;
  f.dst = dst;
  f.msgId = msgId;
  f.len = 4;
  f.payload[0] = static_cast<uint8_t>(msgId);
  Bytes out(kMaxFrame);
  out.resize(encodeFrame(f, out.data(), out.size()));
  return out;
}

uint32_t msgIdOf(const BleMsg& m) {
  Frame f;
  REQUIRE(decodeFrame(m.data, m.dataLen, f) == FrameError::Ok);
  return f.msgId;
}

bool push(PhoneInbox& in, uint8_t type, uint32_t id, bool broadcast, uint32_t now,
          bool known = true) {
  const Bytes b = frame(type, 0x0C01, id, broadcast ? kBroadcastId : kMe);
  return in.push(b.data(), b.size(), type, broadcast, -97, now, known);
}

struct Radio0 : Radio {
  bool ready() override { return true; }
  bool transmit(const uint8_t*, size_t) override { return true; }
};
struct Rng0 : Rng {
  uint32_t next() override { return 0; }
};
struct Phone : PhoneLink {
  bool isConnected = false;
  bool room = true;
  bool allSent = true;
  uint32_t sessionId = 1;
  bool drained() const override { return allSent; }
  uint32_t session() const override { return sessionId; }
  std::vector<BleMsg> got;
  bool connected() const override { return isConnected; }
  bool canTakeMore() const override { return isConnected && room; }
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

}  // namespace

TEST_CASE("inbox: hands frames over oldest first, with their age") {
  PhoneInbox in;
  REQUIRE(push(in, kRoom, 1, true, 1000));
  REQUIRE(push(in, kDm, 2, false, 5000));
  REQUIRE(push(in, kRoom, 3, true, 9000));
  BleMsg m;
  REQUIRE(in.pop(m, 21000));
  CHECK(m.kind == BleKind::Stored);
  CHECK(msgIdOf(m) == 1);
  CHECK(m.ageS == 20);
  CHECK(m.rssi == -97);
  REQUIRE(in.pop(m, 21000));
  CHECK(msgIdOf(m) == 2);
  CHECK(m.ageS == 16);
  REQUIRE(in.pop(m, 21000));
  CHECK(msgIdOf(m) == 3);
  CHECK_FALSE(in.pop(m, 21000));
  CHECK(in.size() == 0);
}

TEST_CASE("inbox: overflow drops the oldest broadcast frame first") {
  PhoneInbox in;
  REQUIRE(push(in, kDm, 100, false, 0));  // oldest, but addressed to us
  for (uint32_t i = 0; i < PhoneInbox::kCap - 1; i++) REQUIRE(push(in, kRoom, i, true, 10 + i));
  REQUIRE(in.size() == PhoneInbox::kCap);
  REQUIRE(push(in, kRoom, 999, true, 500));
  CHECK(in.size() == PhoneInbox::kCap);
  CHECK(in.dropped() == 1);
  BleMsg m;
  REQUIRE(in.pop(m, 600));
  CHECK(msgIdOf(m) == 100);  // the DM survived
  REQUIRE(in.pop(m, 600));
  CHECK(msgIdOf(m) == 1);  // room frame 0 (the oldest broadcast) was dropped
}

TEST_CASE("inbox: overflow with only addressed frames drops the oldest") {
  PhoneInbox in;
  for (uint32_t i = 0; i < PhoneInbox::kCap + 3; i++) REQUIRE(push(in, kDm, i, false, i));
  CHECK(in.dropped() == 3);
  BleMsg m;
  REQUIRE(in.pop(m, 100));
  CHECK(msgIdOf(m) == 3);
  uint32_t last = 3;
  while (in.pop(m, 100)) last = msgIdOf(m);
  CHECK(last == PhoneInbox::kCap + 2);  // order kept to the end
}

TEST_CASE("inbox: junk from strangers can't push out DMs from people we know") {
  PhoneInbox in;
  REQUIRE(push(in, kDm, 1, false, 0));
  REQUIRE(push(in, kDm, 2, false, 1));
  for (uint32_t i = 0; i < 200; i++) push(in, kDm, 1000 + i, false, 10 + i, false);
  CHECK(in.size() == PhoneInbox::kCap);
  BleMsg m;
  REQUIRE(in.pop(m, 300));
  CHECK(msgIdOf(m) == 1);
  REQUIRE(in.pop(m, 300));
  CHECK(msgIdOf(m) == 2);
}

TEST_CASE("inbox: full of DMs, a room frame or a stranger's is the one to go") {
  PhoneInbox in;
  for (uint32_t i = 0; i < PhoneInbox::kCap; i++) REQUIRE(push(in, kDm, i, false, i));
  CHECK_FALSE(push(in, kRoom, 900, true, 100));
  CHECK_FALSE(push(in, kDm, 901, false, 100, false));
  CHECK(in.dropped() == 2);
  BleMsg m;
  REQUIRE(in.pop(m, 200));
  CHECK(msgIdOf(m) == 0);
}

TEST_CASE("MeshNode: a DM from someone who announced outlasts a flood of made-up sources") {
  Radio0 radio;
  Rng0 rng;
  Phone phone;
  MeshConfig cfg;
  cfg.nodeId = kMe;
  MeshNode node(cfg, radio, rng, &phone);
  const Bytes hello = frame(kAnnounce, 0x0C01, 1);
  const Bytes dm = frame(kDm, 0x0C01, 2, kMe);
  node.onRadioPacket(hello.data(), hello.size(), -90, 1000);
  node.onRadioPacket(dm.data(), dm.size(), -90, 1001);
  for (uint32_t i = 0; i < 100; i++) {
    const Bytes junk = frame(kDm, static_cast<uint16_t>(0x5000 + i), 100 + i, kMe);
    node.onRadioPacket(junk.data(), junk.size(), -60, 1100 + i);
  }
  phone.isConnected = true;
  node.tick(2000);
  CHECK(msgIdOf(phone.of(BleKind::Stored).at(0)) == 2);
}

TEST_CASE("inbox: frames older than an hour are dropped, not handed over") {
  PhoneInbox in;
  REQUIRE(push(in, kDm, 1, false, 0));
  REQUIRE(push(in, kDm, 2, false, 30UL * 60 * 1000));
  BleMsg m;
  REQUIRE(in.pop(m, 61UL * 60 * 1000));
  CHECK(msgIdOf(m) == 2);
  CHECK(in.expired() == 1);
}

TEST_CASE("inbox: announces, room ACKs and pings aren't kept") {
  PhoneInbox in;
  CHECK_FALSE(push(in, kAnnounce, 1, true, 0));
  CHECK_FALSE(push(in, kRoomAck, 2, true, 0));
  CHECK_FALSE(push(in, kPing, 3, false, 0));
  CHECK(push(in, kDm, 4, false, 0));
  CHECK(in.size() == 1);
}

TEST_CASE("MeshNode: frames heard with no phone arrive as STORED on connect, in order") {
  Radio0 radio;
  Rng0 rng;
  Phone phone;
  MeshConfig cfg;
  cfg.nodeId = kMe;
  MeshNode node(cfg, radio, rng, &phone);
  uint32_t now = 1000;
  const Bytes a = frame(kRoom, 0x0C01, 11);
  const Bytes b = frame(kDm, 0x0C02, 12, kMe);
  const Bytes c = frame(kRoom, 0x0C03, 13, 0x0BBB);  // for someone else: never kept
  node.onRadioPacket(a.data(), a.size(), -90, now);
  now += 4000;
  node.onRadioPacket(b.data(), b.size(), -91, now);
  node.onRadioPacket(c.data(), c.size(), -92, now);
  node.tick(++now);
  CHECK(phone.got.empty());
  CHECK(node.inbox().size() == 2);
  CHECK(node.stats().inboxKept == 2);

  // Connected but not subscribed yet: nothing handed over.
  phone.isConnected = true;
  phone.room = false;
  node.tick(++now);
  CHECK(phone.of(BleKind::Stored).empty());

  phone.room = true;
  now += 10000;
  node.tick(now);
  const auto stored = phone.of(BleKind::Stored);
  REQUIRE(stored.size() == 2);
  CHECK(msgIdOf(stored[0]) == 11);
  CHECK(stored[0].ageS == 14);
  CHECK(stored[0].rssi == -90);
  CHECK(msgIdOf(stored[1]) == 12);
  CHECK(stored[1].ageS == 10);
  CHECK(node.inbox().size() == 0);
  CHECK(node.stats().inboxHanded == 2);

  // While connected, frames go live as RECV and aren't kept.
  const Bytes d = frame(kDm, 0x0C02, 14, kMe);
  node.onRadioPacket(d.data(), d.size(), -90, now);
  CHECK(phone.of(BleKind::Recv).size() == 1);
  CHECK(node.inbox().size() == 0);
}

TEST_CASE("MeshNode: the inbox is handed over a couple per tick") {
  Radio0 radio;
  Rng0 rng;
  Phone phone;
  MeshConfig cfg;
  cfg.nodeId = kMe;
  MeshNode node(cfg, radio, rng, &phone);
  for (uint32_t i = 0; i < 10; i++) {
    const Bytes f = frame(kDm, 0x0C02, 100 + i, kMe);
    node.onRadioPacket(f.data(), f.size(), -90, 1000 + i);
  }
  phone.isConnected = true;
  node.tick(2000);
  CHECK(phone.of(BleKind::Stored).size() == 2);
  for (uint32_t t = 2001; t < 2010; t++) node.tick(t);
  CHECK(phone.of(BleKind::Stored).size() == 10);
}

TEST_CASE("a phone that leaves mid-handover gets the frames again") {
  Radio0 radio;
  Rng0 rng;
  Phone phone;
  MeshConfig cfg;
  cfg.nodeId = kMe;
  MeshNode node(cfg, radio, rng, &phone);
  uint32_t now = 1000;
  const Bytes a = frame(kDm, 0x0C01, 21, kMe);
  node.onRadioPacket(a.data(), a.size(), -90, now);

  phone.isConnected = true;
  phone.allSent = false;  // still in the Bluetooth queue
  node.tick(++now);
  CHECK(phone.of(BleKind::Stored).size() == 1);
  CHECK(node.inbox().size() == 1);
  phone.sessionId = 2;  // dropped and back within one loop
  node.tick(++now);
  CHECK(phone.of(BleKind::Stored).size() == 2);
  phone.allSent = true;
  node.tick(++now);
  node.tick(++now);
  CHECK(phone.of(BleKind::Stored).size() == 2);
  CHECK(node.inbox().size() == 0);
  CHECK(node.stats().inboxHanded == 1);
}

TEST_CASE("the inbox doesn't keep late image pieces, only the offer") {
  CHECK(PhoneInbox::keeps(static_cast<uint8_t>(FrameType::ImgOffer)));
  CHECK_FALSE(PhoneInbox::keeps(static_cast<uint8_t>(FrameType::ImgChunk)));
  CHECK_FALSE(PhoneInbox::keeps(static_cast<uint8_t>(FrameType::ImgReq)));
}
