// RAK3172 (STM32WL / SX1262) driver in LoRa P2P mode over AT commands — STUB.
//
// Not used yet: the sketch still creates an E220. This file compiles so the
// interface stays honest, and lists what's left before a RAK3172 board can run
// LoRaChat (DECISIONS #67). To switch later:
//   1. Wire RAK3172 UART2 (TX/RX) to the C3 (pins to be chosen; avoid GPIO2/8/9/20/21).
//   2. Finish begin()/transmit()/poll() below against the RUI3 AT manual and test them.
//   3. In lorachat_fw.ino, create a RAK3172 instead of an E220.
// An E220 board can't talk to a RAK3172 board: change every board in the mesh.
#pragma once
#include <Arduino.h>

#include "src/mesh_core/frame.h"
#include "src/mesh_core/radio.h"

class RAK3172 : public mesh::Radio {
 public:
  explicit RAK3172(HardwareSerial& port) : port_(port) {}

  // Puts the module in P2P mode with the profile's settings and starts
  // continuous receive. Returns false if any AT command isn't answered "OK".
  bool begin(Stream& log, int rxPin, int txPin);

  // mesh::Radio
  bool ready() override;
  bool transmit(const uint8_t* data, size_t n) override;
  const mesh::RadioProfile& profile() const override { return profile_; }

  // Call every loop. Parses "+EVT:RXP2P:<rssi>:<snr>:<hex>" lines.
  bool poll(uint8_t* out, size_t& n, int8_t& rssi);

 private:
  bool command(const char* cmd, uint32_t timeoutMs = 500);
  bool readLine(uint32_t timeoutMs);

  HardwareSerial& port_;
  mesh::RadioProfile profile_ = mesh::rak3172Profile();
  bool busy_ = false;          // waiting for "+EVT:TXP2P DONE"
  uint32_t busySince_ = 0;
  char line_[2 * mesh::kMaxFrame + 48];
  size_t lineLen_ = 0;
};
