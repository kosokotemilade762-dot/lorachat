// Relay cache (PROTOCOL.md §6.5): DMs for boards that are away.
#include <doctest/doctest.h>

#include <cstring>
#include <memory>
#include <set>
#include <vector>

#include "ble_msg.h"
#include "frame.h"
#include "mesh_node.h"
#include "relay_cache.h"

using namespace mesh;
using Bytes = std::vector<uint8_t>;

namespace {

constexpr uint16_t kAda = 0x0A0A, kSam = 0x5A5A, kMid = 0x3C3C, kEve = 0x4E4E;
constexpr uint32_t kMin = 60000;
constexpr uint8_t kDm = static_cast<uint8_t>(FrameType::Dm);
constexpr uint8_t kAck = static_cast<uint8_t>(FrameType::DmAck);
constexpr uint8_t kAnnounce = static_cast<uint8_t>(FrameType::Announce);

Frame make(uint8_t type, uint16_t src, uint16_t dst, uint32_t id, const Bytes& payload) {
  Frame f;
  f.type = type;
  f.ttl = 3;
  f.src = src;
  f.dst = dst;
  f.msgId = id;
  f.len = static_cast<uint8_t>(payload.size());
  std::memcpy(f.payload, payload.data(), payload.size());
  return f;
}
Frame dm(uint32_t id, uint8_t copy = 0, uint16_t src = kAda, uint16_t dst = kSam) {
  return make(kDm, src, dst, id, Bytes(40, copy));
}
Frame ackOf(const Frame& d) {
  Bytes p(16, 7);
  for (int i = 0; i < 4; i++) p[4 + i] = static_cast<uint8_t>(d.msgId >> (24 - 8 * i));
  return make(kAck, d.dst, d.src, d.msgId + 1000, p);
}
Frame hello(uint16_t src, uint32_t id) { return make(kAnnounce, src, 0xFFFF, id, Bytes(40, 1)); }

struct Rig {
  RelayCache c;
  uint32_t now = 1000;
  void hear(const Frame& f, bool direct = true, uint16_t self = kMid) {
    uint8_t b[kMaxFrame];
    const size_t n = encodeFrame(f, b, sizeof(b));
    REQUIRE(n > 0);
    c.onFrame(f, b, n, self, direct, now);
  }
  // The msg_id of the next frame it wants to send, or 0.
  uint32_t next() {
    uint8_t n = 0;
    const uint8_t* b = c.next(now, n);
    if (b == nullptr) return 0;
    Frame f;
    REQUIRE(decodeFrame(b, n, f) == FrameError::Ok);
    return f.msgId;
  }
};

}  // namespace

TEST_CASE("relay cache: sent once its board is heard, not before, twice at most") {
  Rig r;
  r.hear(dm(1));
  r.now += 5 * kMin;
  CHECK(r.next() == 0);  // nobody there
  r.hear(hello(kSam, 90));
  CHECK(r.next() == 1);
  CHECK(r.next() == 0);
  r.now += 3 * kMin;
  r.hear(hello(kSam, 91));
  CHECK(r.next() == 1);
  r.now += 3 * kMin;
  r.hear(hello(kSam, 92));
  CHECK(r.next() == 0);
}

TEST_CASE("relay cache: waits until the sender's own tries are over") {
  Rig r;
  r.hear(dm(1, 0));
  r.now += 70000;
  r.hear(dm(1, 1));  // a retry
  CHECK(r.c.size() == 1);
  r.now += 90000;  // 160 s after the first, 90 s after the last
  r.hear(hello(kSam, 90));
  CHECK(r.next() == 0);
  r.now += 40000;
  r.hear(hello(kSam, 91));
  CHECK(r.next() == 1);
}

TEST_CASE("relay cache: a confirmed DM is let go") {
  Rig r;
  r.hear(dm(1));
  r.hear(dm(2));
  Frame wrong = ackOf(dm(2));
  wrong.src = kEve;  // not from where the DM went
  r.hear(wrong);
  Frame odd = ackOf(dm(2));
  odd.len = 20;  // not a receipt
  r.hear(odd);
  r.hear(ackOf(dm(1)));
  CHECK(r.c.size() == 1);
  r.now += 5 * kMin;
  r.hear(hello(kSam, 90));
  CHECK(r.next() == 2);
  CHECK(r.next() == 0);
}

TEST_CASE("relay cache: the receipt of a DM it delivered goes back, once") {
  Rig r;
  r.hear(dm(1));
  r.now += 5 * kMin;
  r.hear(hello(kSam, 90));
  CHECK(r.next() == 1);
  r.hear(ackOf(dm(1)));
  CHECK(r.next() == 0);
  r.now += 5 * kMin;
  r.hear(hello(kSam, 91));
  CHECK(r.next() == 0);  // it's for Ada
  r.hear(hello(kAda, 92));
  CHECK(r.next() == 1001);
  r.now += 5 * kMin;
  r.hear(hello(kAda, 93));
  CHECK(r.next() == 0);
}

TEST_CASE("relay cache: limits, age, and what isn't kept") {
  Rig r;
  for (uint32_t i = 1; i <= 7; i++) r.hear(dm(i));
  CHECK(r.c.size() == RelayCache::kPerSource);
  for (uint16_t s = 1; s <= 5; s++) {
    for (uint32_t i = 0; i < 5; i++) r.hear(dm(100 * s + i, 0, s));
  }
  CHECK(r.c.size() == RelayCache::kCap);
  // Ours, to everyone, group messages, pictures.
  Rig q;
  q.hear(dm(1, 0, kAda, kMid));
  q.hear(dm(2, 0, kMid, kSam));
  q.hear(dm(3, 0, kAda, 0xFFFF));
  q.hear(make(static_cast<uint8_t>(FrameType::RoomMsg), kAda, 0xFFFF, 4, Bytes(40, 1)));
  q.hear(make(static_cast<uint8_t>(FrameType::ImgOffer), kAda, kSam, 5, Bytes(80, 1)));
  CHECK(q.c.size() == 0);
  // A retry doesn't make it stay longer than 30 minutes.
  q.hear(dm(6, 0));
  q.now += 29 * kMin;
  q.hear(dm(6, 1));
  q.now += 3 * kMin;
  q.hear(hello(kSam, 90));
  CHECK(q.next() == 0);
  CHECK(q.c.size() == 0);
}

TEST_CASE("relay cache: only for a board heard directly, and not if another board does it") {
  Rig r;
  r.hear(dm(1));
  r.c.onCopy(dm(1), r.now + 500);  // an ordinary relay
  r.now += 5 * kMin;
  r.hear(hello(kSam, 90), false);
  CHECK(r.next() == 0);
  r.hear(hello(kSam, 91));
  r.c.onCopy(dm(1), r.now);  // another board just sent it
  CHECK(r.next() == 0);
  r.now += 3 * kMin;
  r.hear(hello(kSam, 92));  // still no receipt
  CHECK(r.next() == 1);
  // The same after boards forgot it: not a new DM, and not a retry.
  Rig q;
  q.hear(dm(1));
  q.now += 12 * kMin;
  q.hear(dm(1));
  CHECK(q.c.kept() == 1);
  q.hear(hello(kSam, 90));
  CHECK(q.next() == 0);
  // One hop only: from another board's cache.
  Frame last = dm(2);
  last.ttl = 0;
  q.hear(last);
  CHECK(q.c.kept() == 1);
}

TEST_CASE("relay cache: a board heard a while ago may be gone again") {
  Rig r;
  r.hear(dm(1));
  r.now += 5 * kMin;
  r.hear(hello(kSam, 90));
  r.now += 3 * kMin;
  CHECK(r.next() == 0);
  r.hear(hello(kSam, 91));
  CHECK(r.next() == 1);
}

TEST_CASE("relay cache: works across the 49-day clock wrap") {
  Rig r;
  r.now = 0xFFFFFFFFu - kMin;
  r.hear(dm(1));
  r.now += 3 * kMin;
  r.hear(hello(kSam, 90));
  CHECK(r.next() == 1);
}

// ------------------------------------------------------- three real nodes

namespace {

struct Net;
struct AirRadio : Radio {
  Net* net = nullptr;
  int at = 0;
  bool isReady = true;
  bool ready() override { return isReady; }
  bool transmit(const uint8_t* d, size_t n) override;
};
struct StepRng : Rng {
  uint32_t n = 0;
  uint32_t next() override { return n += 7919; }
};
struct Net {
  AirRadio radio[4];
  StepRng rng[4];
  std::unique_ptr<MeshNode> node[4];
  bool on[4] = {true, true, true, true};
  uint32_t now = 1000;
  struct Sent {
    int from;
    Bytes b;
  };
  std::vector<Sent> air;
  std::vector<Sent> log;
  explicit Net(const std::vector<uint16_t>& ids, bool cache = true, MeshConfig c = MeshConfig{}) {
    for (size_t i = 0; i < ids.size(); i++) {
      c.nodeId = ids[i];
      c.relayCache = cache;
      radio[i].net = this;
      radio[i].at = static_cast<int>(i);
      rng[i].n = static_cast<uint32_t>(i * 131);
      node[i] = std::make_unique<MeshNode>(c, radio[i], rng[i]);
    }
  }
  void run(uint32_t ms) {
    for (const uint32_t end = now + ms; now < end; now += 5) {
      std::vector<Sent> out;
      out.swap(air);
      for (const Sent& s : out) {
        for (int i = 0; i < 4; i++) {
          if (node[i] && on[i] && i != s.from) {
            node[i]->onRadioPacket(s.b.data(), s.b.size(), -90, now);
          }
        }
      }
      for (int i = 0; i < 4; i++) {
        if (node[i] && on[i]) node[i]->tick(now);
      }
    }
  }
  int sentBy(int i, uint8_t type, uint32_t id) const {
    int n = 0;
    for (const Sent& s : log) {
      Frame f;
      if (s.from != i || decodeFrame(s.b.data(), s.b.size(), f) != FrameError::Ok) continue;
      n += f.type == type && f.msgId == id ? 1 : 0;
    }
    return n;
  }
  void from(int i, uint8_t type, uint16_t dst, uint32_t id, const Bytes& p) {
    REQUIRE(node[i]->originate(type, dst, id, p.data(), static_cast<uint8_t>(p.size()), now));
  }
};
bool AirRadio::transmit(const uint8_t* d, size_t n) {
  net->air.push_back({at, Bytes(d, d + n)});
  net->log.push_back(net->air.back());
  return true;
}

const Bytes kHello(40, 1);

}  // namespace

TEST_CASE("B1, B3: Sam is away, Ada leaves, the board between them delivers and brings the receipt") {
  Net net({kAda, kMid, kSam});
  net.on[2] = false;
  for (uint32_t id = 1; id <= 5; id++) {
    net.from(0, kDm, kSam, id, Bytes(40, static_cast<uint8_t>(id)));
    net.run(3000);
  }
  net.run(4 * kMin);
  net.on[0] = false;
  net.on[2] = true;
  net.from(2, kAnnounce, 0xFFFF, 50, kHello);
  net.run(kMin);
  CHECK(net.node[2]->inbox().size() == 5);  // all of them, once each
  for (uint32_t id = 1; id <= 5; id++) CHECK(net.sentBy(1, kDm, id) == 1);
  Frame last;  // for one hop only
  for (const Net::Sent& s : net.log) {
    Frame f;
    if (s.from == 1 && decodeFrame(s.b.data(), s.b.size(), f) == FrameError::Ok && f.type == kDm) {
      last = f;
    }
  }
  CHECK(last.ttl == 0);
  // Sam's phone confirms the first; Ada comes back.
  const Frame a = ackOf(dm(1));
  net.from(2, kAck, kAda, a.msgId, Bytes(a.payload, a.payload + a.len));
  net.run(kMin);
  net.on[0] = true;
  net.from(0, kAnnounce, 0xFFFF, 51, kHello);
  net.run(kMin);
  CHECK(net.node[0]->inbox().size() == 1);
}

TEST_CASE("without the cache none of that arrives") {
  Net net({kAda, kMid, kSam}, false);
  net.on[2] = false;
  net.from(0, kDm, kSam, 1, Bytes(40, 1));
  net.run(4 * kMin);
  net.on[2] = true;
  net.from(2, kAnnounce, 0xFFFF, 50, kHello);
  net.run(kMin);
  CHECK(net.node[2]->inbox().size() == 0);
}

TEST_CASE("nothing from the cache on a busy channel, or past the relay limits") {
  const auto arrived = [](const MeshConfig& c) {
    Net net({kAda, kMid, kSam}, true, c);
    net.on[2] = false;
    net.from(0, kDm, kSam, 1, Bytes(40, 1));
    net.run(4 * kMin);
    net.on[2] = true;
    net.from(2, kAnnounce, 0xFFFF, 50, kHello);
    net.run(12000);  // the channel is counted over 15 to 20 s
    return net.node[2]->inbox().size();
  };
  CHECK(arrived(MeshConfig{}) == 1);
  MeshConfig busy;
  busy.cacheBusyPermille = 0;  // the announce alone is too much
  CHECK(arrived(busy) == 0);
  MeshConfig limited;
  limited.relayTotalBurst = 0;
  CHECK(arrived(limited) == 0);
}

TEST_CASE("B2: a DM that arrived is never sent again; two holders send it once") {
  Net net({kAda, kMid, kSam, kEve});
  net.from(0, kDm, kSam, 1, Bytes(40, 1));
  net.run(5000);
  const Frame a = ackOf(dm(1));
  net.from(2, kAck, kAda, a.msgId, Bytes(a.payload, a.payload + a.len));
  net.run(4 * kMin);
  const int before = net.sentBy(1, kDm, 1) + net.sentBy(3, kDm, 1);
  net.from(2, kAnnounce, 0xFFFF, 50, kHello);
  net.run(kMin);
  CHECK(net.sentBy(1, kDm, 1) + net.sentBy(3, kDm, 1) == before);

  net.on[2] = false;
  net.from(0, kDm, kSam, 2, Bytes(40, 2));
  net.run(4 * kMin);
  const int first = net.sentBy(1, kDm, 2) + net.sentBy(3, kDm, 2);
  net.on[0] = false;
  net.on[2] = true;
  net.from(2, kAnnounce, 0xFFFF, 52, kHello);
  net.run(kMin);
  CHECK(net.sentBy(1, kDm, 2) + net.sentBy(3, kDm, 2) == first + 1);
  CHECK(net.node[2]->inbox().size() == 2);  // each DM once
}

namespace {

// Ada's DMs 1 to n wait at the board in the middle (radio 1); then Ada is off
// and Sam's board has just said hello.
void waiting(Net& net, uint32_t n) {
  net.on[2] = false;
  for (uint32_t id = 1; id <= n; id++) {
    net.from(0, kDm, kSam, id, Bytes(40, static_cast<uint8_t>(id)));
    net.run(3000);
  }
  net.run(4 * kMin);
  net.on[0] = false;
  net.on[2] = true;
  net.log.clear();
}
Bytes raw(const Frame& f) {
  Bytes b(kMaxFrame);
  b.resize(encodeFrame(f, b.data(), b.size()));
  return b;
}
void hears(Net& net, int i, const Frame& f) {
  const Bytes b = raw(f);
  net.node[i]->onRadioPacket(b.data(), b.size(), -90, net.now);
}

}  // namespace

TEST_CASE("B2: a receipt also stops the copy that was about to go") {
  Net net({kAda, kMid, kSam});
  waiting(net, 1);
  net.radio[1].isReady = false;
  hears(net, 1, hello(kSam, 50));
  net.run(6000);  // queued by now
  hears(net, 1, ackOf(dm(1)));
  net.radio[1].isReady = true;
  net.run(kMin);
  CHECK(net.sentBy(1, kDm, 1) == 0);
}

TEST_CASE("relay cache: 5 s between two, also after the radio was busy") {
  Net net({kAda, kMid, kSam});
  waiting(net, 3);
  net.radio[1].isReady = false;
  hears(net, 1, hello(kSam, 50));
  net.run(25000);
  net.radio[1].isReady = true;
  net.run(4000);
  int sent = 0;
  for (uint32_t id = 1; id <= 3; id++) sent += net.sentBy(1, kDm, id);
  CHECK(sent == 1);
  net.run(kMin);
  for (uint32_t id = 1; id <= 3; id++) CHECK(net.sentBy(1, kDm, id) == 1);
}

TEST_CASE("relay cache: waits when the channel got busy meanwhile") {
  Net net({kAda, kMid, kSam});
  waiting(net, 1);
  net.radio[1].isReady = false;
  hears(net, 1, hello(kSam, 50));
  net.run(6000);
  for (uint32_t i = 0; i < 80; i++) {
    hears(net, 1, make(static_cast<uint8_t>(FrameType::RoomMsg), kEve, 0xFFFF, 900 + i, Bytes(180, 1)));
  }
  net.radio[1].isReady = true;
  net.run(5000);
  CHECK(net.sentBy(1, kDm, 1) == 0);
  net.run(kMin);
  CHECK(net.sentBy(1, kDm, 1) == 1);
}

TEST_CASE("relay cache: held back by the relay limits isn't sent, so it stays") {
  MeshConfig c;
  c.relayTotalBurst = 1;
  c.relayTotalIntervalMs = 30000;
  Net net({kAda, kMid, kSam}, true, c);
  waiting(net, 1);
  Frame other = make(static_cast<uint8_t>(FrameType::RoomMsg), kAda, 0xFFFF, 900, Bytes(40, 1));
  hears(net, 1, other);  // takes the only place
  hears(net, 1, hello(kSam, 50));
  net.run(5000);
  CHECK(net.node[1]->cache().sent() == 0);
  net.run(kMin);
  CHECK(net.sentBy(1, kDm, 1) == 1);
}

TEST_CASE("relay cache: straight from Sam doesn't depend on our own hop setting") {
  for (const uint8_t ttl : {uint8_t{1}, uint8_t{4}}) {
    Net net({kAda, kMid, kSam});
    waiting(net, 1);
    net.node[1]->setDefaultTtl(ttl);
    Frame relayed = hello(kSam, 50);
    relayed.ttl = 2;
    hears(net, 1, relayed);
    net.run(20000);
    CHECK(net.sentBy(1, kDm, 1) == 0);
    hears(net, 1, hello(kSam, 51));
    net.run(20000);
    CHECK(net.sentBy(1, kDm, 1) == 1);
  }
}

TEST_CASE("relay cache: one sender past its limit doesn't hold up another") {
  MeshConfig c;
  c.relayBurst = 1;
  c.relayIntervalMs = 600000;
  Net net({kAda, kMid, kSam, kEve}, true, c);
  net.on[2] = false;
  net.from(0, kDm, kSam, 1, Bytes(40, 1));
  net.run(3000);
  net.from(3, kDm, kSam, 2, Bytes(40, 2));
  net.run(11 * kMin);  // both may relay one again
  net.on[0] = net.on[3] = false;
  net.on[2] = true;
  net.log.clear();
  hears(net, 1, make(static_cast<uint8_t>(FrameType::RoomMsg), kAda, 0xFFFF, 900, Bytes(40, 1)));
  hears(net, 1, hello(kSam, 50));
  net.run(kMin);
  CHECK(net.sentBy(1, kDm, 1) == 0);
  CHECK(net.sentBy(1, kDm, 2) == 1);
}
