// Every GPIO the firmware uses, in one place (DECISIONS #77).
//
// Two builds of the same sketch:
// - default:              PCB v2, ESP32-C3 + RAK3172 (RUI3 AT, LoRa P2P, UART 115200 8N1)
// - LORACHAT_RADIO_E220:  v1 boards / breadboards, ESP32-C3 SuperMini + E220-900T22D
//   (CI passes -DLORACHAT_RADIO_E220; artifact lorachat-fw-e220-merged)
//
// Avoid GPIO2, GPIO8, GPIO9 (strapping) and GPIO20/21 (UART0) on both boards.
#pragma once

#if defined(LORACHAT_RADIO_E220)

namespace pins {
constexpr int kRadioTx = 4;   // C3 TX -> E220 RXD
constexpr int kRadioRx = 5;   // C3 RX <- E220 TXD
constexpr int kE220Aux = 3;   // HIGH = ready
constexpr int kE220M0 = 6;
constexpr int kE220M1 = 7;
}  // namespace pins

#else
#define LORACHAT_RADIO_RAK3172 1

// !!! NOT YET CONFIRMED BY THE OWNER !!!
// These are placeholders (the v1 UART pins, RST on the old M0 pin) until the v2
// PCB nets are confirmed. Check them against the schematic, then set
// kPinsConfirmed = true. The firmware prints a warning at boot until then.
namespace pins {
constexpr bool kPinsConfirmed = false;
constexpr int kRadioTx = 4;   // C3 TX -> RAK3172 UART RX
constexpr int kRadioRx = 5;   // C3 RX <- RAK3172 UART TX
constexpr int kRakReset = 6;  // C3 -> RAK3172 RST (active low; driven, never floating)
constexpr long kRakBaud = 115200;  // RUI3 default (AT+BAUD)
}  // namespace pins

#endif
