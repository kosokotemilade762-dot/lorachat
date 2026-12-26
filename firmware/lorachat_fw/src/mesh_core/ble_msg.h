// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// BLE message codec (phone <-> node). Spec: protocol/PROTOCOL.md §4.
#pragma once
#include <cstddef>
#include <cstdint>

#include "frame.h"

namespace mesh {

constexpr size_t kMaxBleMsg = 244;  // MTU 247 - 3
constexpr size_t kMaxFwVersion = 16;
constexpr size_t kMaxBoardName = 20;  // bytes of UTF-8

enum class BleKind : uint8_t {
  // phone -> node
  Send = 0x01,
  GetInfo = 0x02,
  GetPeers = 0x03,
  SetTtl = 0x04,
  SetRadio = 0x05,   // air rate code (PROTOCOL.md §6.1)
  GetStatus = 0x06,
  SetPower = 0x07,   // TX power in dBm (fix 8)
  SetName = 0x08,    // board name (DECISIONS #115)
  // node -> phone
  Recv = 0x81,
  TxDone = 0x82,
  NodeInfo = 0x83,
  Peer = 0x84,
  Status = 0x85,     // queue + radio state, for backpressure and airtime estimates
  Stored = 0x86,     // a frame from the board inbox, heard ageS seconds ago (fix 3)
  NodeName = 0x87,
};

// SET_POWER range (dBm), PROTOCOL.md §4.1.
constexpr int8_t kMinTxPowerDbm = 5;
constexpr int8_t kMaxTxPowerDbm = 22;

// SET_RADIO / STATUS air rate codes (PROTOCOL.md §6.1).
constexpr uint8_t kMaxAirRateCode = 3;  // 0 = 2.4, 1 = 4.8, 2 = 9.6, 3 = 19.2 kbps

enum class TxStatus : uint8_t {
  Sent = 0,
  QueueFull = 1,
  Invalid = 2,
  RadioError = 3,
  RateLimited = 4,  // image budget for this source used up (PROTOCOL.md §6.2)
};

enum class BleError : uint8_t { Ok = 0, Empty, UnknownKind, BadLength, BadField };

const char* bleErrorName(BleError e);  // "EMPTY", ... as in vectors.json

// Flat struct: only the fields for `kind` are meaningful.
struct BleMsg {
  BleKind kind = BleKind::GetInfo;
  uint8_t type = 0;          // Send
  uint16_t dst = 0;          // Send
  uint8_t ttl = 0;           // Send, SetTtl
  uint32_t msgId = 0;        // Send, TxDone
  uint8_t status = 0;        // TxDone (see TxStatus; other values reserved)
  int8_t rssi = 0;           // Recv, Peer
  uint16_t ageS = 0;         // Peer, Stored
  uint16_t nodeId = 0;       // NodeInfo
  uint8_t protoVer = 0;      // NodeInfo
  uint8_t defaultTtl = 0;    // NodeInfo
  uint8_t queueDepth = 0;    // NodeInfo, Status
  uint8_t imgQueued = 0;     // Status: IMG_* frames in the queue
  uint8_t radio = 0;         // Status: 1 = E220, 2 = RAK3172
  uint8_t airRate = 0;       // SetRadio, Status (code, see kMaxAirRateCode)
  uint8_t maxFrame = 0;      // Status
  uint16_t airtimeMs = 0;    // Status: airtime of one maxFrame frame
  // Status, firmware 0.6+ (16-byte body; hasTxStats false = 7-byte body).
  bool hasTxStats = false;
  int8_t txPower = 0;        // SetPower, Status: dBm
  uint32_t txCount = 0;      // Status: frames transmitted since power-on
  uint32_t airS = 0;         // Status: seconds on air since power-on
  uint16_t batteryMv = 0;    // NodeInfo (0 = unknown)
  char fwVersion[kMaxFwVersion + 1] = {};  // NodeInfo, NUL-terminated
  char name[kMaxBoardName + 1] = {};       // SetName, NodeName, NUL-terminated
  // Send: payload (0-187). Recv/Peer: whole frame bytes (13-200).
  uint8_t data[kMaxFrame] = {};
  uint8_t dataLen = 0;
};

// A board name: at most kMaxBoardName bytes, no control characters.
bool boardNameOk(const char* name, size_t n);

BleError decodeBle(const uint8_t* buf, size_t n, BleMsg& out);

// Returns bytes written, or 0 if fields are out of range or `cap` is too small.
size_t encodeBle(const BleMsg& m, uint8_t* out, size_t cap);

}  // namespace mesh
