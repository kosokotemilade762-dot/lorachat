#include "phone_outbox.h"

#include <cstring>

namespace mesh {

bool PhoneOutbox::droppable(const Slot& s) {
  const uint8_t kind = s.bytes[0];
  return kind == static_cast<uint8_t>(BleKind::Recv) || kind == static_cast<uint8_t>(BleKind::Peer);
}

void PhoneOutbox::removeAt(size_t logical) {
  // Shift the later messages one slot towards the front (keeps order).
  for (size_t i = logical; i + 1 < len_; i++) {
    slots_[(head_ + i) % kCap] = slots_[(head_ + i + 1) % kCap];
  }
  len_--;
}

bool PhoneOutbox::push(const uint8_t* data, size_t n) {
  if (n == 0 || n > kMaxBleMsg) return false;
  if (len_ == kCap) {
    size_t victim = 0;  // oldest message if nothing is droppable
    for (size_t i = 0; i < len_; i++) {
      if (droppable(slots_[(head_ + i) % kCap])) {
        victim = i;
        break;
      }
    }
    removeAt(victim);
    dropped_++;
  }
  Slot& s = slots_[(head_ + len_) % kCap];
  s.n = static_cast<uint8_t>(n);
  std::memcpy(s.bytes, data, n);
  len_++;
  return true;
}

const uint8_t* PhoneOutbox::front(size_t& n) const {
  if (len_ == 0) {
    n = 0;
    return nullptr;
  }
  const Slot& s = slots_[head_];
  n = s.n;
  return s.bytes;
}

void PhoneOutbox::pop() {
  if (len_ == 0) return;
  head_ = (head_ + 1) % kCap;
  len_--;
}

}  // namespace mesh
