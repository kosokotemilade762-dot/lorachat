#include "ble_msg.h"

#include <cstring>

namespace mesh {

namespace {

uint16_t rd16(const uint8_t* p) { return static_cast<uint16_t>((p[0] << 8) | p[1]); }
uint32_t rd32(const uint8_t* p) {
  return (static_cast<uint32_t>(p[0]) << 24) | (static_cast<uint32_t>(p[1]) << 16) |
         (static_cast<uint32_t>(p[2]) << 8) | p[3];
}
void wr16(uint8_t* p, uint16_t v) {
  p[0] = v >> 8;
  p[1] = v & 0xFF;
}
void wr32(uint8_t* p, uint32_t v) {
  p[0] = v >> 24;
  p[1] = (v >> 16) & 0xFF;
  p[2] = (v >> 8) & 0xFF;
  p[3] = v & 0xFF;
}
bool printable(const uint8_t* p, size_t n) {
  for (size_t i = 0; i < n; i++) {
    if (p[i] < 0x20 || p[i] > 0x7E) return false;
  }
  return true;
}

// Board names: any byte except control characters (PROTOCOL.md §4.4).
bool nameBytesOk(const uint8_t* p, size_t n) {
  for (size_t i = 0; i < n; i++) {
    if (p[i] < 0x20 || p[i] == 0x7F) return false;
  }
  return true;
}

}  // namespace

const char* bleErrorName(BleError e) {
  switch (e) {
    case BleError::Ok: return "OK";
    case BleError::Empty: return "EMPTY";
    case BleError::UnknownKind: return "UNKNOWN_KIND";
    case BleError::BadLength: return "BAD_LENGTH";
    case BleError::BadField: return "BAD_FIELD";
  }
  return "?";
}

BleError decodeBle(const uint8_t* buf, size_t n, BleMsg& out) {
  if (n == 0) return BleError::Empty;
  const uint8_t* b = buf + 1;  // body
  const size_t bn = n - 1;
  out = BleMsg{};
  switch (buf[0]) {
    case 0x01:  // SEND
      if (bn < 8 || bn > 8 + kMaxPayload) return BleError::BadLength;
      if (b[0] > 0x0F || b[3] > kMaxTtl) return BleError::BadField;
      out.kind = BleKind::Send;
      out.type = b[0];
      out.dst = rd16(b + 1);
      out.ttl = b[3];
      out.msgId = rd32(b + 4);
      out.dataLen = static_cast<uint8_t>(bn - 8);
      std::memcpy(out.data, b + 8, out.dataLen);
      return BleError::Ok;
    case 0x02:  // GET_INFO
    case 0x03:  // GET_PEERS
    case 0x06:  // GET_STORED
      if (bn != 0) return BleError::BadLength;
      out.kind = static_cast<BleKind>(buf[0]);
      return BleError::Ok;
    case 0x04:  // SET_TTL
      if (bn != 1) return BleError::BadLength;
      if (b[0] < 1 || b[0] > kMaxTtl) return BleError::BadField;
      out.kind = BleKind::SetTtl;
      out.ttl = b[0];
      return BleError::Ok;
    case 0x05: {  // SET_NAME
      if (bn < 4 || bn > 4 + kMaxBoardName) return BleError::BadLength;
      const uint32_t owner = rd32(b);
      if (owner == 0 || !nameBytesOk(b + 4, bn - 4)) return BleError::BadField;
      out.kind = BleKind::SetName;
      out.owner = owner;
      out.nameLen = static_cast<uint8_t>(bn - 4);
      std::memcpy(out.name, b + 4, out.nameLen);
      out.name[out.nameLen] = '\0';
      return BleError::Ok;
    }
    case 0x07: {  // SET_PASSKEY
      if (bn != 8) return BleError::BadLength;
      const uint32_t owner = rd32(b);
      const uint32_t key = rd32(b + 4);
      if (owner == 0 || (key > kMaxPasskey && key != kPasskeyOff)) return BleError::BadField;
      out.kind = BleKind::SetPasskey;
      out.owner = owner;
      out.passkey = key;
      return BleError::Ok;
    }
    case 0x81:  // RECV
      if (bn < 1 + kFrameOverhead || bn > 1 + kMaxFrame) return BleError::BadLength;
      out.kind = BleKind::Recv;
      out.rssi = static_cast<int8_t>(b[0]);
      out.dataLen = static_cast<uint8_t>(bn - 1);
      std::memcpy(out.data, b + 1, out.dataLen);
      return BleError::Ok;
    case 0x82:  // TX_DONE
      if (bn != 5) return BleError::BadLength;
      out.kind = BleKind::TxDone;
      out.msgId = rd32(b);
      out.status = b[4];
      return BleError::Ok;
    case 0x83: {  // NODE_INFO
      if (bn < 7 || bn > 7 + kMaxFwVersion) return BleError::BadLength;
      const size_t vlen = bn - 7;
      if (!printable(b + 7, vlen)) return BleError::BadField;
      out.kind = BleKind::NodeInfo;
      out.nodeId = rd16(b);
      out.protoVer = b[2];
      out.defaultTtl = b[3];
      out.queueDepth = b[4];
      out.batteryMv = rd16(b + 5);
      std::memcpy(out.fwVersion, b + 7, vlen);
      out.fwVersion[vlen] = '\0';
      return BleError::Ok;
    }
    case 0x84:  // PEER
    case 0x86:  // STORED (same layout)
      if (bn < 3 + kFrameOverhead || bn > 3 + kMaxFrame) return BleError::BadLength;
      out.kind = static_cast<BleKind>(buf[0]);
      out.rssi = static_cast<int8_t>(b[0]);
      out.ageS = rd16(b + 1);
      out.dataLen = static_cast<uint8_t>(bn - 3);
      std::memcpy(out.data, b + 3, out.dataLen);
      return BleError::Ok;
    case 0x85: {  // NODE_NAME
      if (bn < 5 || bn > 5 + kMaxBoardName) return BleError::BadLength;
      if (!nameBytesOk(b + 5, bn - 5)) return BleError::BadField;
      out.kind = BleKind::NodeName;
      out.status = b[0];
      out.owner = rd32(b + 1);
      out.nameLen = static_cast<uint8_t>(bn - 5);
      std::memcpy(out.name, b + 5, out.nameLen);
      out.name[out.nameLen] = '\0';
      return BleError::Ok;
    }
    case 0x87:  // NODE_SECURITY
      if (bn != 3) return BleError::BadLength;
      if (b[1] > 1) return BleError::BadField;
      out.kind = BleKind::NodeSecurity;
      out.status = b[0];
      out.passkeyOn = b[1];
      out.stored = b[2];
      return BleError::Ok;
    default:
      return BleError::UnknownKind;
  }
}

size_t encodeBle(const BleMsg& m, uint8_t* out, size_t cap) {
  size_t n = 0;
  uint8_t tmp[kMaxBleMsg];
  tmp[0] = static_cast<uint8_t>(m.kind);
  uint8_t* b = tmp + 1;
  switch (m.kind) {
    case BleKind::Send:
      if (m.type > 0x0F || m.ttl > kMaxTtl || m.dataLen > kMaxPayload) return 0;
      b[0] = m.type;
      wr16(b + 1, m.dst);
      b[3] = m.ttl;
      wr32(b + 4, m.msgId);
      std::memcpy(b + 8, m.data, m.dataLen);
      n = 1 + 8 + m.dataLen;
      break;
    case BleKind::GetInfo:
    case BleKind::GetPeers:
    case BleKind::GetStored:
      n = 1;
      break;
    case BleKind::SetPasskey:
      if (m.owner == 0 || (m.passkey > kMaxPasskey && m.passkey != kPasskeyOff)) return 0;
      wr32(b, m.owner);
      wr32(b + 4, m.passkey);
      n = 9;
      break;
    case BleKind::NodeSecurity:
      if (m.passkeyOn > 1) return 0;
      b[0] = m.status;
      b[1] = m.passkeyOn;
      b[2] = m.stored;
      n = 4;
      break;
    case BleKind::SetTtl:
      if (m.ttl < 1 || m.ttl > kMaxTtl) return 0;
      b[0] = m.ttl;
      n = 2;
      break;
    case BleKind::SetName:
      if (m.owner == 0 || m.nameLen > kMaxBoardName ||
          !nameBytesOk(reinterpret_cast<const uint8_t*>(m.name), m.nameLen))
        return 0;
      wr32(b, m.owner);
      std::memcpy(b + 4, m.name, m.nameLen);
      n = 1 + 4 + m.nameLen;
      break;
    case BleKind::NodeName:
      if (m.nameLen > kMaxBoardName ||
          !nameBytesOk(reinterpret_cast<const uint8_t*>(m.name), m.nameLen))
        return 0;
      b[0] = m.status;
      wr32(b + 1, m.owner);
      std::memcpy(b + 5, m.name, m.nameLen);
      n = 1 + 5 + m.nameLen;
      break;
    case BleKind::Recv:
      if (m.dataLen < kFrameOverhead || m.dataLen > kMaxFrame) return 0;
      b[0] = static_cast<uint8_t>(m.rssi);
      std::memcpy(b + 1, m.data, m.dataLen);
      n = 2 + m.dataLen;
      break;
    case BleKind::TxDone:
      wr32(b, m.msgId);
      b[4] = m.status;
      n = 6;
      break;
    case BleKind::NodeInfo: {
      const size_t vlen = strnlen(m.fwVersion, kMaxFwVersion + 1);
      if (vlen > kMaxFwVersion || !printable(reinterpret_cast<const uint8_t*>(m.fwVersion), vlen))
        return 0;
      wr16(b, m.nodeId);
      b[2] = m.protoVer;
      b[3] = m.defaultTtl;
      b[4] = m.queueDepth;
      wr16(b + 5, m.batteryMv);
      std::memcpy(b + 7, m.fwVersion, vlen);
      n = 1 + 7 + vlen;
      break;
    }
    case BleKind::Peer:
    case BleKind::Stored:
      if (m.dataLen < kFrameOverhead || m.dataLen > kMaxFrame) return 0;
      b[0] = static_cast<uint8_t>(m.rssi);
      wr16(b + 1, m.ageS);
      std::memcpy(b + 3, m.data, m.dataLen);
      n = 4 + m.dataLen;
      break;
    default:
      return 0;
  }
  if (cap < n) return 0;
  std::memcpy(out, tmp, n);
  return n;
}

}  // namespace mesh
