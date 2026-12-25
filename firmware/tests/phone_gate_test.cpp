// Who may use the board over Bluetooth (PROTOCOL.md §4.0, DECISIONS #107).
#include <doctest/doctest.h>

#include "phone_gate.h"

using mesh::PhoneGate;

namespace {
PhoneGate gate(bool hasOwner) {
  PhoneGate g;
  g.begin(true, hasOwner);
  return g;
}
}  // namespace

TEST_CASE("connecting alone gives a phone nothing") {
  PhoneGate g = gate(true);
  g.onConnect(1000);
  CHECK_FALSE(g.allowed());
  CHECK_FALSE(g.expired(1000 + PhoneGate::kKnownTimeoutMs - 1));
  CHECK(g.expired(1000 + PhoneGate::kKnownTimeoutMs));
}

TEST_CASE("a new board takes the first phone that pairs, then no stranger") {
  PhoneGate g = gate(false);
  g.onConnect(0);
  CHECK(g.onEncrypted(true, false, 30000));  // time to read the question
  CHECK(g.allowed());
  g.onDisconnect();
  CHECK_FALSE(g.allowed());
  g.onConnect(40000);
  CHECK_FALSE(g.onEncrypted(true, false, 41000));
  CHECK_FALSE(g.allowed());
}

TEST_CASE("a paired phone comes back without the button") {
  PhoneGate g = gate(true);
  g.onConnect(0);
  CHECK(g.onEncrypted(true, true, 500));
  CHECK(g.allowed());
  CHECK_FALSE(g.expired(1000000));
}

TEST_CASE("failed encryption never lets a phone in") {
  PhoneGate g = gate(false);
  g.onConnect(0);
  CHECK_FALSE(g.onEncrypted(false, true, 500));
  CHECK_FALSE(g.allowed());
}

TEST_CASE("the button lets in one new phone, for two minutes") {
  PhoneGate g = gate(true);
  g.openWindow(1000);
  g.onConnect(2000);
  CHECK(g.onEncrypted(true, false, 3000));
  g.onDisconnect();
  g.onConnect(4000);
  CHECK_FALSE(g.onEncrypted(true, false, 5000));  // used up

  g.openWindow(10000);
  CHECK(g.windowOpen(10000 + PhoneGate::kPairWindowMs - 1));
  CHECK_FALSE(g.windowOpen(10000 + PhoneGate::kPairWindowMs));
  g.onConnect(11000);
  CHECK_FALSE(g.onEncrypted(true, false, 10000 + PhoneGate::kPairWindowMs));
}

TEST_CASE("with the lock off (USB console) any phone gets in") {
  PhoneGate g = gate(true);
  g.setLocked(false);
  g.onConnect(0);
  CHECK(g.allowed());
  CHECK(g.onEncrypted(false, false, 10));
}
