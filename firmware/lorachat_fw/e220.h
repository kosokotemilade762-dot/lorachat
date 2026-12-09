// E220-900T22D driver for v1 boards (Arduino-specific; mesh_core only sees the
// Radio interface). Pins: board_pins.h. Config: CLAUDE.md / PLAN.md §3.
#pragma once
#include <Arduino.h>

#include "src/mesh_core/mesh_node.h"

#include "board_pins.h"

#if defined(LORACHAT_RADIO_E220)
// Only built for v1 boards (-DLORACHAT_RADIO_E220); see board_pins.h.
class E220 : public mesh::Radio {
 public:
  static const int kPinTx = pins::kRadioTx;
  static const int kPinRx = pins::kRadioRx;
  static const int kPinAux = pins::kE220Aux;
  static const int kPinM0 = pins::kE220M0;
  static const int kPinM1 = pins::kE220M1;

  // Writes the fixed config, reads it back, switches to normal mode.
  // Returns true if the read-back matches.
  bool begin(Stream& log);

  // mesh::Radio
  bool ready() override;
  bool transmit(const uint8_t* data, size_t n) override;

  // Call every loop. Returns true when a whole packet has arrived: `n` frame bytes
  // in `out` (RSSI byte stripped) and its RSSI in dBm.
  bool poll(uint8_t* out, size_t& n, int8_t& rssi);

  bool configOk() const { return configOk_; }
  uint32_t overflows() const { return overflows_; }

 private:
  bool waitAux(uint32_t timeoutMs);
  void setMode(bool m0, bool m1);
  size_t readBytes(uint8_t* buf, size_t n, uint32_t timeoutMs);

  bool configOk_ = false;
  uint32_t busyUntil_ = 0;  // UART still shifting our frame into the module
  uint8_t rx_[mesh::kMaxFrame + 1];
  size_t rxLen_ = 0;
  bool rxOverflow_ = false;
  uint32_t lastByteAt_ = 0;
  uint32_t overflows_ = 0;
};
#endif  // LORACHAT_RADIO_E220
