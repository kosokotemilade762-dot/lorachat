// E220-900T22D driver (Arduino-specific; mesh_core only sees the mesh::Radio interface).
// Pins and config: CLAUDE.md "Hardware facts" / PLAN.md §3. The only setting that
// may change is the air rate (REG0), chosen by the owner from the app or console
// and saved in flash (DECISIONS #67). Default 2.4 kbps.
#pragma once
#include <Arduino.h>

#include "src/mesh_core/radio.h"
#include "src/mesh_core/frame.h"

class E220 : public mesh::Radio {
 public:
  static const int kPinTx = 4;   // C3 TX -> E220 RXD
  static const int kPinRx = 5;   // C3 RX <- E220 TXD
  static const int kPinAux = 3;  // HIGH = ready
  static const int kPinM0 = 6;
  static const int kPinM1 = 7;

  // Loads the saved air rate, writes the config, reads it back, switches to
  // normal mode. Returns true if the read-back matches.
  bool begin(Stream& log);

  // mesh::Radio
  bool ready() override;
  bool transmit(const uint8_t* data, size_t n) override;
  mesh::TxState txState() override;
  const mesh::RadioProfile& profile() const override { return profile_; }
  // Rewrites REG0 only, reads it back, saves the rate in flash if it worked.
  bool setAirRate(uint8_t code) override;
  // The E220-900T22D is set to 22 dBm (REG1) and that stays fixed.
  int8_t txPowerDbm() const override { return 22; }

  // Call every loop. Returns true when a whole packet has arrived: `n` frame bytes
  // in `out` (RSSI byte stripped) and its RSSI in dBm.
  bool poll(uint8_t* out, size_t& n, int8_t& rssi);

  bool configOk() const { return configOk_; }
  uint32_t overflows() const { return overflows_; }
  uint8_t airRateCode() const { return profile_.airRateCode; }

  // Bench measurements of our own transmissions (docs/BENCH_IMAGES.md):
  // write = from handing the frame to the UART until AUX is HIGH again (UART +
  // airtime); auxLow = how long AUX stayed LOW (the module busy with it).
  struct TxTiming {
    uint32_t count = 0;
    uint32_t lastWriteMs = 0, sumWriteMs = 0, maxWriteMs = 0;
    uint32_t lastAuxLowMs = 0, sumAuxLowMs = 0;
  };
  const TxTiming& txTiming() const { return timing_; }
  void resetTxTiming() { timing_ = TxTiming{}; }

 private:
  bool waitAux(uint32_t timeoutMs);
  void setMode(bool m0, bool m1);
  size_t readBytes(uint8_t* buf, size_t n, uint32_t timeoutMs);
  bool writeConfig(Stream* log);
  void trackAux();
  bool handingOver();

  mesh::RadioProfile profile_ = mesh::e220Profile(mesh::kAirRate2k4);
  bool configOk_ = false;
  bool handoff_ = false;  // UART still shifting our frame into the module
  uint32_t handoffAt_ = 0, handoffMs_ = 0;
  uint8_t rx_[mesh::kMaxFrame + 1];
  size_t rxLen_ = 0;
  bool rxOverflow_ = false;
  uint32_t lastByteAt_ = 0;
  uint32_t overflows_ = 0;

  // AUX tracking for TxTiming.
  bool txPending_ = false;   // a frame was written and AUX hasn't come back HIGH yet
  uint32_t txStartMs_ = 0;
  uint32_t txExpectMs_ = 0;
  static constexpr uint32_t kStuckMs = 3000;  // the module's LBT waits 2 s at most
  bool txFailed_ = false;
  bool auxWasLow_ = false;
  uint32_t auxLowAt_ = 0;
  TxTiming timing_;
};
