// BLE link to the phone (Arduino-specific; mesh_core only sees mesh::PhoneLink).
// PLAN.md §6, PROTOCOL.md §4: GATT peripheral "LoRaChat-XXXX", one custom service,
// RX = phone writes (one write = one BLE message), TX = node notifies.
#pragma once
#include <Arduino.h>

#include "src/mesh_core/mesh_node.h"

namespace ble_uuid {
// PROTOCOL.md §4.0. Changing these breaks every installed app.
constexpr const char* kService = "4c4f5241-4348-4154-0000-000000000000";
constexpr const char* kRx = "4c4f5241-4348-4154-0000-000000000001";  // phone -> node
constexpr const char* kTx = "4c4f5241-4348-4154-0000-000000000002";  // node -> phone
}  // namespace ble_uuid

class BleLink : public mesh::PhoneLink {
 public:
  // Starts NimBLE and advertising as "LoRaChat-XXXX".
  void begin(uint16_t nodeId);

  // Call every loop: hands queued phone writes to the mesh node (on the loop task,
  // never from the BLE task) and logs connects/disconnects.
  void poll(mesh::MeshNode& node, Stream& log, uint32_t nowMs);

  // mesh::PhoneLink
  bool connected() const override;
  void notify(const uint8_t* data, size_t n) override;

  uint32_t writesDropped() const;
};
