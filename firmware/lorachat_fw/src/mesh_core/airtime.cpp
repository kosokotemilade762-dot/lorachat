// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// Airtime models for the radios (protocol/PROTOCOL.md §6.1).
#include <cmath>

#include "radio.h"

namespace mesh {

uint32_t RadioProfile::airtimeMs(size_t n) const {
  if (loraSf == 0) {
    const uint32_t rate = airRateBps == 0 ? 2400 : airRateBps;
    return overheadMs + static_cast<uint32_t>(n * 8 * 1000 / rate);
  }
  // Semtech time-on-air formula (SX126x datasheet §6.1.4), explicit header, CRC on.
  const double tSym = std::ldexp(1.0, loraSf) / static_cast<double>(loraBwHz) * 1000.0;  // ms
  const int lowRateOpt = tSym > 16.0 ? 1 : 0;
  const double num = 8.0 * n - 4.0 * loraSf + 28 + 16;
  const double den = 4.0 * (loraSf - 2 * lowRateOpt);
  double payloadSym = std::ceil(num / den) * (loraCr + 4);
  if (payloadSym < 0) payloadSym = 0;
  payloadSym += 8;
  const double ms = (loraPreamble + 4.25) * tSym + payloadSym * tSym;
  return static_cast<uint32_t>(std::ceil(ms));
}

uint8_t e220Reg0(uint8_t code) {
  // REG0 = UART 9600 (bits 7-5 = 011), 8N1 (bits 4-3 = 00), air rate (bits 2-0):
  // 010 = 2.4k, 011 = 4.8k, 100 = 9.6k, 101 = 19.2k (E220-900T22D datasheet).
  switch (code) {
    case kAirRate4k8: return 0x63;
    case kAirRate9k6: return 0x64;
    case kAirRate19k2: return 0x65;
    default: return 0x62;
  }
}

uint16_t airRateTenthsKbps(uint8_t code) {
  switch (code) {
    case kAirRate2k4: return 24;
    case kAirRate4k8: return 48;
    case kAirRate9k6: return 96;
    case kAirRate19k2: return 192;
    default: return 0;
  }
}

RadioProfile e220Profile(uint8_t code) {
  RadioProfile p;
  p.kind = RadioKind::E220;
  p.airRateCode = code <= kAirRate19k2 ? code : static_cast<uint8_t>(kAirRate2k4);
  p.airRateBps = airRateTenthsKbps(p.airRateCode) * 100u;
  // Estimate: ~30 ms of preamble + header at every rate. Replace with the
  // bench-measured figure (docs/BENCH_IMAGES.md) once known.
  p.overheadMs = 30;
  p.maxFrame = 200;
  p.uartUsPerByte = 1042;  // 9600 baud 8N1
  p.rxGapMs = 20;
  return p;
}

uint8_t rakBandwidthIndex(uint32_t bwHz) {
  if (bwHz >= 500000) return 2;
  if (bwHz >= 250000) return 1;
  return 0;
}

RadioProfile rak3172Profile(uint8_t preset) {
  RadioProfile p;
  p.kind = RadioKind::Rak3172;
  if (preset > kAirRate19k2) preset = kRakPresetDefault;
  p.airRateCode = preset;
  p.maxFrame = 200;
  static const uint8_t kSf[] = {9, 8, 7, 7};
  static const uint32_t kBw[] = {125000, 125000, 125000, 250000};
  p.loraSf = kSf[preset];
  p.loraBwHz = kBw[preset];
  p.loraCr = 1;  // 4/5
  p.loraPreamble = 8;
  // AT+PSEND carries hex at 115200 baud: 2 chars per byte, ~87 µs per char.
  p.uartUsPerByte = 174;
  p.rxGapMs = 5;
  return p;
}

uint16_t airRateTenthsKbps(RadioKind kind, uint8_t code) {
  if (kind != RadioKind::Rak3172) return airRateTenthsKbps(code);
  if (code > kAirRate19k2) return 0;
  const RadioProfile p = rak3172Profile(code);
  // LoRa bit rate = SF * BW / 2^SF * 4/(4+CR)
  const double bps = p.loraSf * static_cast<double>(p.loraBwHz) / std::ldexp(1.0, p.loraSf) * 4.0 /
                     (4.0 + p.loraCr);
  return static_cast<uint16_t>(bps / 100.0 + 0.5);
}

}  // namespace mesh
