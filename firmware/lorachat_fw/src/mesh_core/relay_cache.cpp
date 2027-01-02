#include "relay_cache.h"

#include <cstring>

namespace mesh {

namespace {
bool atOrAfter(uint32_t a, uint32_t b) { return static_cast<int32_t>(a - b) >= 0; }
constexpr size_t kAckLen = 16;  // PROTOCOL.md §3.4
}  // namespace

void RelayCache::removeAt(size_t i) {
  for (size_t j = i + 1; j < len_; j++) slots_[j - 1] = slots_[j];
  len_--;
}

void RelayCache::expire(uint32_t nowMs) {
  for (size_t i = 0; i < len_;) {
    if (nowMs - slots_[i].firstMs >= kMaxAgeMs) {
      removeAt(i);
    } else {
      i++;
    }
  }
}

// Relays only change byte 1 (ttl) and the CRC.
bool RelayCache::samePayload(const Entry& e, const Frame& f) {
  return e.n == f.len + kFrameOverhead && std::memcmp(e.bytes + 11, f.payload, f.len) == 0;
}

void RelayCache::onCopy(const Frame& f, uint32_t nowMs) {
  for (size_t i = 0; i < len_; i++) {
    Entry& e = slots_[i];
    if (e.src != f.src || e.msgId != f.msgId || !samePayload(e, f)) continue;
    if (!atOrAfter(nowMs, e.quietMs)) return;  // an ordinary relay
    e.sends++;
    e.heard = false;
    e.quietMs = nowMs + kQuietMs;
    return;
  }
}

void RelayCache::onFrame(const Frame& f, const uint8_t* data, size_t n, uint16_t self,
                         bool direct, uint32_t nowMs) {
  if (n > kMaxFrame || f.src == self) return;
  expire(nowMs);
  if (f.type == static_cast<uint8_t>(FrameType::DmAck)) onAck(f, data, n, nowMs);
  for (size_t i = 0; direct && i < len_; i++) {
    Entry& e = slots_[i];
    if (e.dst != f.src || !atOrAfter(nowMs, e.quietMs)) continue;
    e.heard = true;
    e.heardMs = nowMs;
  }
  // One that may not go any further is another board's from its cache, or at the
  // end of its way: keeping it too would hand DMs on from board to board.
  if (f.type == static_cast<uint8_t>(FrameType::Dm) && f.dst != self && f.dst != 0xFFFF &&
      f.ttl > 0) {
    keepDm(f, data, n, nowMs);
  }
}

void RelayCache::keepDm(const Frame& f, const uint8_t* data, size_t n, uint32_t nowMs) {
  Entry* e = nullptr;
  size_t same = 0;
  size_t oldest = kCap;
  for (size_t i = 0; i < len_; i++) {
    if (slots_[i].src != f.src || slots_[i].ack) continue;
    if (slots_[i].msgId == f.msgId && slots_[i].dst == f.dst) e = &slots_[i];
    if (oldest == kCap) oldest = i;
    same++;
  }
  if (e == nullptr) {
    // One board can't push out what others sent.
    if (same >= kPerSource) {
      removeAt(oldest);
    } else if (len_ == kCap) {
      removeAt(0);
    }
    e = &slots_[len_++];
    *e = Entry{};
    e->src = f.src;
    e->dst = f.dst;
    e->msgId = f.msgId;
    e->firstMs = nowMs;
    kept_++;
  }
  if (e->n != 0 && samePayload(*e, f)) return onCopy(f, nowMs);
  // A retry replaces the copy before it, but doesn't make it stay longer.
  e->quietMs = nowMs + kQuietMs;
  e->heard = false;
  e->n = static_cast<uint8_t>(n);
  std::memcpy(e->bytes, data, n);
}

void RelayCache::onAck(const Frame& f, const uint8_t* data, size_t n, uint32_t nowMs) {
  if (f.len != kAckLen) return;
  const uint32_t acked = (static_cast<uint32_t>(f.payload[4]) << 24) |
                         (static_cast<uint32_t>(f.payload[5]) << 16) |
                         (static_cast<uint32_t>(f.payload[6]) << 8) | f.payload[7];
  for (size_t i = 0; i < len_; i++) {
    Entry& e = slots_[i];
    if (e.ack || e.msgId != acked || e.src != f.dst || e.dst != f.src) continue;
    confirmed_++;
    if (e.sends == 0) {
      removeAt(i);
      return;
    }
    // We delivered it, so its sender has given up and may be away: the receipt
    // takes the DM's place.
    e.ack = true;
    e.src = f.src;
    e.dst = f.dst;
    e.msgId = f.msgId;
    e.quietMs = nowMs + kAckQuietMs;
    e.heard = false;
    e.sends = 0;
    e.n = static_cast<uint8_t>(n);
    std::memcpy(e.bytes, data, n);
    return;
  }
}

const uint8_t* RelayCache::next(uint32_t nowMs, uint8_t& n, bool look) {
  expire(nowMs);
  for (size_t i = 0; i < len_; i++) {
    Entry& e = slots_[i];
    if (!e.heard || !atOrAfter(nowMs, e.quietMs)) continue;
    if (nowMs - e.heardMs >= kHeardForMs) {
      e.heard = false;
      continue;
    }
    const uint8_t most = e.ack ? 1 : kMaxSends;
    if (e.sends >= most) continue;
    n = e.n;
    if (look) return e.bytes;
    e.sends++;
    e.heard = false;
    e.quietMs = nowMs + kQuietMs;  // the second try, if it is heard again
    sent_++;
    return e.bytes;
  }
  return nullptr;
}

void RelayCache::holdBack(uint16_t src, uint32_t nowMs) {
  for (size_t i = 0; i < len_; i++) {
    if (slots_[i].src == src && slots_[i].heard) slots_[i].quietMs = nowMs + kHoldBackMs;
  }
}

}  // namespace mesh
