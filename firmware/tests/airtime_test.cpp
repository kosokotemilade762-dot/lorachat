// Radio profiles and airtime models (protocol/PROTOCOL.md §6.1) and the STATUS /
// SET_RADIO handling in MeshNode.
#include <doctest/doctest.h>

#include <vector>

#include "ble_msg.h"
#include "mesh_node.h"
#include "radio.h"

using namespace mesh;

TEST_CASE("e220 profile: airtime falls as the air rate rises") {
  // 30 ms overhead + bits / rate (estimates until the bench test).
  CHECK(e220Profile(kAirRate2k4).airtimeMs(200) == 696);
  CHECK(e220Profile(kAirRate4k8).airtimeMs(200) == 363);
  CHECK(e220Profile(kAirRate9k6).airtimeMs(200) == 196);
  CHECK(e220Profile(kAirRate19k2).airtimeMs(200) == 113);
  CHECK(e220Profile(kAirRate2k4).airtimeMs(13) == 73);
  // Unknown codes fall back to the default 2.4 kbps.
  CHECK(e220Profile(9).airRateCode == kAirRate2k4);
  CHECK(e220Profile(9).airRateBps == 2400);
}

TEST_CASE("e220 REG0 bytes match the datasheet table") {
  CHECK(e220Reg0(kAirRate2k4) == 0x62);  // the fixed config's REG0
  CHECK(e220Reg0(kAirRate4k8) == 0x63);
  CHECK(e220Reg0(kAirRate9k6) == 0x64);
  CHECK(e220Reg0(kAirRate19k2) == 0x65);
  CHECK(e220Reg0(200) == 0x62);
}

TEST_CASE("e220 UART hand-off: 9600 baud + 20 ms gap") {
  CHECK(e220Profile(kAirRate9k6).handoffMs(200) == 229);
}

TEST_CASE("rak3172 profile uses the Semtech LoRa formula") {
  const RadioProfile p = rak3172Profile();
  CHECK(p.kind == RadioKind::Rak3172);
  // SF7 / 125 kHz / CR 4/5 / preamble 8 / CRC on / explicit header
  // (values from the SX126x time-on-air formula, rounded up).
  CHECK(p.airtimeMs(10) == 42);
  CHECK(p.airtimeMs(200) == 318);
  // Low-data-rate optimisation kicks in at SF11/SF12 on 125 kHz.
  RadioProfile slow = p;
  slow.loraSf = 12;
  CHECK(slow.airtimeMs(10) == 992);
}

TEST_CASE("rak3172 presets: SF/BW per code, default SF7/125, bit-rate labels") {
  CHECK(rak3172Profile().airRateCode == kRakPresetDefault);
  CHECK(rak3172Profile(0).loraSf == 9);
  CHECK(rak3172Profile(1).loraSf == 8);
  CHECK(rak3172Profile(2).loraSf == 7);
  CHECK(rak3172Profile(3).loraBwHz == 250000);
  CHECK(rak3172Profile(9).airRateCode == kRakPresetDefault);  // unknown -> default
  // Each step is faster than the one before.
  CHECK(rak3172Profile(0).airtimeMs(200) > rak3172Profile(1).airtimeMs(200));
  CHECK(rak3172Profile(1).airtimeMs(200) > rak3172Profile(2).airtimeMs(200));
  CHECK(rak3172Profile(2).airtimeMs(200) > rak3172Profile(3).airtimeMs(200));
  CHECK(airRateTenthsKbps(RadioKind::Rak3172, 0) == 18);
  CHECK(airRateTenthsKbps(RadioKind::Rak3172, 1) == 31);
  CHECK(airRateTenthsKbps(RadioKind::Rak3172, 2) == 55);
  CHECK(airRateTenthsKbps(RadioKind::Rak3172, 3) == 109);
  CHECK(airRateTenthsKbps(RadioKind::E220, kAirRate9k6) == 96);
  CHECK(rakBandwidthIndex(125000) == 0);
  CHECK(rakBandwidthIndex(250000) == 1);
}

namespace {

struct RateRadio : Radio {
  RadioProfile p = e220Profile(kAirRate2k4);
  bool ready() override { return true; }
  bool transmit(const uint8_t*, size_t) override { return true; }
  const RadioProfile& profile() const override { return p; }
  bool setAirRate(uint8_t code) override {
    if (code > kAirRate19k2) return false;
    p = e220Profile(code);
    return true;
  }
};

struct Phone : PhoneLink {
  std::vector<BleMsg> got;
  bool connected() const override { return true; }
  void notify(const uint8_t* d, size_t n) override {
    BleMsg m;
    REQUIRE(decodeBle(d, n, m) == BleError::Ok);
    got.push_back(m);
  }
};

struct NoRng : Rng {
  uint32_t next() override { return 7; }
};

}  // namespace

TEST_CASE("GET_STATUS and SET_RADIO report the radio's rate and airtime") {
  RateRadio radio;
  Phone phone;
  NoRng rng;
  MeshConfig cfg;
  cfg.nodeId = 0x1A2B;
  MeshNode node(cfg, radio, rng, &phone);

  const uint8_t get[] = {0x06};
  node.onPhoneMessage(get, sizeof(get), 0);
  REQUIRE(phone.got.size() == 1);
  CHECK(phone.got[0].kind == BleKind::Status);
  CHECK(phone.got[0].radio == 1);
  CHECK(phone.got[0].airRate == kAirRate2k4);
  CHECK(phone.got[0].maxFrame == 200);
  CHECK(phone.got[0].airtimeMs == 696);
  CHECK(phone.got[0].queueDepth == 0);

  const uint8_t set[] = {0x05, kAirRate9k6};
  node.onPhoneMessage(set, sizeof(set), 0);
  REQUIRE(phone.got.size() == 2);
  CHECK(phone.got[1].airRate == kAirRate9k6);
  CHECK(phone.got[1].airtimeMs == 196);
  CHECK(node.airtimeMs(200) == 196);  // relay slots follow the new rate
}

namespace {
struct PowerRadio : RateRadio {
  int8_t power = 22;
  int sent = 0;
  bool transmit(const uint8_t*, size_t) override { return ++sent > 0; }
  bool setTxPower(int8_t dbm) override {
    power = dbm;
    return true;
  }
  int8_t txPowerDbm() const override { return power; }
};
}  // namespace

TEST_CASE("SET_POWER changes TX power; STATUS reports power, TX count and airtime") {
  PowerRadio radio;
  Phone phone;
  NoRng rng;
  MeshConfig cfg;
  cfg.nodeId = 0x1A2B;
  MeshNode node(cfg, radio, rng, &phone);

  const uint8_t get[] = {0x06};
  node.onPhoneMessage(get, sizeof(get), 0);
  REQUIRE(phone.got.back().kind == BleKind::Status);
  CHECK(phone.got.back().hasTxStats);
  CHECK(phone.got.back().txPower == 22);
  CHECK(phone.got.back().txCount == 0);
  CHECK(phone.got.back().airS == 0);

  const uint8_t setPower[] = {0x07, 14};
  node.onPhoneMessage(setPower, sizeof(setPower), 0);
  CHECK(radio.power == 14);
  CHECK(phone.got.back().kind == BleKind::Status);
  CHECK(phone.got.back().txPower == 14);

  const uint8_t tooLow[] = {0x07, 4};  // BAD_FIELD: ignored
  node.onPhoneMessage(tooLow, sizeof(tooLow), 0);
  CHECK(radio.power == 14);

  // Ten 200-byte frames at 2.4 kbps: 10 x 696 ms = 6.96 s on air.
  for (uint32_t i = 0; i < 10; ++i) {
    static const uint8_t payload[kMaxPayload] = {};
    uint32_t t = i * 60000;
    REQUIRE(node.originate(kTypeDebug, 0xFFFF, 100 + i, payload, kMaxPayload, t));
    for (int k = 0; k < 400 && node.queueDepth() > 0; ++k) node.tick(t += 50);
  }
  CHECK(radio.sent == 10);
  CHECK(node.stats().txCount == 10);
  CHECK(node.stats().txAirMs == 6960);
  node.onPhoneMessage(get, sizeof(get), 600000);
  CHECK(phone.got.back().txCount == 10);
  CHECK(phone.got.back().airS == 6);
}

TEST_CASE("STATUS counts queued image frames") {
  RateRadio radio;
  Phone phone;
  NoRng rng;
  MeshConfig cfg;
  cfg.nodeId = 1;
  MeshNode node(cfg, radio, rng, &phone);
  const uint8_t p[20] = {};
  REQUIRE(node.originate(static_cast<uint8_t>(FrameType::ImgChunk), 2, 10, p, 20, 0));
  REQUIRE(node.originate(static_cast<uint8_t>(FrameType::Dm), 2, 11, p, 20, 0));
  CHECK(node.imageQueued() == 1);
  node.sendStatus();
  CHECK(phone.got.back().queueDepth == 2);
  CHECK(phone.got.back().imgQueued == 1);
}
