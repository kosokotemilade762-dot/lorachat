// mesh_core: pure C++ — no Arduino headers allowed in this folder.
// The node's mesh logic (PLAN.md §5): dedupe, managed flood relay with
// suppression, channel access, airtime guard, announce cache, and the phone side
// of the BLE protocol (PROTOCOL.md §4). Radio, phone link, clock and randomness
// are injected, so the same code runs on the board, in unit tests and in tools/sim.
#pragma once
#include <cstddef>
#include <cstdint>

#include "ble_msg.h"
#include "frame.h"
#include "lora_airtime.h"

namespace mesh {

// Frame type 15: plaintext debug text from the serial console (DECISIONS #51).
// Apps ignore it; nodes relay it like any broadcast.
constexpr uint8_t kTypeDebug = 15;

// The LoRa module (RAK3172 or, on v1 boards, the E220). ready() = idle and may
// transmit. transmit() hands one whole frame to the module and returns false if
// it couldn't.
class Radio {
 public:
  virtual ~Radio() = default;
  virtual bool ready() = 0;
  virtual bool transmit(const uint8_t* data, size_t n) = 0;
};

// The BLE link to the phone (Phase 4). One notify = one BLE message.
class PhoneLink {
 public:
  virtual ~PhoneLink() = default;
  virtual bool connected() const = 0;
  virtual void notify(const uint8_t* data, size_t n) = 0;
  // How many more messages notify() can take without dropping any. Used to
  // hand over stored frames a few at a time (PROTOCOL §4.5).
  virtual size_t room() const { return 32; }
};

class Rng {
 public:
  virtual ~Rng() = default;
  virtual uint32_t next() = 0;
};

// Optional hooks for the serial console and the simulator.
class MeshObserver {
 public:
  virtual ~MeshObserver() = default;
  // A new (not duplicate) valid frame was heard.
  virtual void onHeard(const Frame&, int8_t /*rssi*/, uint32_t /*nowMs*/) {}
  // A frame was handed to the radio. relay = forwarded for someone else.
  virtual void onTransmit(const Frame&, bool /*relay*/, uint32_t /*nowMs*/) {}
  // The board's name or owner changed (PROTOCOL §4.4): save it and advertise it.
  // name is NUL-terminated UTF-8; empty = no name (advertise LoRaChat-XXXX).
  virtual void onBoardNameChanged(uint32_t /*owner*/, const char* /*name*/) {}
  // The owner set (0-999999) or cleared (kPasskeyOff) the passkey (PROTOCOL §4.6).
  // The board saves it and restarts, since BLE security is set up at start-up.
  virtual void onPasskeyChanged(uint32_t /*passkey*/) {}
};

struct MeshConfig {
  uint16_t nodeId = 0;
  uint8_t defaultTtl = 3;          // PLAN §5; SET_TTL changes it (1-7)
  uint32_t relayDelayMinMs = 200;  // random rebroadcast delay (relaySlots = 0)
  uint32_t relayDelayMaxMs = 1500;
  // Slotted relays (DECISIONS #52): wait relayDelayMinMs plus a whole number of
  // slots, each one packet's airtime + UART hand-off + guard, so a neighbour's
  // relay is fully heard before ours starts. Weaker-signal (farther) nodes pick
  // earlier slots; nearer nodes then hear them and cancel. 0 = continuous delay.
  uint8_t relaySlots = 8;
  uint32_t slotGuardMs = 40;
  // How long a frame holds the channel (DECISIONS #77): LoRa time on air from
  // SF/BW/CR/preamble. airRateBps > 0 instead uses the E220 byte-rate estimate
  // (v1 boards built with LORACHAT_RADIO_E220).
  LoraParams lora;
  uint32_t airRateBps = 0;
  // Radio -> MCU hand-off of a received frame: fixed part + per byte.
  // RAK3172: hex at 115200 baud (~0.17 ms/byte) plus the event line overhead.
  // E220: 9600 baud (1.042 ms/byte) plus the driver's 20 ms end-of-packet gap.
  uint32_t rxHandoffMs = 5;
  uint32_t rxHandoffUsPerByte = 174;
  uint8_t suppressAfter = 2;       // cancel our relay after hearing this many copies
  uint32_t quietMs = 50;           // nothing received for this long before we talk
  uint32_t backoffMaxMs = 300;     // then a random 0..backoffMax wait
  uint32_t originIntervalMs = 2000;  // airtime guard: 1 originated packet per 2 s ...
  uint8_t originBurst = 3;           // ... with a burst of up to 3
  bool answerPings = true;           // PROTOCOL §3.5
  const char* fwVersion = "";
};

struct MeshStats {
  uint32_t rxFrames = 0;     // valid frames heard (incl. duplicates)
  uint32_t rxBad = 0;        // failed to decode (CRC, length, version...)
  uint32_t rxDuplicate = 0;  // dropped by dedupe
  uint32_t delivered = 0;    // passed to the phone (or would have been: no phone)
  uint32_t relayQueued = 0;
  uint32_t relayed = 0;
  uint32_t suppressed = 0;   // relays cancelled because neighbours already did it
  uint32_t originated = 0;   // our own frames transmitted (phone, console, pongs)
  uint32_t queueDrops = 0;   // relays dropped because the queue was full
  uint32_t queueFull = 0;    // originated frames rejected: queue full of our own
  uint32_t radioErrors = 0;
};

class MeshNode {
 public:
  static constexpr size_t kQueueCap = 16;   // PLAN §5
  static constexpr size_t kDedupeCap = 128; // PLAN §5
  static constexpr size_t kPeerCap = 32;
  static constexpr size_t kStoreCap = 32;  // PROTOCOL §4.5

  MeshNode(const MeshConfig& cfg, Radio& radio, Rng& rng, PhoneLink* phone = nullptr,
           MeshObserver* observer = nullptr);

  // The radio delivered one packet (RSSI byte already stripped).
  void onRadioPacket(const uint8_t* data, size_t n, int8_t rssi, uint32_t nowMs);

  // The phone wrote one BLE message.
  void onPhoneMessage(const uint8_t* data, size_t n, uint32_t nowMs);

  // Call often (every loop / every simulated ms): sends at most one frame.
  void tick(uint32_t nowMs);

  // Originates a frame from this node (console, tests). ttl 0xFF = default.
  // Returns false if it can't be framed or the queue is full of our own frames.
  bool originate(uint8_t type, uint16_t dst, uint32_t msgId, const uint8_t* payload,
                 uint8_t len, uint32_t nowMs, uint8_t ttl = 0xFF);

  // Sends NODE_INFO / the PEER list to the phone (also used on BLE connect).
  void sendNodeInfo();
  void sendPeers(uint32_t nowMs);

  void setBatteryMv(uint16_t mv) { batteryMv_ = mv; }

  // Board name and owner (PROTOCOL §4.4, DECISIONS #69).
  // loadBoardName: the saved values at boot (no observer call). Bad input is ignored.
  void loadBoardName(uint32_t owner, const char* name);
  // Console `name reset`: clears both and tells the observer.
  void clearBoardName();
  const char* boardName() const { return name_; }
  uint32_t boardOwner() const { return owner_; }
  void sendNodeName(NameStatus status);

  // Passkey lock (PROTOCOL §4.6): only whether it's on; the code lives in NVS.
  void setPasskeyOn(bool on) { passkeyOn_ = on; }
  bool passkeyOn() const { return passkeyOn_; }
  void sendNodeSecurity(NameStatus status);

  // Store-and-forward (PROTOCOL §4.5): frames kept while no phone was connected.
  size_t storedCount() const { return storeLen_; }
  uint8_t defaultTtl() const { return cfg_.defaultTtl; }
  void setDefaultTtl(uint8_t ttl);
  uint16_t nodeId() const { return cfg_.nodeId; }
  size_t queueDepth() const { return queueLen_; }
  const MeshStats& stats() const { return stats_; }
  uint32_t randomMsgId();
  // Time a frame of n bytes holds the channel (LoRa time on air).
  uint32_t airtimeMs(size_t n) const;
  // New radio settings (console / app): relay timing follows them.
  void setLoraParams(const LoraParams& p) { cfg_.lora = p; }
  const LoraParams& loraParams() const { return cfg_.lora; }

  struct PeerEntry {
    bool used = false;
    uint16_t src = 0;
    int8_t rssi = 0;
    uint32_t heardMs = 0;
    uint8_t n = 0;
    uint8_t bytes[kMaxFrame] = {};
  };
  const PeerEntry* peers() const { return peers_; }

 private:
  struct TxItem {
    uint8_t bytes[kMaxFrame];
    uint8_t n;
    bool relay;
    bool fromPhone;   // send TX_DONE when transmitted
    uint32_t msgId;
    uint16_t src;
    uint16_t payloadCrc;
    uint32_t notBeforeMs;
    uint8_t heardCopies;  // duplicates heard while waiting (relays only)
    uint32_t seq;         // insertion order
  };
  struct DedupeKey {
    uint16_t src;
    uint32_t msgId;
    uint16_t payloadCrc;
  };

  static uint16_t payloadCrc(const Frame& f);
  bool seen(const DedupeKey& k) const;
  void remember(const DedupeKey& k);
  bool enqueue(const TxItem& item);
  void removeAt(size_t i);
  int pickNext(uint32_t nowMs) const;
  void refillTokens(uint32_t nowMs);
  void cachePeer(const uint8_t* data, size_t n, uint16_t src, int8_t rssi, uint32_t nowMs);
  void toPhone(const BleMsg& m);
  void txDone(uint32_t msgId, TxStatus status);
  uint32_t randomIn(uint32_t lo, uint32_t hi);
  uint32_t relayDelay(size_t frameLen, int8_t rssi);

  MeshConfig cfg_;
  Radio& radio_;
  Rng& rng_;
  PhoneLink* phone_;
  MeshObserver* observer_;
  MeshStats stats_;
  uint16_t batteryMv_ = 0;
  bool passkeyOn_ = false;
  struct StoredFrame {
    int8_t rssi = 0;
    uint32_t heardMs = 0;
    uint8_t n = 0;
    uint8_t bytes[kMaxFrame] = {};
  };
  StoredFrame store_[kStoreCap];
  size_t storeHead_ = 0, storeLen_ = 0;
  bool sendingStored_ = false;
  void storeFrame(const uint8_t* data, size_t n, int8_t rssi, uint32_t nowMs);
  void sendStored(uint32_t nowMs);
  uint32_t owner_ = 0;                    // 0 = nobody
  char name_[kMaxBoardName + 1] = {};     // "" = no name
  void applyBoardName(uint32_t owner, const char* name, size_t len);

  DedupeKey dedupe_[kDedupeCap] = {};
  size_t dedupeNext_ = 0;
  size_t dedupeCount_ = 0;

  TxItem queue_[kQueueCap];
  size_t queueLen_ = 0;
  uint32_t seq_ = 0;

  PeerEntry peers_[kPeerCap];

  bool heardAnything_ = false;
  uint32_t lastRxMs_ = 0;
  bool accessPending_ = false;  // random backoff running
  uint32_t accessAtMs_ = 0;
  uint32_t accessRxMark_ = 0;   // lastRxMs_ when the backoff started

  uint32_t budgetMs_ = 0;  // airtime guard (see refillTokens)
  bool tokensInit_ = false;
  uint32_t tokensAtMs_ = 0;
};

}  // namespace mesh
