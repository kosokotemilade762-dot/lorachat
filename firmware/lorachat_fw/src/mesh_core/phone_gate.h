// Which phone may use this board (PROTOCOL.md §4.0, DECISIONS #107).
//
// The first phone to pair becomes an owner. After that only paired phones get
// in; another one can pair for two minutes after the BOOT button was held.
// Pure logic: the Bluetooth stack reports what happened and does what this
// says, so it's tested on Linux.
#pragma once
#include <cstdint>

namespace mesh {

class PhoneGate {
 public:
  static constexpr uint32_t kPairWindowMs = 120000;
  // A phone that may still pair gets time for the "Pair?" question; any other
  // has to show its saved key soon, so strangers can't hold the only link.
  static constexpr uint32_t kPairTimeoutMs = 60000;
  static constexpr uint32_t kKnownTimeoutMs = 8000;

  // hasOwner: some phone has paired with this board already.
  void begin(bool locked, bool hasOwner) {
    locked_ = locked;
    hasOwner_ = hasOwner;
  }
  void setHasOwner(bool v) { hasOwner_ = v; }
  bool locked() const { return locked_; }
  void setLocked(bool v) { locked_ = v; }

  void openWindow(uint32_t nowMs) {
    window_ = true;
    windowAtMs_ = nowMs;
  }
  bool windowOpen(uint32_t nowMs) const {
    return window_ && nowMs - windowAtMs_ < kPairWindowMs;
  }
  bool mayPair(uint32_t nowMs) const { return !hasOwner_ || windowOpen(nowMs); }

  void onConnect(uint32_t nowMs) {
    connectedAtMs_ = nowMs;
    // Decided once: opening the window later doesn't let in who is waiting.
    timeoutMs_ = mayPair(nowMs) ? kPairTimeoutMs : kKnownTimeoutMs;
    allowed_ = !locked_;
  }

  // The link's encryption changed. known: it used a key saved by an earlier
  // pairing; false: the phone has just paired. Returns whether it may stay.
  bool onEncrypted(bool encrypted, bool known, uint32_t nowMs) {
    if (!locked_) return true;
    if (!encrypted || (!known && !mayPair(nowMs))) {
      allowed_ = false;
      return false;
    }
    if (!known) {
      hasOwner_ = true;
      window_ = false;  // one phone per button press
    }
    allowed_ = true;
    return true;
  }
  void onDisconnect() { allowed_ = false; }

  // The connected phone's messages count, and it gets ours.
  bool allowed() const { return allowed_; }
  // It has had its time and never got in: drop it.
  bool expired(uint32_t nowMs) const {
    return !allowed_ && nowMs - connectedAtMs_ >= timeoutMs_;
  }

 private:
  bool locked_ = true;
  bool hasOwner_ = false;
  bool window_ = false;
  bool allowed_ = false;
  uint32_t windowAtMs_ = 0;
  uint32_t connectedAtMs_ = 0;
  uint32_t timeoutMs_ = 0;
};

}  // namespace mesh
