// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// LoRa time on air (Semtech SX1261/2 datasheet §6.1.4, explicit header, CRC on).
// Used for relay slot timing (MeshNode) and, from Phase R3, the 400 ms dwell cap.
#pragma once
#include <cstddef>
#include <cstdint>

namespace mesh {

struct LoraParams {
  uint8_t sf = 7;            // 7-12
  uint32_t bwHz = 125000;    // 125000, 250000, 500000
  uint8_t crDenom = 5;       // coding rate 4/5 ... 4/8 -> 5 ... 8
  uint16_t preamble = 12;    // programmed preamble symbols
};

// Microseconds a packet with `payloadBytes` holds the channel. 0 for bad params.
uint32_t loraAirtimeUs(const LoraParams& p, size_t payloadBytes);

inline uint32_t loraAirtimeMs(const LoraParams& p, size_t payloadBytes) {
  return (loraAirtimeUs(p, payloadBytes) + 999) / 1000;
}

// Largest payload whose time on air is at most `maxMs` (0 if none fits).
size_t loraMaxPayloadFor(const LoraParams& p, uint32_t maxMs);

}  // namespace mesh
