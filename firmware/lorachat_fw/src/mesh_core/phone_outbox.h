// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// Messages waiting to be notified to the phone over BLE (PROTOCOL.md §4.0).
// MeshNode produces them in bursts (e.g. 32 PEER messages); the BLE layer
// drains them a few per loop so the stack's buffers never run out.
#pragma once
#include <cstddef>
#include <cstdint>

#include "ble_msg.h"

namespace mesh {

class PhoneOutbox {
 public:
  static constexpr size_t kCap = 32;

  // Queues one encoded BLE message (n <= kMaxBleMsg). When full, the oldest
  // RECV/PEER is dropped to make room; if there is none, the oldest message.
  // Returns false if the message itself was invalid (empty or too long).
  bool push(const uint8_t* data, size_t n);

  // Oldest message, or nullptr when empty. Valid until the next pop()/push().
  const uint8_t* front(size_t& n) const;
  void pop();

  size_t size() const { return len_; }
  void clear() { head_ = len_ = 0; }
  uint32_t dropped() const { return dropped_; }

 private:
  struct Slot {
    uint8_t n = 0;
    uint8_t bytes[kMaxBleMsg] = {};
  };
  static bool droppable(const Slot& s);
  void removeAt(size_t logical);

  Slot slots_[kCap];
  size_t head_ = 0;
  size_t len_ = 0;
  uint32_t dropped_ = 0;
};

}  // namespace mesh
