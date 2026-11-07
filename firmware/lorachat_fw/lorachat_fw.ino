// LoRaChat node firmware.
// Phase 1 placeholder: prints node ID and firmware version on USB serial.
// Arduino-specific code lives here; portable logic lives in src/mesh_core (no Arduino calls).

#include <Arduino.h>
#include "src/mesh_core/node_id.h"
#include "src/mesh_core/version.h"

static uint16_t nodeId = 0;

static uint16_t readNodeId() {
  // getEfuseMac() packs MAC bytes little-endian: mac[0] in bits 0-7 ... mac[5] in bits 40-47.
  uint64_t raw = ESP.getEfuseMac();
  uint8_t mac[6];
  for (int i = 0; i < 6; i++) mac[i] = (raw >> (8 * i)) & 0xFF;
  return mesh::nodeIdFromMac(mac);
}

void setup() {
  Serial.begin(115200);
  uint32_t t = millis();
  while (!Serial && millis() - t < 3000) delay(10);  // give USB CDC time to attach
  nodeId = readNodeId();
}

void loop() {
  char id[5];
  mesh::formatNodeId(nodeId, id);
  Serial.printf("LoRaChat fw %s | protocol v%d | node %s | uptime %lus\n",
                mesh::kFirmwareVersion, mesh::kProtocolVersion, id,
                (unsigned long)(millis() / 1000));
  delay(2000);
}
