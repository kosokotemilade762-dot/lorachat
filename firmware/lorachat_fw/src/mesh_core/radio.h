// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// The radio interface every LoRa module driver implements (RAK3172 on board
// v2, E220 on the first boards), plus a RadioProfile: the numbers that say how long a packet holds the
// channel. Spec: protocol/PROTOCOL.md §6.
//
// An E220 board and a RAK3172 board can't talk to each other (different modems
// and settings), so a mesh uses one radio type throughout.
#pragma once
#include <cstddef>
#include <cstdint>

namespace mesh {

// STATUS `radio` values (PROTOCOL.md §4.2).
enum class RadioKind : uint8_t { Unknown = 0, E220 = 1, Rak3172 = 2 };

// Air-rate codes shared by SET_RADIO / STATUS (PROTOCOL.md §6.1).
enum AirRateCode : uint8_t {
  kAirRate2k4 = 0,
  kAirRate4k8 = 1,
  kAirRate9k6 = 2,
  kAirRate19k2 = 3,
};
constexpr uint8_t kAirRateUnknown = 0xFF;

// How a radio spends time on one packet. Everything is configurable so the
// bench test (docs/BENCH_IMAGES.md) can replace estimates with measurements.
struct RadioProfile {
  RadioKind kind = RadioKind::E220;
  uint8_t airRateCode = kAirRate2k4;
  uint8_t maxFrame = 200;       // largest packet the radio sends, bytes

  // Simple model (E220): airtime = overheadMs + bytes * 8 / airRateBps.
  uint32_t airRateBps = 2400;
  uint32_t overheadMs = 30;     // preamble + LoRa header, estimate

  // LoRa model (SX1262 / RAK3172): used instead when loraSf != 0.
  uint8_t loraSf = 0;           // spreading factor 5-12
  uint32_t loraBwHz = 125000;   // bandwidth
  uint8_t loraCr = 1;           // coding rate 4/(4+cr), 1-4
  uint16_t loraPreamble = 8;    // preamble symbols

  // Hand-off between the MCU and the module (E220: 9600-baud UART, ~1.04 ms
  // per byte, then a 20 ms quiet gap marks the end of a received packet).
  uint32_t uartUsPerByte = 1042;
  uint32_t rxGapMs = 20;

  // Milliseconds one frame of n bytes holds the channel.
  uint32_t airtimeMs(size_t n) const;
  // Milliseconds to move n bytes (+ RSSI byte) between module and MCU.
  uint32_t handoffMs(size_t n) const {
    return static_cast<uint32_t>((n + 1) * uartUsPerByte / 1000) + rxGapMs;
  }
};

// E220-900T22D at one of the four supported air rates (estimates until
// measured; see PROTOCOL.md §6.1). Unknown codes give the 2.4 kbps profile.
RadioProfile e220Profile(uint8_t airRateCode);
// The E220 REG0 byte for an air-rate code (UART 9600 8N1 + the rate).
uint8_t e220Reg0(uint8_t airRateCode);
// RAK3172 (SX1262) in LoRa P2P. The four air-rate codes are LoRa presets
// (PROTOCOL.md §6.1), all 125/250 kHz, coding rate 4/5, preamble 8:
//   0 = SF9/125 (~1.8 kbps, longest range)   1 = SF8/125 (~3.1 kbps)
//   2 = SF7/125 (~5.5 kbps, default)          3 = SF7/250 (~10.9 kbps)
constexpr uint8_t kRakPresetDefault = 2;
constexpr int8_t kRakTxPowerDefault = 22;  // dBm; RUI3 AT+PTP accepts 5-22
constexpr int8_t kRakTxPowerMin = 5;
constexpr int8_t kRakTxPowerMax = 22;
RadioProfile rak3172Profile(uint8_t preset = kRakPresetDefault);
// RUI3 AT+PBW index for a bandwidth (0 = 125 kHz, 1 = 250, 2 = 500).
uint8_t rakBandwidthIndex(uint32_t bwHz);
// E220 air rate in kbps × 10 for printing (24, 48, 96, 192), 0 if unknown.
uint16_t airRateTenthsKbps(uint8_t airRateCode);
// The same for any radio: the E220 rate, or the RAK preset's LoRa bit rate.
uint16_t airRateTenthsKbps(RadioKind kind, uint8_t airRateCode);

// What became of the last frame handed to transmit().
enum class TxState : uint8_t {
  Done,     // it went out (or nothing was sent yet)
  Pending,  // the module still has it
  Failed,   // the module gave up or never said it was sent
};

// A LoRa module. ready() = idle, a frame may be handed over now (E220: AUX
// HIGH). transmit() hands over one whole frame and returns false if it can't.
// Receiving is polled by the sketch, which passes packets to
// MeshNode::onRadioPacket, so this interface stays free of callbacks and
// Arduino types.
class Radio {
 public:
  virtual ~Radio() = default;
  virtual bool ready() = 0;
  virtual bool transmit(const uint8_t* data, size_t n) = 0;
  // A module that takes frames has not sent them yet: TX_DONE waits for this.
  virtual TxState txState() { return TxState::Done; }

  // Timing and size of this radio at its current settings.
  virtual const RadioProfile& profile() const { return defaultProfile_; }
  // Switches the air rate (and saves it); false if not supported or it failed.
  virtual bool setAirRate(uint8_t /*code*/) { return false; }
  // Transmit power in dBm (and saves it); false if not supported or out of range.
  virtual bool setTxPower(int8_t /*dbm*/) { return false; }
  // Current transmit power in dBm, 0 if unknown.
  virtual int8_t txPowerDbm() const { return 0; }

  bool isBusy() { return !ready(); }
  uint32_t airtimeMs(size_t n) const { return profile().airtimeMs(n); }
  size_t maxFrame() const { return profile().maxFrame; }

 private:
  RadioProfile defaultProfile_;
};

}  // namespace mesh
