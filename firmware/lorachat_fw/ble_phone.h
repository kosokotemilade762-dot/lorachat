// BLE link to the phone (Arduino/NimBLE-specific; mesh_core only sees PhoneLink).
// GATT layout and rules, and which phones get in: protocol/PROTOCOL.md §4.0.
#pragma once
#include <Arduino.h>
#include <NimBLEDevice.h>

#include <string>

#include "src/mesh_core/mesh_node.h"
#include "src/mesh_core/phone_gate.h"
#include "src/mesh_core/phone_outbox.h"

class BlePhone : public mesh::PhoneLink,
                 public NimBLEServerCallbacks,
                 public NimBLECharacteristicCallbacks {
 public:
  static constexpr const char* kServiceUuid = "4c6f5261-0001-4699-ab10-94e7f7cc31b1";
  static constexpr const char* kRxUuid = "4c6f5261-0002-4699-ab10-94e7f7cc31b1";
  static constexpr const char* kTxUuid = "4c6f5261-0003-4699-ab10-94e7f7cc31b1";

  // Starts the GATT server and advertising as `boardName`, or as
  // "LoRaChat-XXXX" if that is empty.
  void begin(uint16_t nodeId, const char* boardName);
  // The board got another name ("" = none).
  void setBoardName(const char* boardName);
  // What phones see while scanning.
  const char* advertisedName() const { return advertised_.c_str(); }

  enum class Event { None, Connected, Disconnected };
  // Connected = a paired phone is in; one that isn't let in is never reported.

  // Call every loop: hands the phone's writes to `node` and sends queued
  // notifications. Reports a phone connecting or leaving (for the console).
  Event poll(mesh::MeshNode& node, uint32_t nowMs);

  // mesh::PhoneLink (called from loop only)
  bool connected() const override { return connected_; }
  void notify(const uint8_t* data, size_t n) override;
  // Subscribed and the outbox is mostly empty: the board inbox may go out.
  bool canTakeMore() const override;
  bool drained() const override { return outbox_.size() == 0; }
  uint32_t session() const override { return session_; }

  // Another phone may pair for the next two minutes (BOOT button, console).
  void openPairing(uint32_t nowMs);
  bool pairingOpen(uint32_t nowMs);
  // Forgets every phone: the next one that pairs owns the board.
  void forgetPhones();
  int pairedPhones() const { return NimBLEDevice::getNumBonds(); }
  // For phones that can't pair. Saved; only from the USB console.
  void setLocked(bool locked);
  bool locked();
  uint32_t refused() const { return refused_; }

  uint16_t mtu() const { return mtu_; }
  uint32_t droppedTooBig() const { return droppedTooBig_; }
  uint32_t droppedFull() const { return outbox_.dropped(); }
  uint32_t droppedInbox() const { return droppedInbox_; }

  // NimBLE callbacks: these run on the Bluetooth task, not loop().
  void onConnect(NimBLEServer* server, ble_gap_conn_desc* desc) override;
  void onDisconnect(NimBLEServer* server, ble_gap_conn_desc* desc) override;
  void onMTUChange(uint16_t mtu, ble_gap_conn_desc* desc) override;
  void onAuthenticationComplete(ble_gap_conn_desc* desc) override;
  void onWrite(NimBLECharacteristic* c, ble_gap_conn_desc* desc) override;

 private:
  static constexpr size_t kInboxCap = 8;
  static constexpr uint32_t kNotifyGapMs = 6;  // spacing so the stack never runs dry

  struct InMsg {
    uint32_t session = 0;  // the connection it came over
    uint8_t n = 0;
    uint8_t bytes[mesh::kMaxBleMsg] = {};
  };

  // The keys of one paired phone, as the Bluetooth stack stores them.
  struct Bond {
    ble_store_value_sec ours = {};
    ble_store_value_sec theirs = {};
    bool hasOurs = false, hasTheirs = false;
  };
  static constexpr int kMaxBonds = CONFIG_BT_NIMBLE_MAX_BONDS;
  void rememberBonds();
  void restoreBonds();

  std::string idName_;      // LoRaChat-XXXX
  std::string advertised_;
  NimBLEServer* server_ = nullptr;
  NimBLECharacteristic* tx_ = nullptr;

  // Written by the Bluetooth task, read by loop(): guarded by mux_.
  portMUX_TYPE mux_ = portMUX_INITIALIZER_UNLOCKED;
  InMsg inbox_[kInboxCap];
  size_t inHead_ = 0, inLen_ = 0;
  bool linkUp_ = false;
  uint32_t linkSession_ = 0;  // +1 per connection
  uint16_t pendingMtu_ = 23;
  mesh::PhoneGate gate_;
  uint16_t connHandle_ = 0;
  uint32_t refused_ = 0;
  uint32_t kickedSession_ = 0;
  // A phone we refused has paired as far as the stack is concerned: put the
  // stored keys back as they were. Nobody gets in before that is done.
  bool restoreDue_ = false;
  bool saveDue_ = false;  // a new phone paired: its keys are stored in a moment
  uint32_t saveAtMs_ = 0;

  // loop() only.
  Bond bonds_[kMaxBonds];  // the paired phones
  int bondCount_ = 0;
  bool connected_ = false;
  uint32_t session_ = 0;
  uint16_t mtu_ = 23;
  mesh::PhoneOutbox outbox_;
  uint32_t lastNotifyMs_ = 0;
  uint32_t droppedTooBig_ = 0;
  uint32_t droppedInbox_ = 0;  // written under mux_
};
