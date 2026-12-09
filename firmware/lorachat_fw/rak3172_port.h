// The RAK3172's UART (Serial1) and RST line, for the pure-C++ driver in
// src/rak3172 (Arduino-specific glue, DECISIONS #77).
#pragma once
#include <Arduino.h>

#include "board_pins.h"
#include "src/rak3172/rak3172.h"

#if defined(LORACHAT_RADIO_RAK3172)

class ArduinoRakPort : public rak::Port {
 public:
  void begin() {
    // RST driven HIGH (module running) before anything else: never floating.
    digitalWrite(pins::kRakReset, HIGH);
    pinMode(pins::kRakReset, OUTPUT);
    // Room for a whole "+EVT:RXP2P:...:<400 hex>" line and an AT+PSEND line.
    Serial1.setRxBufferSize(1024);
    Serial1.setTxBufferSize(1024);
    Serial1.begin(pins::kRakBaud, SERIAL_8N1, pins::kRadioRx, pins::kRadioTx);
  }
  // availableForWrite() may only count the 128-byte hardware FIFO on core 2.0.x,
  // which would hold back every AT+PSEND (up to 413 bytes). write() blocks until
  // the TX buffer has room instead: at most ~36 ms for the longest line.
  size_t writable() const override { return 1024; }
  void write(const uint8_t* data, size_t n) override { Serial1.write(data, n); }
  int read() override { return Serial1.read(); }
  void setReset(bool asserted) override { digitalWrite(pins::kRakReset, asserted ? LOW : HIGH); }
};

// Driver messages go to the USB serial console.
class SerialRakLog : public rak::Log {
 public:
  void line(const char* text) override { Serial.println(text); }
};

#endif  // LORACHAT_RADIO_RAK3172
