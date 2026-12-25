// Crowd-safety defaults (fix 2/5, PROTOCOL.md §6.4, DECISIONS #72): TTL cap,
// 256-entry dedupe with 10-minute expiry, per-source relay rate, priority
// eviction, and no relaying when two boards are alone.
#include <doctest/doctest.h>

#include <cstring>
#include <vector>

#include "ble_msg.h"
#include "frame.h"
#include "mesh_node.h"
#include "node_id.h"

using namespace mesh;
using Bytes = std::vector<uint8_t>;

namespace {

constexpr uint8_t kAnnounce = 1, kRoom = 2, kDm = 3, kAck = 4;
const Bytes kPayload = {1, 2, 3, 4, 5, 6, 7, 8};

struct CrowdRadio : Radio {
  bool isReady = true;
  std::vector<Bytes> sent;
  bool ready() override { return isReady; }
  bool transmit(const uint8_t* d, size_t n) override {
    sent.emplace_back(d, d + n);
    return true;
  }
};

struct ZeroRng : Rng {
  uint32_t next() override { return 0; }
};

Bytes frame(uint8_t type, uint16_t src, uint32_t msgId, uint8_t ttl = 3,
            uint16_t dst = kBroadcastId, const Bytes& payload = kPayload) {
  Frame f;
  f.type = type;
  f.ttl = ttl;
  f.src = src;
  f.dst = dst;
  f.msgId = msgId;
  f.len = static_cast<uint8_t>(payload.size());
  std::memcpy(f.payload, payload.data(), payload.size());
  Bytes out(kMaxFrame);
  out.resize(encodeFrame(f, out.data(), out.size()));
  return out;
}

Frame decoded(const Bytes& b) {
  Frame f;
  REQUIRE(decodeFrame(b.data(), b.size(), f) == FrameError::Ok);
  return f;
}

// Firmware defaults, except exact relay timing.
MeshConfig crowdConfig() {
  MeshConfig c;
  c.nodeId = 0x1A2B;
  c.relaySlots = 0;
  c.backoffMaxMs = 0;
  return c;
}

struct Node {
  CrowdRadio radio;
  ZeroRng rng;
  MeshConfig cfg;
  MeshNode node;
  uint32_t now = 1000;
  explicit Node(MeshConfig c = crowdConfig()) : cfg(c), node(cfg, radio, rng) {}
  void hear(const Bytes& b) { node.onRadioPacket(b.data(), b.size(), -90, now); }
  void run(uint32_t ms) {
    for (uint32_t i = 0; i < ms; i++) node.tick(++now);
  }
  // Hear one frame from another node, so relaying is worth it.
  void meetOthers() { hear(frame(kAnnounce, 0x7777, 0xA0A0A0A0, 0)); }
};

// A DM_ACK payload (PROTOCOL.md §3.4) for the DM msgId.
Bytes ackOf(uint32_t msgId) {
  Bytes b(16, 0);
  for (int i = 0; i < 4; i++) b[4 + i] = static_cast<uint8_t>(msgId >> (24 - 8 * i));
  return b;
}

// Relays of 120 junk frames, one per second.
uint32_t floodRelays(uint8_t type, bool newSourceEachTime) {
  Node n;
  n.meetOthers();
  for (uint32_t i = 0; i < 120; i++) {
    const uint16_t src = static_cast<uint16_t>(newSourceEachTime ? 0x2000 + i : 0x2222);
    n.hear(frame(type, src, 1000 + i, 3, 0x3333, ackOf(i)));
    n.run(1000);
  }
  return n.node.stats().relayed;
}

}  // namespace

TEST_CASE("crowd defaults: TTL 3, cap 4, dedupe 256 / 10 min") {
  const MeshConfig c;
  CHECK(c.defaultTtl == 3);
  CHECK(kTtlCap == 4);
  CHECK(MeshNode::kDedupeCap == 256);
  CHECK(c.dedupeExpiryMs == 600000);
  CHECK(c.suppressAfter == 2);
}

TEST_CASE("a frame with TTL 7 is relayed with at most 3 hops left") {
  Node n;
  n.meetOthers();
  n.hear(frame(kRoom, 0x0C0D, 1, 7));
  n.run(400);
  REQUIRE(n.radio.sent.size() == 1);
  CHECK(decoded(n.radio.sent[0]).ttl == kTtlCap - 1);
}

TEST_CASE("dedupe: 256 frames remembered; the least recently heard makes room") {
  Node n;
  n.radio.isReady = false;  // keep the queue out of it
  for (uint32_t id = 1; id <= 256; id++) {
    n.now++;
    n.hear(frame(kRoom, 0x0C0D, id, 0));
  }
  CHECK(n.node.stats().rxDuplicate == 0);
  n.now++;
  n.hear(frame(kRoom, 0x0C0D, 1, 0));  // still remembered (and now recently heard)
  CHECK(n.node.stats().rxDuplicate == 1);
  n.now++;
  n.hear(frame(kRoom, 0x0C0D, 1000, 0));  // a new one pushes out id 2, the LRU
  n.now++;
  n.hear(frame(kRoom, 0x0C0D, 1, 0));
  CHECK(n.node.stats().rxDuplicate == 2);
  n.hear(frame(kRoom, 0x0C0D, 2, 0));  // forgotten: counts as new
  CHECK(n.node.stats().rxDuplicate == 2);
}

TEST_CASE("dedupe: an entry expires 10 minutes after it was last heard") {
  Node n;
  n.radio.isReady = false;
  n.hear(frame(kRoom, 0x0C0D, 5, 0));
  n.now += 9 * 60000;
  n.hear(frame(kRoom, 0x0C0D, 5, 0));  // duplicate, refreshes the entry
  CHECK(n.node.stats().rxDuplicate == 1);
  n.now += 9 * 60000;
  n.hear(frame(kRoom, 0x0C0D, 5, 0));
  CHECK(n.node.stats().rxDuplicate == 2);
  n.now += 10 * 60000;
  n.hear(frame(kRoom, 0x0C0D, 5, 0));  // expired: new again
  CHECK(n.node.stats().rxDuplicate == 2);
}

TEST_CASE("relay rate per source: burst of 8, then 1 per 5 s; others and ACKs unaffected") {
  Node n;
  n.radio.isReady = false;  // count what gets queued
  n.meetOthers();
  for (uint32_t id = 1; id <= 10; id++) n.hear(frame(kRoom, 0x0C0D, id));
  CHECK(n.node.stats().relayQueued == 8);
  CHECK(n.node.stats().relayRateDrops == 2);
  n.hear(frame(kRoom, 0x0E0F, 50));  // another source has its own bucket
  CHECK(n.node.stats().relayQueued == 9);
  n.hear(frame(kDm, 0x0E0F, 51, 0, 0x0C0D));  // a DM we heard (not relayed: TTL 0) ...
  n.hear(frame(kAck, 0x0C0D, 60, 3, 0x0E0F, ackOf(51)));  // ... so its ACK isn't limited
  CHECK(n.node.stats().relayQueued == 10);
  n.now += 5000;
  n.hear(frame(kRoom, 0x0C0D, 11));
  CHECK(n.node.stats().relayQueued == 11);
  n.hear(frame(kRoom, 0x0C0D, 12));
  CHECK(n.node.stats().relayRateDrops == 3);
}

TEST_CASE("full queue: the oldest lowest-priority relay goes first") {
  MeshConfig c = crowdConfig();
  c.relayBurst = 255;
  Node n(c);
  n.radio.isReady = false;
  n.meetOthers();
  // 4 announces (lowest text priority), then 12 room messages: 16 = full.
  for (uint32_t id = 1; id <= 4; id++) n.hear(frame(kAnnounce, 0x0C0D, id));
  for (uint32_t id = 11; id <= 22; id++) n.hear(frame(kRoom, 0x0C0D, id));
  REQUIRE(n.node.queueDepth() == 16);
  // A DM relay pushes out announce 1 (oldest of the lowest), not a room message.
  n.hear(frame(kDm, 0x0C0D, 100, 3, 0x0E0F));
  CHECK(n.node.queueDepth() == 16);
  CHECK(n.node.stats().evicted == 1);
  // Another announce is less important than nothing queued except announces:
  // it evicts the oldest announce (equal priority, older).
  n.hear(frame(kAnnounce, 0x0C0D, 5));
  CHECK(n.node.stats().evicted == 2);
  // Push out all announces with ACKs; then a new announce is itself dropped.
  for (uint32_t id = 200; id < 204; id++) n.hear(frame(kAck, 0x0C0D, id, 3, 0x0E0F));
  const uint32_t evictedBefore = n.node.stats().evicted;
  const uint32_t dropsBefore = n.node.stats().queueDrops;
  n.hear(frame(kAnnounce, 0x0C0D, 6));
  CHECK(n.node.stats().evicted == evictedBefore);
  CHECK(n.node.stats().queueDrops == dropsBefore + 1);
  // Send order still ACK > DM > room.
  n.radio.isReady = true;
  n.run(400);
  REQUIRE(!n.radio.sent.empty());
  CHECK(decoded(n.radio.sent[0]).type == kAck);
}

TEST_CASE("two boards alone: no relay; a third node turns relaying on") {
  Node n;
  n.hear(frame(kRoom, 0x0C0D, 1));
  n.run(3000);
  CHECK(n.radio.sent.empty());
  CHECK(n.node.stats().relayAlone == 1);
  CHECK(n.node.stats().relayQueued == 0);
  // A third node's announce arrives: from now on relays can help.
  n.hear(frame(kAnnounce, 0x7777, 0xBEEF, 0));
  n.hear(frame(kRoom, 0x0C0D, 2));
  n.run(3000);
  CHECK(n.radio.sent.size() == 1);
  // ... until it hasn't been heard for 30 minutes.
  n.now += 31 * 60000;
  n.hear(frame(kRoom, 0x0C0D, 3));
  n.run(3000);
  CHECK(n.radio.sent.size() == 1);
  CHECK(n.node.stats().relayAlone == 2);
}

TEST_CASE("ROOM_ACK is sent with ACK priority (PROTOCOL.md §3.9)") {
  CHECK(priorityOf(static_cast<uint8_t>(FrameType::RoomAck)) == TxPriority::Ack);
  Node n;
  n.radio.isReady = false;
  n.meetOthers();
  n.hear(frame(kRoom, 0x0C0D, 1));
  n.hear(frame(static_cast<uint8_t>(FrameType::RoomAck), 0x0E0F, 2));
  n.radio.isReady = true;
  n.run(400);
  REQUIRE(n.radio.sent.size() >= 1);
  CHECK(decoded(n.radio.sent[0]).type == static_cast<uint8_t>(FrameType::RoomAck));
}

// DECISIONS #108: a made-up sender id must not get around the relay limits.
TEST_CASE("a flood with a new sender id each time is limited") {
  CHECK(floodRelays(kDm, false) <= 32);
  CHECK(floodRelays(kDm, true) <= 46);
}

TEST_CASE("a flood of DM_ACKs for DMs nobody sent is limited") {
  CHECK(floodRelays(kAck, false) <= 32);
  CHECK(floodRelays(kAck, true) <= 46);
}

TEST_CASE("the ACK of a DM we heard is relayed, but only a few times") {
  Node n;
  n.radio.isReady = false;
  n.meetOthers();
  for (uint32_t id = 1; id <= 10; id++) n.hear(frame(kRoom, 0x0C0D, id));
  const uint32_t before = n.node.stats().relayQueued;
  n.hear(frame(kDm, 0x0E0F, 51, 0, 0x0C0D));
  for (uint32_t id = 100; id < 110; id++) n.hear(frame(kAck, 0x0C0D, id, 3, 0x0E0F, ackOf(51)));
  CHECK(n.node.stats().relayQueued == before + 4);
}

TEST_CASE("during a flood, someone already known is still relayed") {
  Node n;
  n.meetOthers();
  n.hear(frame(kRoom, 0x0C0D, 1));
  for (uint32_t i = 0; i < 100; i++) {
    n.hear(frame(kDm, static_cast<uint16_t>(0x2000 + i), 1000 + i, 3, 0x3333));
    n.run(1000);
  }
  const uint32_t before = n.node.stats().relayed;
  n.hear(frame(kRoom, 0x0C0D, 2));
  n.run(3000);
  CHECK(n.node.stats().relayed == before + 1);
}
