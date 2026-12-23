#include "phone_outbox.h"

#include <cstring>

namespace mesh {

bool PhoneOutbox::droppable(const uint8_t* bytes) {
  const uint8_t kind = bytes[0];
  return kind == static_cast<uint8_t>(BleKind::Recv) || kind == static_cast<uint8_t>(BleKind::Peer);
}

int PhoneOutbox::oldest(bool (*match)(const uint8_t*)) const {
  for (size_t i = 0; i < len_; i++) {
    if (match(slots_[(head_ + i) % kCap].bytes)) return static_cast<int>(i);
  }
  return -1;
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
    int victim = oldest(droppable);
    if (victim < 0) {
      victim = oldest([](const uint8_t* b) {
        return b[0] == static_cast<uint8_t>(BleKind::Status);
      });
    }
    dropped_++;
    if (victim < 0 && droppable(data)) return false;
    removeAt(victim < 0 ? 0 : static_cast<size_t>(victim));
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
