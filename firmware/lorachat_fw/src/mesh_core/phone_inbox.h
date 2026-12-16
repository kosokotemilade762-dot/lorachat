// Board inbox (fix 3, PROTOCOL.md §4.2 "Board inbox", DECISIONS #77): frames the
// phone would have got as RECV while no phone was connected, kept for the next
// connection and handed over oldest first as STORED. Pure C++, no Arduino.
#pragma once
#include <cstddef>
#include <cstdint>

#include "ble_msg.h"
#include "frame.h"

namespace mesh {

class PhoneInbox {
 public:
  static constexpr size_t kCap = 32;
  static constexpr uint32_t kMaxAgeMs = 60UL * 60UL * 1000UL;  // 1 hour

  // Frame types worth keeping: not ANNOUNCE (the peer cache has those),
  // ROOM_ACK (only a "heard by" count) or PING (the board answers itself).
  static bool keeps(uint8_t type);

  // Keeps one frame heard at nowMs (n <= kMaxFrame). When full, the oldest
  // broadcast frame is dropped, or the oldest frame if all are addressed.
  // Returns false (and keeps nothing) for an invalid size or a type not kept.
  bool push(const uint8_t* frame, size_t n, uint8_t type, bool broadcast, int8_t rssi,
            uint32_t nowMs);

  // The oldest frame as a STORED message (age at nowMs); false when empty.
  // Expired frames are dropped on the way.
  bool pop(BleMsg& out, uint32_t nowMs);

  size_t size() const { return len_; }
  void clear() { head_ = len_ = 0; }
  uint32_t dropped() const { return dropped_; }  // overflow
  uint32_t expired() const { return expired_; }

 private:
  struct Entry {
    uint32_t heardMs = 0;
    int8_t rssi = 0;
    bool broadcast = false;
    uint8_t n = 0;
    uint8_t bytes[kMaxFrame] = {};
  };
  Entry& at(size_t logical) { return slots_[(head_ + logical) % kCap]; }
  void removeAt(size_t logical);

  Entry slots_[kCap];
  size_t head_ = 0;
  size_t len_ = 0;
  uint32_t dropped_ = 0;
  uint32_t expired_ = 0;
};

}  // namespace mesh
