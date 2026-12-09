// rak3172: pure C++ — no Arduino headers allowed in this folder (it is unit-tested on Linux).
// LoRa P2P settings for the RAK3172 (RUI3 AT commands, DECISIONS #77).
// AT syntax checked against RAK's RUI3 AT Command Manual (P2P Instructions):
//   AT+P2P=<Frequency>:<SF>:<Bandwidth>:<Code Rate>:<Preamble>:<TX Power>
//   Bandwidth is an index (0=125, 1=250, 2=500 kHz, as in RAK's examples); the
//   manual's default string writes it in kHz ("868000000:7:125:0:8:14"), so the
//   parser accepts both.
#pragma once
#include <cstddef>
#include <cstdint>

#include "../mesh_core/lora_airtime.h"

namespace rak {

struct RadioConfig {
  // 921.500 MHz: inside 902-928 MHz, off Meshtastic's 0.25 MHz slot grid
  // (902.125 + n x 0.25), above LoRaWAN US915 uplinks (<= 914.9 MHz) and below
  // its downlinks (>= 923.3 MHz).
  uint32_t freqHz = 921500000;
  uint8_t sf = 7;          // 7-12 (owner's default: SF7, DECISIONS #77)
  uint16_t bwKhz = 125;    // 125, 250 or 500
  uint8_t cr = 0;          // RUI3 numbering: 0=4/5, 1=4/6, 2=4/7, 3=4/8
  uint16_t preamble = 12;  // a little longer than the default 8 so CAD catches it
  uint8_t txPowerDbm = 22; // 5-22
  // Private sync word: not 0x1424 (RAK/Semtech private default), 0x3444
  // (LoRaWAN public) or 0x24B4 (Meshtastic), so other LoRa gear is ignored.
  uint16_t syncWord = 0x54C4;
  bool cad = true;         // AT+CAD=1: listen before talk
};

enum class Preset : uint8_t { Standard = 0, Fast = 1, LongRange = 2 };

// Standard = SF7/125 (default), Fast = SF7/250, LongRange = SF9/125.
// Everything else stays as in RadioConfig{}.
RadioConfig presetConfig(Preset p);
const char* presetName(Preset p);
// The preset whose SF/BW match, or false.
bool presetOf(const RadioConfig& c, Preset& out);

// Why the config can't be used, or nullptr if it's fine. The whole channel
// (centre +/- half the bandwidth) must sit inside 902-928 MHz.
const char* validate(const RadioConfig& c);

// "AT+P2P=921500000:7:0:0:12:22" (bwAsKhz: "...:7:125:0:...").
size_t formatP2pSet(const RadioConfig& c, bool bwAsKhz, char* out, size_t cap);

// Parses an AT+P2P=? answer: "921500000:7:0:0:12:22", optionally with an
// "AT+P2P=" prefix. Fills the six P2P fields of `out` (others untouched).
bool parseP2p(const char* text, RadioConfig& out);

// Parses "54C4", "0x54C4" or "AT+SYNCWORD=54C4".
bool parseSyncWord(const char* text, uint16_t& out);

// "0"/"1", optionally with a "AT+CAD=" prefix.
bool parseFlag(const char* text, bool& out);

// The six AT+P2P fields are equal.
bool sameP2p(const RadioConfig& a, const RadioConfig& b);

// For mesh_core's airtime and relay timing.
mesh::LoraParams loraParams(const RadioConfig& c);

}  // namespace rak
