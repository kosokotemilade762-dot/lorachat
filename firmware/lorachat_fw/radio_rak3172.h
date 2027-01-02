// RAK3172 (STM32WLE5 + SX1262, RUI3 AT firmware) in LoRa P2P mode.
// Arduino-specific; mesh_core only sees the mesh::Radio interface.
//
// AT commands as in RAKwireless' RUI3 AT Command Manual (DECISIONS #71):
//   AT+NWM=0            P2P mode (the module restarts if it changes)
//   AT+PFREQ/PSF/PBW/PCR/PPL/PTP   frequency, SF, bandwidth index, coding
//                       rate index, preamble, TX power (5-22 dBm)
//   AT+PRECV=65533      receive continuously, still allowing AT+PSEND
//   AT+PSEND=<hex>      transmit; "OK" at once, "+EVT:TXP2P DONE" when sent
//   +EVT:RXP2P:<rssi>:<snr>:<hex>   a received packet
//   AT+CAD=1            channel activity detection before each send
// Pins: board_pins.h (LoRa Node v2.0).
#pragma once
#include <Arduino.h>

#include "src/mesh_core/frame.h"
#include "src/mesh_core/radio.h"

class RAK3172 : public mesh::Radio {
 public:
  explicit RAK3172(HardwareSerial& port) : port_(port) {}

  // Resets the module, puts it in P2P mode with the saved preset and TX power,
  // and starts continuous receive. Returns false if it didn't answer.
  bool begin(Stream& log);

  // mesh::Radio
  bool ready() override;
  bool transmit(const uint8_t* data, size_t n) override;
  mesh::TxState txState() override;
  const mesh::RadioProfile& profile() const override { return profile_; }
  // Air-rate code = RAK preset (SF/bandwidth, radio.h). Saved in flash.
  bool setAirRate(uint8_t code) override;
  bool setTxPower(int8_t dbm) override;
  int8_t txPowerDbm() const override { return txPower_; }

  // Call every loop. Returns true when a packet has arrived.
  bool poll(uint8_t* out, size_t& n, int8_t& rssi);

  bool configOk() const { return configOk_; }
  uint32_t overflows() const { return overflows_; }
  uint8_t airRateCode() const { return profile_.airRateCode; }

  // Bench (docs/BENCH_IMAGES.md): from AT+PSEND until "+EVT:TXP2P DONE".
  // Same fields as the E220's, so the console code is shared.
  struct TxTiming {
    uint32_t count = 0;
    uint32_t lastWriteMs = 0, sumWriteMs = 0, maxWriteMs = 0;
    uint32_t lastAuxLowMs = 0, sumAuxLowMs = 0;  // unused here (no AUX pin)
  };
  const TxTiming& txTiming() const { return timing_; }
  void resetTxTiming() { timing_ = TxTiming{}; }

 private:
  // Sends one AT command and waits for OK / an error. Events that arrive
  // meanwhile are kept, not lost.
  bool command(const char* cmd, uint32_t timeoutMs = 1000);
  bool readLine(uint32_t timeoutMs);
  // Handles a "+EVT:..." line; returns true if it was one.
  bool handleEvent();
  bool waitBanner(uint32_t timeoutMs);
  bool applySettings();
  void waitSent();
  bool queryP2pMode();

  HardwareSerial& port_;
  mesh::RadioProfile profile_ = mesh::rak3172Profile(mesh::kRakPresetDefault);
  int8_t txPower_ = mesh::kRakTxPowerDefault;
  bool configOk_ = false;
  bool cadOn_ = false;  // AT+CAD=1 accepted
  bool busy_ = false;  // waiting for "+EVT:TXP2P DONE"
  uint32_t busySince_ = 0;
  bool txFailed_ = false;
  bool reportsDone_ = false;  // this module has said "TXP2P DONE" at least once
  static constexpr uint32_t kRetryMs = 10000;
  uint32_t retriedAt_ = 0;
  uint32_t overflows_ = 0;
  TxTiming timing_;

  char line_[2 * 256 + 64];  // a full 256-byte foreign packet still fits
  size_t lineLen_ = 0;
  bool lineOverflow_ = false;

  // Packets received while waiting for a command's answer.
  static constexpr size_t kRxSlots = 4;
  struct RxSlot {
    uint8_t data[mesh::kMaxFrame];
    size_t n = 0;
    int8_t rssi = 0;
  };
  RxSlot rx_[kRxSlots];
  size_t rxHead_ = 0, rxCount_ = 0;
};
