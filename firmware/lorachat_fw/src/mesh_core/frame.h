// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// LoRa frame codec. Spec: protocol/PROTOCOL.md §2.
#pragma once
#include <cstddef>
#include <cstdint>

namespace mesh {

constexpr size_t kFrameOverhead = 13;
constexpr size_t kMaxFrame = 200;
constexpr size_t kMaxPayload = kMaxFrame - kFrameOverhead;  // 187
constexpr uint8_t kMaxTtl = 7;

enum class FrameType : uint8_t {
  Announce = 1,
  RoomMsg = 2,
  Dm = 3,
  DmAck = 4,
  Ping = 5,
  // Images (PROTOCOL.md §3.8). Boards never read these payloads; they only
  // schedule them at the lowest priority (PROTOCOL.md §6.2).
  ImgOffer = 6,
  ImgChunk = 7,
  ImgReq = 8,
  // Room delivery receipt (PROTOCOL.md §3.9): broadcast, scheduled like DM_ACK.
  RoomAck = 9,
};

// True for IMG_OFFER, IMG_CHUNK and IMG_REQ.
inline bool isImageType(uint8_t type) {
  return type >= static_cast<uint8_t>(FrameType::ImgOffer) &&
         type <= static_cast<uint8_t>(FrameType::ImgReq);
}

// Image limits (PROTOCOL.md §3.8.1). The app enforces them; the firmware uses
// them to size budgets.
constexpr size_t kMaxImageBytes = 3072;
constexpr uint8_t kMaxImageChunks = 19;

enum class FrameError : uint8_t {
  Ok = 0,
  TooShort,
  TooLong,
  LengthMismatch,
  BadCrc,
  BadVersion,
  BadTtl,
};

const char* frameErrorName(FrameError e);  // "TOO_SHORT", ... as in vectors.json

struct Frame {
  uint8_t type = 0;   // 0-15; not validated on decode (unknown types are relayed)
  uint8_t ttl = 0;    // 0-7
  uint8_t flags = 0;  // reserved, preserved
  uint16_t src = 0;
  uint16_t dst = 0;
  uint32_t msgId = 0;
  uint8_t len = 0;
  uint8_t payload[kMaxPayload] = {};
};

// Decodes frame bytes (RSSI byte already stripped). On error `out` is unspecified.
FrameError decodeFrame(const uint8_t* buf, size_t n, Frame& out);

// Encodes `f` into `out`. Returns bytes written, or 0 if a field is out of range
// or `cap` is too small.
size_t encodeFrame(const Frame& f, uint8_t* out, size_t cap);

}  // namespace mesh
