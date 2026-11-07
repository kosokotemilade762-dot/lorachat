// LoRaChat mesh simulator.
// Phase 1 stub: proves mesh_core links on Linux. The 20-node simulation arrives in Phase 3.
#include <cstdio>
#include "node_id.h"
#include "version.h"

int main() {
  const int kNodes = 20;
  for (int i = 0; i < kNodes; i++) {
    uint8_t mac[6] = {0x02, 0, 0, 0, 0, static_cast<uint8_t>(i + 1)};
    char id[5];
    mesh::formatNodeId(mesh::nodeIdFromMac(mac), id);
    std::printf("sim node %2d -> id %s\n", i, id);
  }
  std::printf("lorachat_sim stub OK (fw %s, protocol v%d)\n", mesh::kFirmwareVersion,
              mesh::kProtocolVersion);
  return 0;
}
