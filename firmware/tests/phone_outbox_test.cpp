#include <doctest/doctest.h>

#include "phone_outbox.h"

using mesh::PhoneOutbox;

namespace {
// A message of `kind` whose second byte is `tag`, so tests can tell them apart.
void push(PhoneOutbox& box, uint8_t kind, uint8_t tag) {
  const uint8_t m[2] = {kind, tag};
  REQUIRE(box.push(m, 2));
}
uint8_t frontTag(const PhoneOutbox& box) {
  size_t n = 0;
  const uint8_t* p = box.front(n);
  REQUIRE(p != nullptr);
  return p[1];
}
}  // namespace

TEST_CASE("outbox keeps order") {
  PhoneOutbox box;
  for (uint8_t i = 0; i < 5; i++) push(box, 0x81, i);
  for (uint8_t i = 0; i < 5; i++) {
    CHECK(frontTag(box) == i);
    box.pop();
  }
  size_t n = 1;
  CHECK(box.front(n) == nullptr);
  CHECK(n == 0);
}

TEST_CASE("outbox rejects empty and oversized messages") {
  PhoneOutbox box;
  uint8_t big[mesh::kMaxBleMsg + 1] = {0x81};
  CHECK_FALSE(box.push(big, 0));
  CHECK_FALSE(box.push(big, sizeof big));
  CHECK(box.push(big, mesh::kMaxBleMsg));
}

TEST_CASE("when full, the oldest RECV/PEER goes, never a TX_DONE") {
  PhoneOutbox box;
  push(box, 0x82, 100);  // TX_DONE, oldest
  for (uint8_t i = 0; i < PhoneOutbox::kCap - 1; i++) push(box, 0x81, i);  // RECVs
  CHECK(box.size() == PhoneOutbox::kCap);
  push(box, 0x82, 200);  // another TX_DONE: RECV 0 makes room
  CHECK(box.dropped() == 1);
  CHECK(box.size() == PhoneOutbox::kCap);
  CHECK(frontTag(box) == 100);
  box.pop();
  CHECK(frontTag(box) == 1);  // RECV 0 was dropped
  // ... and the new TX_DONE is last.
  size_t last = 0;
  while (box.size() > 1) box.pop();
  CHECK(frontTag(box) == 200);
  (void)last;
}

TEST_CASE("full of TX_DONEs: the oldest one goes") {
  PhoneOutbox box;
  for (uint8_t i = 0; i < PhoneOutbox::kCap; i++) push(box, 0x82, i);
  push(box, 0x82, 99);
  CHECK(frontTag(box) == 1);
  CHECK(box.dropped() == 1);
}

TEST_CASE("wraps around the ring many times without losing anything") {
  PhoneOutbox box;
  uint8_t next = 0, expect = 0;
  for (int round = 0; round < 500; round++) {
    push(box, 0x84, next++);
    if (box.size() > 5) {  // stays well under the cap
      CHECK(frontTag(box) == expect++);
      box.pop();
    }
  }
  CHECK(box.dropped() == 0);
}
