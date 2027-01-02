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
  // ROOM_ACK (only a "heard by" count), PING (the board answers itself) or
  // IMG_CHUNK / IMG_REQ (the transfer has long given up; they'd push out DMs).
  static bool keeps(uint8_t type);

  // Keeps one frame heard at nowMs (n <= kMaxFrame). known: its source has
  // announced itself. When full, the oldest frame of the least important kind
  // goes: broadcast, then addressed from an unknown source, then the rest. If
  // the new one is less important than all of those, it isn't kept.
  // Returns false (and keeps nothing) then, and for an invalid size or type.
  bool push(const uint8_t* frame, size_t n, uint8_t type, bool broadcast, int8_t rssi,
            uint32_t nowMs, bool known = true);

  // Drops frames older than an hour.
  void expire(uint32_t nowMs);
  // Frame i (0 = oldest) as a STORED message (age at nowMs); false if there is
  // none. It stays here until drop(): the phone may leave before it has it.
  bool peek(size_t i, BleMsg& out, uint32_t nowMs) const;
  // Forgets the n oldest frames.
  void drop(size_t n);
  // expire + peek + drop of the oldest one.
  bool pop(BleMsg& out, uint32_t nowMs);

  size_t size() const { return len_; }
  void clear() { head_ = len_ = 0; }
  uint32_t dropped() const { return dropped_; }  // overflow
  uint32_t expired() const { return expired_; }

 private:
  struct Entry {
    uint32_t heardMs = 0;
    int8_t rssi = 0;
    uint8_t rank = 0;  // higher = more important (see push)
    uint8_t n = 0;
    uint8_t bytes[kMaxFrame] = {};
  };
  Entry& at(size_t logical) { return slots_[(head_ + logical) % kCap]; }
  const Entry& at(size_t logical) const { return slots_[(head_ + logical) % kCap]; }
  void removeAt(size_t logical);

  Entry slots_[kCap];
  size_t head_ = 0;
  size_t len_ = 0;
  uint32_t dropped_ = 0;
  uint32_t expired_ = 0;
};

}  // namespace mesh
