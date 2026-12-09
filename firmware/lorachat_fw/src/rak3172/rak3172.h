// rak3172: pure C++ — no Arduino headers allowed in this folder (it is unit-tested on Linux).
//
// RAK3172 (STM32WLE5 + SX1262, RUI3 AT firmware) as a mesh::Radio, in LoRa P2P
// mode over a 115200 8N1 UART (DECISIONS #77). Never blocks: poll() runs a small
// state machine, so BLE and the mesh keep running while a command is in flight.
//
// AT commands and events used (RAK RUI3 AT Command Manual, "P2P Instructions"):
//   AT                      -> OK
//   AT+VER=?                -> AT+VER=RUI_x.y.z_RAK3172-x, OK
//   AT+NWM=?  / AT+NWM=0    -> 0 = LoRa P2P; setting it reboots the module (banner)
//   AT+PRECV=0              -> RX off (PSEND and most settings are refused in RX)
//   AT+PRECV=65534          -> continuous RX ("not accepted" again until PRECV=0)
//   AT+P2P=? / AT+P2P=f:sf:bw:cr:pre:pwr
//   AT+SYNCWORD=? / =XXXX   (0x0000-0xFFFF)
//   AT+CAD=? / =1           (channel activity detection before every send)
//   AT+PSEND=<hex>          -> OK, then +EVT:TXP2P DONE when sent (1-256 bytes)
//   +EVT:RXP2P:<rssi>:<snr>:<hex>   a received packet
//   Final answers: OK or AT_* error codes (AT_ERROR, AT_PARAM_ERROR, AT_BUSY_ERROR...)
//
// Robustness rules (owner's spec):
// - every command has a timeout and is retried;
// - if the module stops answering: pulse RST, wait for its boot banner, then
//   reapply the whole config;
// - on every (re)start the config is read back (AT+P2P=?, SYNCWORD, CAD) and
//   rewritten only if it doesn't match;
// - continuous RX is re-armed after every packet sent or received;
// - after kMaxRecoveries failed resets in a row the radio is "offline"
//   (ready() = false) and a full reset is tried every kOfflineRetryMs.
#pragma once
#include <cstddef>
#include <cstdint>

#include "../mesh_core/frame.h"
#include "../mesh_core/mesh_node.h"
#include "radio_config.h"

namespace rak {

// The UART and the RST line. On the board: Serial1 + a GPIO (rak3172_port.h).
class Port {
 public:
  virtual ~Port() = default;
  virtual size_t writable() const = 0;                  // bytes write() can take now
  virtual void write(const uint8_t* data, size_t n) = 0;
  virtual int read() = 0;                               // next byte, or -1
  virtual void setReset(bool asserted) = 0;             // true = hold RST low
};

class Log {
 public:
  virtual ~Log() = default;
  virtual void line(const char* text) = 0;
};

enum class Link : uint8_t { Starting, Online, Offline };

struct DriverStats {
  uint32_t resets = 0;           // RST pulses (start-up included)
  uint32_t unexpectedBoots = 0;  // boot banner while running (brown-out, crash)
  uint32_t cmdTimeouts = 0;      // tries that got no final answer in time
  uint32_t cmdErrors = 0;        // AT_* error answers
  uint32_t configWrites = 0;     // rounds of rewriting a config that didn't match
  uint32_t rxPackets = 0;
  uint32_t rxBad = 0;            // malformed +EVT:RXP2P or over-long lines
  uint32_t rxDropped = 0;        // received while the packet queue was full
  uint32_t txDone = 0;
  uint32_t txFailed = 0;
  uint32_t rearms = 0;           // AT+PRECV=65534 sent
};

class Rak3172 : public mesh::Radio {
 public:
  static constexpr uint32_t kCmdTimeoutMs = 1000;
  static constexpr uint8_t kCmdTries = 3;
  static constexpr uint32_t kResetPulseMs = 20;
  static constexpr uint32_t kBootWaitMs = 3000;    // longest wait for the banner
  static constexpr uint32_t kBootSettleMs = 200;   // after the banner
  static constexpr uint8_t kMaxRecoveries = 3;     // resets in a row -> offline
  static constexpr uint32_t kOfflineRetryMs = 30000;
  static constexpr uint32_t kHealthEveryMs = 30000;  // "AT" when nothing heard
  static constexpr uint32_t kTxDoneMarginMs = 3000;  // CAD may hold a send back
  static constexpr uint8_t kMaxWriteRounds = 2;
  static constexpr size_t kRxQueue = 4;
  static constexpr size_t kLineCap = 600;  // "+EVT:RXP2P:-120:-10:" + 2 x 256 hex

  explicit Rak3172(Port& port, Log* log = nullptr);

  // Pulses RST and configures the module from scratch.
  void begin(const RadioConfig& cfg, uint32_t nowMs);
  // New settings (console / app). False if validate() refuses them. Applied
  // (read back, rewritten if needed) as soon as the module is idle.
  bool setConfig(const RadioConfig& cfg);
  const RadioConfig& config() const { return want_; }
  // Console / app "reset radio": RST pulse + full config, offline count cleared.
  void requestReset();

  // Call every loop.
  void poll(uint32_t nowMs);
  // One received packet (oldest first), with its RSSI and SNR (dB).
  bool takePacket(uint8_t* out, size_t& n, int8_t& rssi, int8_t& snr);

  // mesh::Radio
  bool ready() override;
  bool transmit(const uint8_t* data, size_t n) override;

  Link link() const { return link_; }
  bool online() const { return link_ == Link::Online; }
  bool cadSupported() const { return cadSupported_; }
  bool syncWordSupported() const { return syncSupported_; }
  const char* version() const { return version_; }
  const char* stepName() const;
  const DriverStats& stats() const { return stats_; }

 private:
  enum class Step : uint8_t {
    ResetLow, BootWait, Probe, QueryVersion, QueryNwm, SetNwm, RxOffCfg,
    ReadP2p, ReadSync, ReadCad, WriteP2p, WriteSync, WriteCad, ArmRx, Idle,
    TxRxOff, TxSend, TxWaitDone, Health, OfflineWait,
  };
  enum class Reply : uint8_t { Ok, Error, Timeout };

  void go(Step s);
  bool command(const char* text, uint32_t timeoutMs = kCmdTimeoutMs, uint8_t tries = kCmdTries);
  void startCmd(const char* text, uint32_t timeoutMs, uint8_t tries);
  void sendPending();
  void onByte(uint8_t c);
  void onLine(const char* line);
  bool onRxEvent(const char* body);
  void recover(const char* why);
  void goOnline();
  void afterRead();
  void nextWrite();
  void logf(const char* fmt, ...);

  Port& port_;
  Log* log_;
  RadioConfig want_;
  RadioConfig have_;
  uint32_t now_ = 0;

  Step step_ = Step::OfflineWait;
  bool entered_ = false;
  uint32_t stepAt_ = 0;
  Link link_ = Link::Starting;
  uint8_t recoveries_ = 0;
  uint8_t nwmSwitches_ = 0;
  uint8_t writeRounds_ = 0;
  bool bannerSeen_ = false;
  uint32_t bannerAt_ = 0;
  bool p2pOk_ = false, syncOk_ = false, cadOk_ = false;
  bool p2pKhz_ = false;      // module wanted the BW in kHz, not as an index
  bool p2pKhzTried_ = false;
  bool cadSupported_ = true, syncSupported_ = true;
  bool reconfigure_ = false;
  bool rearm_ = false;
  uint32_t lastLineAt_ = 0;
  char version_[40] = {};

  // Command in flight.
  char cmd_[32 + 2 * mesh::kMaxFrame];
  bool waiting_ = false;
  bool unsent_ = false;
  uint8_t triesLeft_ = 0;
  uint32_t cmdTimeoutMs_ = 0;
  uint32_t deadline_ = 0;
  bool haveResult_ = false;
  Reply reply_ = Reply::Timeout;
  char value_[kLineCap] = {};
  char error_[32] = {};

  // Line being received.
  char line_[kLineCap + 1] = {};
  size_t lineLen_ = 0;
  bool lineOverflow_ = false;

  // Packet being sent.
  uint8_t tx_[mesh::kMaxFrame] = {};
  size_t txLen_ = 0;
  uint8_t txTries_ = 0;
  bool txDoneSeen_ = false;
  uint32_t txDeadline_ = 0;

  // Received packets.
  struct RxPacket {
    uint8_t bytes[mesh::kMaxFrame];
    uint8_t n;
    int8_t rssi;
    int8_t snr;
  };
  RxPacket rx_[kRxQueue];
  size_t rxHead_ = 0, rxCount_ = 0;

  DriverStats stats_;
};

}  // namespace rak
