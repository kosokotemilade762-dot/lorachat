// mesh_core: pure C++ — no Arduino headers allowed in this folder.
#pragma once
#include <cstdint>

namespace mesh {

constexpr uint16_t kBroadcastId = 0xFFFF;

// Node ID = last 2 bytes of the MAC, mac[4] as the high byte.
// mac is in normal printed order (mac[0] is the first byte of "AA:BB:CC:DD:EE:FF").
uint16_t nodeIdFromMac(const uint8_t mac[6]);

// Formats id as 4 upper-case hex digits into out (needs 5 bytes incl. NUL).
void formatNodeId(uint16_t id, char out[5]);

}  // namespace mesh
