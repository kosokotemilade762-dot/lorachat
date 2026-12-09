#include "lora_airtime.h"

namespace mesh {

uint32_t loraAirtimeUs(const LoraParams& p, size_t payloadBytes) {
  if (p.sf < 7 || p.sf > 12 || p.bwHz == 0 || p.crDenom < 5 || p.crDenom > 8) return 0;
  // Symbol time in microseconds: 2^SF / BW.
  const uint64_t tSymUs = (static_cast<uint64_t>(1) << p.sf) * 1000000ull / p.bwHz;
  // Low data rate optimisation is on when a symbol lasts 16 ms or more (SF11/12 at 125 kHz).
  const int de = tSymUs >= 16000 ? 1 : 0;
  const int crc = 1, ih = 0;  // CRC on, explicit header (RUI3 P2P defaults)
  const int sf = p.sf;
  const int num = 8 * static_cast<int>(payloadBytes) - 4 * sf + 28 + 16 * crc - 20 * ih;
  const int den = 4 * (sf - 2 * de);
  int blocks = num > 0 ? (num + den - 1) / den : 0;
  const int payloadSymbols = 8 + blocks * p.crDenom;
  // Preamble: programmed symbols + 4.25 (sync word and SFD), in quarter symbols.
  const uint64_t quarterSymbols = static_cast<uint64_t>(p.preamble) * 4 + 17 +
                                  static_cast<uint64_t>(payloadSymbols) * 4;
  return static_cast<uint32_t>(quarterSymbols * tSymUs / 4);
}

size_t loraMaxPayloadFor(const LoraParams& p, uint32_t maxMs) {
  size_t best = 0;
  for (size_t n = 1; n <= 255; n++) {
    const uint32_t us = loraAirtimeUs(p, n);
    if (us == 0 || us > maxMs * 1000) break;
    best = n;
  }
  return best;
}

}  // namespace mesh
