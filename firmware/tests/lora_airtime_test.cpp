// LoRa time on air against Semtech's formula (SX1261/2 datasheet §6.1.4).
// Reference values from the Semtech LoRa calculator (explicit header, CRC on).
#include <doctest/doctest.h>

#include "lora_airtime.h"

using namespace mesh;

namespace {
LoraParams params(uint8_t sf, uint32_t bwHz, uint16_t preamble = 8) {
  LoraParams p;
  p.sf = sf;
  p.bwHz = bwHz;
  p.crDenom = 5;
  p.preamble = preamble;
  return p;
}
}  // namespace

TEST_CASE("time on air matches the Semtech calculator") {
  CHECK(loraAirtimeUs(params(7, 125000), 10) == 41216);       // 41.22 ms
  CHECK(loraAirtimeUs(params(12, 125000), 20) == 1318912);    // 1318.9 ms, LDRO on
  CHECK(loraAirtimeUs(params(9, 125000), 51) == 328704);      // 328.7 ms
  CHECK(loraAirtimeUs(params(7, 250000), 200) / 1000 == 158);
}

TEST_CASE("bad parameters give 0") {
  CHECK(loraAirtimeUs(params(6, 125000), 10) == 0);
  CHECK(loraAirtimeUs(params(13, 125000), 10) == 0);
  CHECK(loraAirtimeUs(params(7, 0), 10) == 0);
}

TEST_CASE("largest payload under the 400 ms dwell cap") {
  CHECK(loraMaxPayloadFor(params(7, 125000, 12), 400) >= 200);  // whole frames fit
  CHECK(loraMaxPayloadFor(params(8, 125000, 12), 400) < 200);   // must split
  CHECK(loraMaxPayloadFor(params(12, 125000, 12), 400) == 0);
}
