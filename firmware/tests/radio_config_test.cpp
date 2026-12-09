// RAK3172 P2P settings: formatting, parsing and limits (DECISIONS #77).
#include <doctest/doctest.h>

#include <cstring>

#include "radio_config.h"

using namespace rak;

TEST_CASE("defaults: 921.5 MHz, SF7/125 kHz, private sync word, CAD on") {
  RadioConfig c;
  CHECK(validate(c) == nullptr);
  char buf[64];
  REQUIRE(formatP2pSet(c, false, buf, sizeof(buf)) > 0);
  CHECK(std::strcmp(buf, "AT+P2P=921500000:7:0:0:12:22") == 0);
  REQUIRE(formatP2pSet(c, true, buf, sizeof(buf)) > 0);
  CHECK(std::strcmp(buf, "AT+P2P=921500000:7:125:0:12:22") == 0);
  CHECK(c.syncWord == 0x54C4);
  CHECK(c.cad);
  // Not a Meshtastic US slot centre (902.125 + n x 0.25 MHz).
  CHECK((c.freqHz - 902125000u) % 250000u != 0);
}

TEST_CASE("AT+P2P=? answers parse with or without the prefix, BW as index or kHz") {
  RadioConfig c;
  REQUIRE(parseP2p("AT+P2P=868000000:12:125:3:200:14", c));
  CHECK(c.freqHz == 868000000u);
  CHECK(c.sf == 12);
  CHECK(c.bwKhz == 125);
  CHECK(c.cr == 3);
  CHECK(c.preamble == 200);
  CHECK(c.txPowerDbm == 14);
  REQUIRE(parseP2p("916000000:7:1:1:8:5", c));
  CHECK(c.bwKhz == 250);
  REQUIRE(parseP2p("916000000:7:2:0:8:5", c));
  CHECK(c.bwKhz == 500);
  CHECK_FALSE(parseP2p("916000000:7:3:0:8:5", c));   // 7.8 kHz: not ours
  CHECK_FALSE(parseP2p("916000000:7:0:0:8", c));     // missing field
  CHECK_FALSE(parseP2p("916000000:7:0:0:8:5:1", c)); // extra field
  CHECK_FALSE(parseP2p("", c));
}

TEST_CASE("sync word and flags parse") {
  uint16_t s = 0;
  REQUIRE(parseSyncWord("AT+SYNCWORD=54C4", s));
  CHECK(s == 0x54C4);
  REQUIRE(parseSyncWord("0x1424", s));
  CHECK(s == 0x1424);
  CHECK_FALSE(parseSyncWord("12345", s));
  CHECK_FALSE(parseSyncWord("G1", s));
  bool f = false;
  REQUIRE(parseFlag("AT+CAD=1", f));
  CHECK(f);
  REQUIRE(parseFlag("0", f));
  CHECK_FALSE(f);
  CHECK_FALSE(parseFlag("2", f));
}

TEST_CASE("limits: US band edges, SF, BW, power") {
  RadioConfig c;
  c.freqHz = 902000000;
  CHECK(validate(c) != nullptr);  // half the channel below 902 MHz
  c.freqHz = 902062500;
  CHECK(validate(c) == nullptr);
  c.freqHz = 927950000;
  CHECK(validate(c) != nullptr);
  c = RadioConfig{};
  c.sf = 6;
  CHECK(validate(c) != nullptr);
  c = RadioConfig{};
  c.bwKhz = 62;
  CHECK(validate(c) != nullptr);
  c = RadioConfig{};
  c.txPowerDbm = 23;
  CHECK(validate(c) != nullptr);
}

TEST_CASE("presets") {
  CHECK(presetConfig(Preset::Standard).sf == 7);
  CHECK(presetConfig(Preset::Standard).bwKhz == 125);
  CHECK(presetConfig(Preset::Fast).bwKhz == 250);
  CHECK(presetConfig(Preset::LongRange).sf == 9);
  Preset p;
  REQUIRE(presetOf(presetConfig(Preset::Fast), p));
  CHECK(p == Preset::Fast);
  RadioConfig odd;
  odd.sf = 11;
  CHECK_FALSE(presetOf(odd, p));
  const mesh::LoraParams lp = loraParams(RadioConfig{});
  CHECK(lp.bwHz == 125000);
  CHECK(lp.crDenom == 5);
  CHECK(lp.preamble == 12);
}
