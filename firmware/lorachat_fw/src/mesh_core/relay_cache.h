// Relay cache (PROTOCOL.md §6.5, DECISIONS #124): sealed DMs that came by for
// another board and that nobody confirmed, kept for when that board is heard
// again. Pure C++, no Arduino. In RAM: gone when the board is switched off.
#pragma once
#include <cstddef>
#include <cstdint>

#include "frame.h"

namespace mesh {

// What a frame starts with, so no relay had it yet.
constexpr uint8_t kSentTtl = 3;

class RelayCache {
 public:
  static constexpr size_t kCap = 20;
  static constexpr size_t kPerSource = 5;
  static constexpr uint32_t kMaxAgeMs = 30UL * 60UL * 1000UL;
  // The sender's own tries are over by then (PROTOCOL.md §5.8).
  static constexpr uint32_t kQuietMs = 2UL * 60UL * 1000UL;
  // A receipt only waits for its frame to have settled.
  static constexpr uint32_t kAckQuietMs = 10UL * 1000UL;
  static constexpr uint8_t kMaxSends = 2;
  static constexpr uint32_t kHoldBackMs = 15UL * 1000UL;
  // Once its board is heard, an entry may go out for this long.
  static constexpr uint32_t kHeardForMs = 2UL * 60UL * 1000UL;

  // A frame that isn't a copy. Keeps a DM for another board than `self`, lets go
  // of one whose DM_ACK this is, and notes f.src if we hear it `direct`ly.
  void onFrame(const Frame& f, const uint8_t* data, size_t n, uint16_t self, bool direct,
               uint32_t nowMs);
  // A copy of a frame heard before. A late one is another board sending what it
  // kept: then we needn't.
  void onCopy(const Frame& f, uint32_t nowMs);

  // The next frame to send, or nullptr. Counts as sent, unless you only `look`.
  const uint8_t* next(uint32_t nowMs, uint8_t& n, bool look = false);

  // `src` may not have more relayed now: its entries wait, others can go.
  void holdBack(uint16_t src, uint32_t nowMs);

  size_t size() const { return len_; }
  uint32_t kept() const { return kept_; }
  uint32_t sent() const { return sent_; }
  uint32_t confirmed() const { return confirmed_; }

 private:
  struct Entry {
    uint16_t src = 0;
    uint16_t dst = 0;
    uint32_t msgId = 0;
    uint32_t firstMs = 0;  // first heard: decides when it goes
    uint32_t quietMs = 0;  // not to be sent before
    uint32_t heardMs = 0;  // its board was heard then
    bool heard = false;
    bool ack = false;
    uint8_t sends = 0;
    uint8_t n = 0;
    uint8_t bytes[kMaxFrame] = {};
  };
  void keepDm(const Frame& f, const uint8_t* data, size_t n, uint32_t nowMs);
  void onAck(const Frame& f, const uint8_t* data, size_t n, uint32_t nowMs);
  void expire(uint32_t nowMs);
  void removeAt(size_t i);
  static bool samePayload(const Entry& e, const Frame& f);

  Entry slots_[kCap];  // oldest first
  size_t len_ = 0;
  uint32_t kept_ = 0;
  uint32_t sent_ = 0;
  uint32_t confirmed_ = 0;
};

}  // namespace mesh
