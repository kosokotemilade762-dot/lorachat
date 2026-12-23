#include "node_id.h"

namespace mesh {

uint16_t nodeIdFromMac(const uint8_t mac[6]) {
  return static_cast<uint16_t>((mac[4] << 8) | mac[5]);
}

void formatNodeId(uint16_t id, char out[5]) {
  static const char kHex[] = "0123456789ABCDEF";
  out[0] = kHex[(id >> 12) & 0xF];
  out[1] = kHex[(id >> 8) & 0xF];
  out[2] = kHex[(id >> 4) & 0xF];
  out[3] = kHex[id & 0xF];
  out[4] = '\0';
}

}  // namespace mesh
