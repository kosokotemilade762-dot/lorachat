// BLE link to the phone (Arduino/NimBLE-specific; mesh_core only sees PhoneLink).
// GATT layout and rules: protocol/PROTOCOL.md §4.0.
#pragma once
#include <Arduino.h>
#include <NimBLEDevice.h>

#include "src/mesh_core/mesh_node.h"
#include "src/mesh_core/phone_outbox.h"

class BlePhone : public mesh::PhoneLink,
                 public NimBLEServerCallbacks,
                 public NimBLECharacteristicCallbacks {
 public:
  static constexpr const char* kServiceUuid = "4c6f5261-0001-4699-ab10-94e7f7cc31b1";
  static constexpr const char* kRxUuid = "4c6f5261-0002-4699-ab10-94e7f7cc31b1";
  static constexpr const char* kTxUuid = "4c6f5261-0003-4699-ab10-94e7f7cc31b1";

  // Starts the GATT server and advertising as `name`, or "LoRaChat-XXXX" when
  // the board has no name yet (PROTOCOL.md §4.4).
  void begin(uint16_t nodeId, const char* name);

  // The board was (re)named: advertise the new name right away.
  void setName(const char* name);

  // The name phones see while scanning.
  const std::string& advertisedName() const { return advName_; }

  enum class Event { None, Connected, Disconnected };

  // Call every loop: hands the phone's writes to `node` and sends queued
  // notifications. Reports a phone connecting or leaving (for the console).
  Event poll(mesh::MeshNode& node, uint32_t nowMs);

  // mesh::PhoneLink (called from loop only)
  bool connected() const override { return connected_; }
  void notify(const uint8_t* data, size_t n) override;

  uint16_t mtu() const { return mtu_; }
  uint32_t droppedTooBig() const { return droppedTooBig_; }
  uint32_t droppedFull() const { return outbox_.dropped(); }
  uint32_t droppedInbox() const { return droppedInbox_; }

  // NimBLE callbacks: these run on the Bluetooth task, not loop().
  void onConnect(NimBLEServer* server, ble_gap_conn_desc* desc) override;
  void onDisconnect(NimBLEServer* server, ble_gap_conn_desc* desc) override;
  void onMTUChange(uint16_t mtu, ble_gap_conn_desc* desc) override;
  void onWrite(NimBLECharacteristic* c, ble_gap_conn_desc* desc) override;

 private:
  static constexpr size_t kInboxCap = 8;
  static constexpr uint32_t kNotifyGapMs = 6;  // spacing so the stack never runs dry

  struct InMsg {
    uint8_t n = 0;
    uint8_t bytes[mesh::kMaxBleMsg] = {};
  };

  std::string defaultName_;
  std::string advName_;
  NimBLEServer* server_ = nullptr;
  NimBLECharacteristic* tx_ = nullptr;

  // Written by the Bluetooth task, read by loop(): guarded by mux_.
  portMUX_TYPE mux_ = portMUX_INITIALIZER_UNLOCKED;
  InMsg inbox_[kInboxCap];
  size_t inHead_ = 0, inLen_ = 0;
  volatile bool connectEvent_ = false;
  volatile bool disconnectEvent_ = false;
  volatile uint16_t pendingMtu_ = 23;

  // loop() only.
  bool connected_ = false;
  uint16_t mtu_ = 23;
  mesh::PhoneOutbox outbox_;
  uint32_t lastNotifyMs_ = 0;
  uint32_t droppedTooBig_ = 0;
  uint32_t droppedInbox_ = 0;  // written under mux_
};
