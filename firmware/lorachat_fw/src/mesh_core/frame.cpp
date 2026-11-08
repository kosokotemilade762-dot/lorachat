#include "frame.h"

#include <cstring>

#include "crc16.h"
#include "version.h"

namespace mesh {

const char* frameErrorName(FrameError e) {
  switch (e) {
    case FrameError::Ok: return "OK";
    case FrameError::TooShort: return "TOO_SHORT";
    case FrameError::TooLong: return "TOO_LONG";
    case FrameError::LengthMismatch: return "LENGTH_MISMATCH";
    case FrameError::BadCrc: return "BAD_CRC";
    case FrameError::BadVersion: return "BAD_VERSION";
    case FrameError::BadTtl: return "BAD_TTL";
  }
  return "?";
}

FrameError decodeFrame(const uint8_t* buf, size_t n, Frame& out) {
  if (n < kFrameOverhead) return FrameError::TooShort;
  if (n > kMaxFrame) return FrameError::TooLong;
  const uint8_t len = buf[10];
  if (kFrameOverhead + len != n) return FrameError::LengthMismatch;
  const uint16_t want = static_cast<uint16_t>((buf[n - 2] << 8) | buf[n - 1]);
  if (crc16(buf, n - 2) != want) return FrameError::BadCrc;
  if ((buf[0] >> 4) != kProtocolVersion) return FrameError::BadVersion;
  if ((buf[1] >> 4) > kMaxTtl) return FrameError::BadTtl;

  out.type = buf[0] & 0x0F;
  out.ttl = buf[1] >> 4;
  out.flags = buf[1] & 0x0F;
  out.src = static_cast<uint16_t>((buf[2] << 8) | buf[3]);
  out.dst = static_cast<uint16_t>((buf[4] << 8) | buf[5]);
  out.msgId = (static_cast<uint32_t>(buf[6]) << 24) | (static_cast<uint32_t>(buf[7]) << 16) |
              (static_cast<uint32_t>(buf[8]) << 8) | buf[9];
  out.len = len;
  std::memcpy(out.payload, buf + 11, len);
  return FrameError::Ok;
}

size_t encodeFrame(const Frame& f, uint8_t* out, size_t cap) {
  if (f.len > kMaxPayload || f.ttl > kMaxTtl || f.type > 0x0F || f.flags > 0x0F) return 0;
  const size_t n = kFrameOverhead + f.len;
  if (cap < n) return 0;
  out[0] = static_cast<uint8_t>((kProtocolVersion << 4) | f.type);
  out[1] = static_cast<uint8_t>((f.ttl << 4) | f.flags);
  out[2] = f.src >> 8;
  out[3] = f.src & 0xFF;
  out[4] = f.dst >> 8;
  out[5] = f.dst & 0xFF;
  out[6] = f.msgId >> 24;
  out[7] = (f.msgId >> 16) & 0xFF;
  out[8] = (f.msgId >> 8) & 0xFF;
  out[9] = f.msgId & 0xFF;
  out[10] = f.len;
  std::memcpy(out + 11, f.payload, f.len);
  const uint16_t crc = crc16(out, n - 2);
  out[n - 2] = crc >> 8;
  out[n - 1] = crc & 0xFF;
  return n;
}

}  // namespace mesh
