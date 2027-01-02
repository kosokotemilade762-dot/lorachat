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
#include "phone_inbox.h"
#include "relay_cache.h"
#include "radio.h"

namespace mesh {

// Frame type 15: plaintext debug text from the serial console (DECISIONS #51).
// Apps ignore it; nodes relay it like any broadcast.
constexpr uint8_t kTypeDebug = 15;

// The BLE link to the phone (Phase 4). One notify = one BLE message.
class PhoneLink {
 public:
  virtual ~PhoneLink() = default;
  virtual bool connected() const = 0;
  virtual void notify(const uint8_t* data, size_t n) = 0;
  // Room for more right now (subscribed, outgoing buffer not filling up)?
  // The board inbox is handed over only then, a few messages at a time.
  virtual bool canTakeMore() const { return connected(); }
  // Everything notified so far has left the board.
  virtual bool drained() const { return true; }
  // Changes with every new connection, so a quick reconnect is noticed.
  virtual uint32_t session() const { return 0; }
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
  // The board got another name ("" = none): save and advertise it.
  virtual void onNameChanged(const char* /*name*/) {}
};

struct MeshConfig {
  uint16_t nodeId = 0;
  uint8_t defaultTtl = 3;          // PLAN §5; SET_TTL changes it (1..kTtlCap)
  uint32_t relayDelayMinMs = 200;  // random rebroadcast delay (relaySlots = 0)
  uint32_t relayDelayMaxMs = 1500;
  // Slotted relays (DECISIONS #52): wait relayDelayMinMs plus a whole number of
  // slots, each one packet's airtime + UART hand-off + guard, so a neighbour's
  // relay is fully heard before ours starts. Weaker-signal (farther) nodes pick
  // earlier slots; nearer nodes then hear them and cancel. 0 = continuous delay.
  uint8_t relaySlots = 8;
  uint32_t slotGuardMs = 40;
  // Airtime estimates come from the radio's RadioProfile (radio.h).
  uint8_t suppressAfter = 2;       // cancel our relay after hearing this many copies
  uint32_t quietMs = 50;           // nothing received for this long before we talk
  uint32_t backoffMaxMs = 300;     // then a random 0..backoffMax wait
  uint32_t originIntervalMs = 2000;  // airtime guard: 1 originated packet per 2 s ...
  uint8_t originBurst = 3;           // ... with a burst of up to 3
  bool answerPings = true;           // PROTOCOL §3.5
  // Crowd safety (PROTOCOL.md §6.4, DECISIONS #72).
  uint32_t dedupeExpiryMs = 600000;   // a (src, msg_id) is remembered for 10 min
  uint8_t relayBurst = 8;             // relays per source node: burst of 8 ...
  uint32_t relayIntervalMs = 5000;    // ... then 1 per 5 s (12/min)
  // The source id in a frame can be made up (DECISIONS #109). So sources we
  // don't know yet share one budget, and all relays together have another.
  uint8_t newSourceBurst = 16;
  uint32_t newSourceIntervalMs = 4000;
  uint8_t relayTotalBurst = 30;
  uint32_t relayTotalIntervalMs = 1000;
  // A DM_ACK for a DM we heard skips these limits, this often per DM copy.
  uint8_t acksPerDm = 4;
  // Relay only when we've heard some node other than the frame's source within
  // this time: with two boards alone a relay can't help anyone (0 = always relay).
  uint32_t othersWindowMs = 1800000;
  // Crowd mode: with this many peers announced in the last othersWindowMs, a
  // text relay is cancelled after crowdSuppressAfter copies instead of
  // suppressAfter (simulator, DECISIONS #72). 0 = never.
  uint8_t crowdPeers = 24;
  uint8_t crowdSuppressAfter = 1;
  // Images (PROTOCOL.md §6.2). Image frames skip the origin guard above and
  // use these limits instead, so a thumbnail never eats the tokens text needs.
  uint8_t imageQueueCap = 4;              // IMG_* frames in the 16-frame queue
  uint8_t imageBudgetFrames = 12;         // per source node ...
  uint32_t imageBudgetWindowMs = 120000;  // ... per 2 minutes (IMG_REQ costs 1/4)
  uint32_t statusMinIntervalMs = 250;     // STATUS pushes to the phone, at most
  // Channel-busy gate: while the channel this node hears was busy more than
  // this share of the last ~20 s (per mille), it neither relays nor accepts
  // IMG_* frames: images only use spare airtime (0 = gate off).
  uint16_t imageBusyPermille = 300;
  // Relays of IMG_* frames are cancelled after hearing this many copies
  // (text uses suppressAfter).
  uint8_t imageSuppressAfter = 1;
  // Relay cache (PROTOCOL.md §6.5): DMs kept for boards that are away. At most
  // one goes out per interval, and none while the channel is busier than this.
  bool relayCache = true;
  uint32_t cacheIntervalMs = 5000;
  uint16_t cacheBusyPermille = 300;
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
  uint32_t imageBudgetDrops = 0;  // IMG_* frames over their source's budget
  uint32_t imageQueueDrops = 0;   // IMG_* frames refused or evicted: queue limits
  uint32_t imageBusyDrops = 0;    // IMG_* frames refused: channel too busy
  uint32_t relayRateDrops = 0;    // relays refused: their source is over its rate
  uint32_t relayAlone = 0;        // relays skipped: no other node around
  uint32_t evicted = 0;           // queued frames pushed out by more important ones
  uint32_t inboxKept = 0;         // frames kept for the phone while it was away (fix 3)
  uint32_t inboxHanded = 0;       // ... and handed over as STORED
  uint32_t txCount = 0;           // frames transmitted (all kinds, fix 8)
  uint64_t txAirMs = 0;           // ... and their total time on air
};

// Hard cap on hops, whatever the frame or the phone asks for (crowd safety;
// the header field itself can hold up to kMaxTtl = 7).
constexpr uint8_t kTtlCap = 4;

// Send order when several frames are due (PROTOCOL.md §6.2): higher first.
enum class TxPriority : uint8_t { Image = 0, Other = 1, Room = 2, Dm = 3, Ack = 4 };
TxPriority priorityOf(uint8_t frameType);

class MeshNode {
 public:
  static constexpr size_t kQueueCap = 16;   // PLAN §5
  static constexpr size_t kDedupeCap = 256; // DECISIONS #72 (PLAN §5 said 128)
  static constexpr size_t kRelaySourceCap = 32;
  static constexpr size_t kRecentCap = 16;
  static constexpr size_t kPeerCap = 32;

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
  // Sends STATUS (queue depth, radio, air rate, airtime) to the phone.
  void sendStatus();

  // Battery voltage for NODE_INFO (0 = unknown). A change of 50 mV or more
  // since the phone was last told is pushed to it at once (fix 8).
  void setBatteryMv(uint16_t mv);

  // Board name (PROTOCOL.md §4.1, DECISIONS #115). loadName: the saved one, at
  // start-up. setName tells the phone and the observer; false = not a valid name.
  void loadName(const char* name);
  bool setName(const char* name);
  const char* name() const { return name_; }
  uint8_t defaultTtl() const { return cfg_.defaultTtl; }
  void setDefaultTtl(uint8_t ttl);
  uint16_t nodeId() const { return cfg_.nodeId; }
  size_t queueDepth() const { return queueLen_; }
  // How many IMG_* frames are waiting (PROTOCOL.md §6.2).
  size_t imageQueued() const;
  // Share of the last ~20 s the channel was busy (heard + sent), per mille.
  uint16_t channelBusyPermille(uint32_t nowMs);
  const MeshStats& stats() const { return stats_; }
  // Frames waiting for the phone (board inbox, PROTOCOL.md §4.2).
  const PhoneInbox& inbox() const { return inbox_; }
  // DMs kept for boards that are away.
  const RelayCache& cache() const { return cache_; }
  uint32_t randomMsgId();
  // Time a frame of n bytes holds the channel (from the radio's profile).
  uint32_t airtimeMs(size_t n) const { return radio_.airtimeMs(n); }

  struct PeerEntry {
    bool used = false;
    uint16_t src = 0;
    int8_t rssi = 0;
    uint32_t heardMs = 0;
    uint8_t n = 0;
    uint8_t bytes[kMaxFrame] = {};
  };
  const PeerEntry* peers() const { return peers_; }
  // Peers whose ANNOUNCE was heard within othersWindowMs (at most kPeerCap).
  size_t recentPeers(uint32_t nowMs) const;
  bool crowdMode(uint32_t nowMs) const {
    return cfg_.crowdPeers > 0 && recentPeers(nowMs) >= cfg_.crowdPeers;
  }

 private:
  struct TxItem {
    uint8_t bytes[kMaxFrame];
    uint8_t n;
    uint8_t type;     // frame type (bytes[0] & 0x0F), for priority and limits
    bool relay;
    bool fromPhone;   // send TX_DONE when transmitted
    uint32_t msgId;
    uint16_t src;
    uint16_t payloadCrc;
    uint32_t notBeforeMs;
    uint8_t heardCopies;  // duplicates heard while waiting (relays only)
    bool cached;          // from the relay cache: one copy from elsewhere is enough
    uint32_t seq;         // insertion order
  };
  struct DedupeKey {
    uint16_t src;
    uint32_t msgId;
    uint16_t payloadCrc;
  };
  struct DedupeEntry {
    DedupeKey key;
    uint32_t atMs;  // last heard
    bool used;
    uint8_t acks;  // DM_ACKs relayed for it without a token
  };
  struct Bucket {  // tokens as milliseconds, like the origin guard
    bool init = false;
    uint32_t budgetMs = 0;
    uint32_t atMs = 0;
    bool take(uint8_t burst, uint32_t intervalMs, uint32_t nowMs);
    void giveBack(uint32_t intervalMs) { budgetMs += intervalMs; }
  };
  struct RelaySource {  // per-source relay token bucket
    bool used = false;
    uint16_t src = 0;
    Bucket bucket;
  };
  struct RecentSource {  // nodes heard lately (for othersWindowMs)
    bool used = false;
    uint16_t src = 0;
    uint32_t atMs = 0;
  };

  struct ImageBudget {
    bool used = false;
    uint16_t src = 0;
    uint32_t budgetMs = 0;  // like the origin guard: one frame costs window/frames
    uint32_t atMs = 0;
  };
  static constexpr size_t kImageBudgetCap = 16;

  static uint16_t payloadCrc(const Frame& f);
  bool takeImageBudget(uint16_t src, uint8_t type, uint32_t nowMs);
  bool imageAllowed(uint16_t src, uint8_t type, uint32_t nowMs);
  void addAirtime(uint32_t nowMs, uint32_t ms);
  void maybeSendStatus(uint32_t nowMs);
  bool seen(const DedupeKey& k, uint32_t nowMs);
  void remember(const DedupeKey& k, uint32_t nowMs);
  bool takeRelayToken(uint16_t src, uint32_t nowMs);
  bool isAckOfHeardDm(const Frame& f, uint32_t nowMs);
  void noteSource(uint16_t src, uint32_t nowMs);
  bool announced(uint16_t src) const;  // in the peer cache
  bool othersAround(uint16_t exceptSrc, uint32_t nowMs) const;
  uint8_t textSuppressAfter(uint32_t nowMs) const;
  bool enqueue(const TxItem& item);
  void sendCached(uint32_t nowMs);
  void dropConfirmed(const Frame& ack);
  void removeAt(size_t i);
  int pickNext(uint32_t nowMs);
  void settleTx();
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
  PhoneInbox inbox_;
  void flushInbox(uint32_t nowMs);
  size_t handing_ = 0;  // oldest inbox frames on their way to the phone
  uint32_t handingSession_ = 0;
  RelayCache cache_;
  bool cacheSent_ = false;  // queued, or tried to
  uint32_t cacheSentMs_ = 0;
  bool cacheTx_ = false;  // on the air
  uint32_t cacheTxMs_ = 0;
  bool txActive_ = false;  // the radio has a frame it may not have sent yet
  bool txFromPhone_ = false;
  uint32_t txMsgId_ = 0;
  MeshObserver* observer_;
  MeshStats stats_;
  uint16_t batteryMv_ = 0;
  char name_[kMaxBoardName + 1] = {};
  void sendNodeName();
  uint16_t batteryToldMv_ = 0;  // last value the phone was sent

  DedupeEntry dedupe_[kDedupeCap] = {};
  RelaySource relaySources_[kRelaySourceCap];
  Bucket newSources_;
  Bucket allRelays_;
  RecentSource recent_[kRecentCap];

  TxItem queue_[kQueueCap];
  size_t queueLen_ = 0;
  uint32_t seq_ = 0;

  PeerEntry peers_[kPeerCap];

  bool heardAnything_ = false;
  uint32_t lastRxMs_ = 0;
  bool accessPending_ = false;  // random backoff running
  uint32_t accessAtMs_ = 0;
  uint32_t accessRxMark_ = 0;   // lastRxMs_ when the backoff started

  ImageBudget imageBudgets_[kImageBudgetCap];
  // Channel-busy estimate: airtime in 4 buckets of 5 s.
  static constexpr size_t kBusyBuckets = 4;
  static constexpr uint32_t kBusyBucketMs = 5000;
  uint32_t busy_[kBusyBuckets] = {};
  uint32_t busyBucketAt_ = 0;
  size_t busyIdx_ = 0;
  bool busyInit_ = false;
  uint32_t imageNotBeforeMs_ = 0;  // pacing: next IMG_* frame not before this
  bool imagePaced_ = false;
  bool statusSent_ = false;
  uint8_t statusDepth_ = 0, statusImages_ = 0;
  uint32_t statusAtMs_ = 0;

  uint32_t budgetMs_ = 0;  // airtime guard (see refillTokens)
  bool tokensInit_ = false;
  uint32_t tokensAtMs_ = 0;
};

}  // namespace mesh
