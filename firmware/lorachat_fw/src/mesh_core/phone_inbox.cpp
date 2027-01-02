#include "phone_inbox.h"

#include <cstring>

namespace mesh {

bool PhoneInbox::keeps(uint8_t type) {
  return type != static_cast<uint8_t>(FrameType::Announce) &&
         type != static_cast<uint8_t>(FrameType::RoomAck) &&
         type != static_cast<uint8_t>(FrameType::Ping) &&
         type != static_cast<uint8_t>(FrameType::ImgChunk) &&
         type != static_cast<uint8_t>(FrameType::ImgReq);
}

void PhoneInbox::removeAt(size_t logical) {
  for (size_t i = logical; i + 1 < len_; i++) at(i) = at(i + 1);  // keeps order
  len_--;
}

bool PhoneInbox::push(const uint8_t* frame, size_t n, uint8_t type, bool broadcast, int8_t rssi,
                      uint32_t nowMs, bool known) {
  const uint8_t rank = broadcast ? 0 : (known ? 2 : 1);
  if (n < kFrameOverhead || n > kMaxFrame || !keeps(type)) return false;
  if (len_ == kCap) {
    size_t victim = 0;
    for (size_t i = 1; i < len_; i++) {
      if (at(i).rank < at(victim).rank) victim = i;
    }
    dropped_++;
    if (rank < at(victim).rank) return false;
    removeAt(victim);
  }
  Entry& e = at(len_);
  e.heardMs = nowMs;
  e.rssi = rssi;
  e.rank = rank;
  e.n = static_cast<uint8_t>(n);
  std::memcpy(e.bytes, frame, n);
  len_++;
  return true;
}

void PhoneInbox::expire(uint32_t nowMs) {
  while (len_ > 0 && nowMs - at(0).heardMs > kMaxAgeMs) {
    drop(1);
    expired_++;
  }
}

void PhoneInbox::drop(size_t n) {
  if (n > len_) n = len_;
  head_ = (head_ + n) % kCap;
  len_ -= n;
}

bool PhoneInbox::peek(size_t i, BleMsg& out, uint32_t nowMs) const {
  if (i >= len_) return false;
  const Entry& e = at(i);
  out = BleMsg{};
  out.kind = BleKind::Stored;
  out.rssi = e.rssi;
  const uint32_t age = (nowMs - e.heardMs) / 1000;
  out.ageS = age > 0xFFFF ? 0xFFFF : static_cast<uint16_t>(age);
  out.dataLen = e.n;
  std::memcpy(out.data, e.bytes, e.n);
  return true;
}

bool PhoneInbox::pop(BleMsg& out, uint32_t nowMs) {
  expire(nowMs);
  if (!peek(0, out, nowMs)) return false;
  drop(1);
  return true;
}

}  // namespace mesh
