// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// BLE message codec (phone <-> node). Spec: protocol/PROTOCOL.md §4.
#pragma once
#include <cstddef>
#include <cstdint>

#include "frame.h"

namespace mesh {

constexpr size_t kMaxBleMsg = 244;  // MTU 247 - 3
constexpr size_t kMaxFwVersion = 16;
constexpr size_t kMaxBoardName = 20;  // bytes of UTF-8 (PROTOCOL.md §4.4)
constexpr uint32_t kMaxPasskey = 999999;      // 6 digits (PROTOCOL.md §4.6)
constexpr uint32_t kPasskeyOff = 0xFFFFFFFF;  // SET_PASSKEY: turn the lock off

enum class BleKind : uint8_t {
  // phone -> node
  Send = 0x01,
  GetInfo = 0x02,
  GetPeers = 0x03,
  SetTtl = 0x04,
  SetName = 0x05,
  GetStored = 0x06,
  SetPasskey = 0x07,
  // node -> phone
  Recv = 0x81,
  TxDone = 0x82,
  NodeInfo = 0x83,
  Peer = 0x84,
  NodeName = 0x85,
  Stored = 0x86,
  NodeSecurity = 0x87,
};

enum class TxStatus : uint8_t { Sent = 0, QueueFull = 1, Invalid = 2, RadioError = 3 };

enum class NameStatus : uint8_t { Ok = 0, NotOwner = 1 };

enum class BleError : uint8_t { Ok = 0, Empty, UnknownKind, BadLength, BadField };

const char* bleErrorName(BleError e);  // "EMPTY", ... as in vectors.json

// Flat struct: only the fields for `kind` are meaningful.
struct BleMsg {
  BleKind kind = BleKind::GetInfo;
  uint8_t type = 0;          // Send
  uint16_t dst = 0;          // Send
  uint8_t ttl = 0;           // Send, SetTtl
  uint32_t msgId = 0;        // Send, TxDone
  uint8_t status = 0;        // TxDone (TxStatus), NodeName (NameStatus); others reserved
  uint32_t owner = 0;        // SetName (not 0), NodeName (0 = nobody)
  char name[kMaxBoardName + 1] = {};  // SetName, NodeName: UTF-8, NUL-terminated
  uint8_t nameLen = 0;
  uint32_t passkey = 0;      // SetPasskey (0-999999, or kPasskeyOff)
  uint8_t passkeyOn = 0;     // NodeSecurity (0/1)
  uint8_t stored = 0;        // NodeSecurity: frames waiting
  // NodeSecurity uses status (NameStatus values: Ok / NotOwner).
  // Stored uses rssi, ageS, data/dataLen like Peer.
  int8_t rssi = 0;           // Recv, Peer
  uint16_t ageS = 0;         // Peer
  uint16_t nodeId = 0;       // NodeInfo
  uint8_t protoVer = 0;      // NodeInfo
  uint8_t defaultTtl = 0;    // NodeInfo
  uint8_t queueDepth = 0;    // NodeInfo
  uint16_t batteryMv = 0;    // NodeInfo (0 = unknown)
  char fwVersion[kMaxFwVersion + 1] = {};  // NodeInfo, NUL-terminated
  // Send: payload (0-187). Recv/Peer: whole frame bytes (13-200).
  uint8_t data[kMaxFrame] = {};
  uint8_t dataLen = 0;
};

BleError decodeBle(const uint8_t* buf, size_t n, BleMsg& out);

// Returns bytes written, or 0 if fields are out of range or `cap` is too small.
size_t encodeBle(const BleMsg& m, uint8_t* out, size_t cap);

}  // namespace mesh
