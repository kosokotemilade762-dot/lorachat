#include "rak3172.h"

#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace rak {

namespace {

bool atOrAfter(uint32_t a, uint32_t b) { return static_cast<int32_t>(a - b) >= 0; }

bool startsWith(const char* s, const char* prefix) {
  return std::strncmp(s, prefix, std::strlen(prefix)) == 0;
}

int hexDigit(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

// Parses a signed decimal integer and the ':' after it.
bool takeInt(const char*& p, long& v) {
  char* end = nullptr;
  v = std::strtol(p, &end, 10);
  if (end == p || *end != ':') return false;
  p = end + 1;
  return true;
}

int8_t clamp8(long v) { return static_cast<int8_t>(v < -128 ? -128 : (v > 127 ? 127 : v)); }

}  // namespace

Rak3172::Rak3172(Port& port, Log* log) : port_(port), log_(log) {}

void Rak3172::logf(const char* fmt, ...) {
  if (log_ == nullptr) return;
  char buf[160];
  va_list ap;
  va_start(ap, fmt);
  std::vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  log_->line(buf);
}

const char* Rak3172::stepName() const {
  switch (step_) {
    case Step::ResetLow: return "reset";
    case Step::BootWait: return "booting";
    case Step::Probe: return "probing";
    case Step::QueryVersion: case Step::QueryNwm: case Step::SetNwm: case Step::RxOffCfg:
    case Step::ReadP2p: case Step::ReadSync: case Step::ReadCad:
      return "checking config";
    case Step::WriteP2p: case Step::WriteSync: case Step::WriteCad: return "writing config";
    case Step::ArmRx: return "arming rx";
    case Step::Idle: return "listening";
    case Step::TxRxOff: case Step::TxSend: case Step::TxWaitDone: return "sending";
    case Step::Health: return "health check";
    case Step::OfflineWait: return "offline";
  }
  return "?";
}

// ------------------------------------------------------------------ control

void Rak3172::begin(const RadioConfig& cfg, uint32_t nowMs) {
  now_ = nowMs;
  want_ = cfg;
  link_ = Link::Starting;
  recoveries_ = 0;
  go(Step::ResetLow);
}

bool Rak3172::setConfig(const RadioConfig& cfg) {
  if (validate(cfg) != nullptr) return false;
  want_ = cfg;
  reconfigure_ = true;
  return true;
}

void Rak3172::requestReset() {
  recoveries_ = 0;
  link_ = Link::Starting;
  waiting_ = false;
  haveResult_ = false;
  go(Step::ResetLow);
}

void Rak3172::go(Step s) {
  step_ = s;
  entered_ = false;
  stepAt_ = now_;
}

void Rak3172::recover(const char* why) {
  waiting_ = false;
  haveResult_ = false;
  if (recoveries_ >= kMaxRecoveries) {
    if (link_ != Link::Offline) logf("[RADIO] offline: %s; retrying every %lus", why,
                                     static_cast<unsigned long>(kOfflineRetryMs / 1000));
    link_ = Link::Offline;
    go(Step::OfflineWait);
    return;
  }
  recoveries_++;
  logf("[RADIO] %s: resetting the RAK3172 (try %u of %u)", why, recoveries_, kMaxRecoveries);
  if (link_ == Link::Online) link_ = Link::Starting;
  go(Step::ResetLow);
}

void Rak3172::goOnline() {
  if (link_ != Link::Online) {
    logf("[RADIO] online: %lu Hz SF%u BW%u CR4/%u pre %u %u dBm sync %04X CAD %s",
         static_cast<unsigned long>(want_.freqHz), want_.sf, want_.bwKhz, want_.cr + 5,
         want_.preamble, want_.txPowerDbm, want_.syncWord,
         !cadSupported_ ? "not supported" : (want_.cad ? "on" : "off"));
  }
  link_ = Link::Online;
  recoveries_ = 0;
  nwmSwitches_ = 0;
  go(Step::Idle);
}

// ------------------------------------------------------------------ commands

void Rak3172::startCmd(const char* text, uint32_t timeoutMs, uint8_t tries) {
  std::snprintf(cmd_, sizeof(cmd_), "%s", text);
  triesLeft_ = tries;
  cmdTimeoutMs_ = timeoutMs;
  waiting_ = true;
  haveResult_ = false;
  value_[0] = '\0';
  error_[0] = '\0';
  unsent_ = true;
  sendPending();
}

void Rak3172::sendPending() {
  if (!unsent_) return;
  const size_t n = std::strlen(cmd_);
  if (port_.writable() < n + 2) return;  // try again next poll
  port_.write(reinterpret_cast<const uint8_t*>(cmd_), n);
  port_.write(reinterpret_cast<const uint8_t*>("\r\n"), 2);
  unsent_ = false;
  deadline_ = now_ + cmdTimeoutMs_;
}

// Runs the step's command once; true when its final answer (or timeout) is in.
bool Rak3172::command(const char* text, uint32_t timeoutMs, uint8_t tries) {
  if (!entered_) {
    entered_ = true;
    startCmd(text, timeoutMs, tries);
  }
  if (!haveResult_) return false;
  haveResult_ = false;
  return true;
}

// ------------------------------------------------------------------ input

void Rak3172::onByte(uint8_t c) {
  if (c == '\r' || c == '\n') {
    if (lineOverflow_) {
      stats_.rxBad++;
    } else if (lineLen_ > 0) {
      line_[lineLen_] = '\0';
      onLine(line_);
    }
    lineLen_ = 0;
    lineOverflow_ = false;
    return;
  }
  if (lineLen_ < kLineCap) {
    line_[lineLen_++] = static_cast<char>(c);
  } else {
    lineOverflow_ = true;
  }
}

bool Rak3172::onRxEvent(const char* body) {
  long rssi = 0, snr = 0;
  const char* p = body;
  if (!takeInt(p, rssi) || !takeInt(p, snr)) return false;
  const size_t hexLen = std::strlen(p);
  if (hexLen == 0 || hexLen % 2 != 0 || hexLen / 2 > mesh::kMaxFrame) return false;
  uint8_t bytes[mesh::kMaxFrame];
  for (size_t i = 0; i < hexLen / 2; i++) {
    const int hi = hexDigit(p[2 * i]), lo = hexDigit(p[2 * i + 1]);
    if (hi < 0 || lo < 0) return false;
    bytes[i] = static_cast<uint8_t>(hi << 4 | lo);
  }
  if (rxCount_ == kRxQueue) {
    stats_.rxDropped++;
    return true;
  }
  RxPacket& slot = rx_[(rxHead_ + rxCount_) % kRxQueue];
  std::memcpy(slot.bytes, bytes, hexLen / 2);
  slot.n = static_cast<uint8_t>(hexLen / 2);
  slot.rssi = clamp8(rssi);
  slot.snr = clamp8(snr);
  rxCount_++;
  stats_.rxPackets++;
  return true;
}

void Rak3172::onLine(const char* line) {
  lastLineAt_ = now_;

  // Asynchronous events can arrive at any time, even mid-command.
  if (startsWith(line, "+EVT:RXP2P:")) {
    if (!onRxEvent(line + 11)) stats_.rxBad++;
    rearm_ = true;  // re-arm continuous RX after every packet
    return;
  }
  if (startsWith(line, "+EVT:TXP2P")) {
    txDoneSeen_ = true;
    return;
  }
  if (startsWith(line, "+EVT:RXP2P")) {  // RECEIVE TIMEOUT / ERROR: RX stopped
    rearm_ = true;
    return;
  }
  if (startsWith(line, "+EVT:")) return;

  // Boot banner: "RAKwireless RAK3172", "Version: ...", "Current Work Mode: LoRa P2P."
  if (startsWith(line, "Current Work Mode")) {
    if (step_ == Step::BootWait) {
      bannerSeen_ = true;
      bannerAt_ = now_;
    } else if (step_ == Step::SetNwm) {
      // Expected: AT+NWM=0 reboots the module (its OK may never come).
      waiting_ = false;
      haveResult_ = false;
      nwmSwitches_++;
      logf("[RADIO] switched the RAK3172 to LoRa P2P mode (it rebooted)");
      go(Step::BootWait);
      bannerSeen_ = true;
      bannerAt_ = now_;
    } else if (step_ != Step::ResetLow) {
      // The module rebooted by itself (brown-out, crash, watchdog): RX mode is
      // gone and settings must be checked again.
      stats_.unexpectedBoots++;
      logf("[RADIO] RAK3172 rebooted by itself; reconfiguring");
      waiting_ = false;
      haveResult_ = false;
      if (link_ == Link::Online) link_ = Link::Starting;
      go(Step::BootWait);
      bannerSeen_ = true;
      bannerAt_ = now_;
    }
    return;
  }
  if (startsWith(line, "RAKwireless") || startsWith(line, "Version:") ||
      startsWith(line, "-----")) {
    return;
  }

  if (!waiting_ || unsent_) return;  // unsolicited text: ignore
  if (std::strcmp(line, cmd_) == 0) return;  // command echo (ATE on)
  if (std::strcmp(line, "OK") == 0) {
    reply_ = Reply::Ok;
  } else if (startsWith(line, "AT_")) {
    reply_ = Reply::Error;
    std::strncpy(error_, line, sizeof(error_) - 1);
    error_[sizeof(error_) - 1] = '\0';
    stats_.cmdErrors++;
  } else {
    std::snprintf(value_, sizeof(value_), "%s", line);  // a query's answer
    return;
  }
  waiting_ = false;
  haveResult_ = true;
}

// ------------------------------------------------------------------ config flow

// After the three reads: done, or write what's wrong (at most kMaxWriteRounds).
void Rak3172::afterRead() {
  if (p2pOk_ && syncOk_ && cadOk_) {
    go(Step::ArmRx);
    return;
  }
  if (writeRounds_ >= kMaxWriteRounds) {
    logf("[RADIO] config read-back still wrong after %u writes", kMaxWriteRounds);
    recoveries_ = kMaxRecoveries;  // rewriting flash in a loop won't help
    recover("config won't stick");
    return;
  }
  writeRounds_++;
  stats_.configWrites++;
  logf("[RADIO] config differs (%s%s%s); rewriting", p2pOk_ ? "" : "P2P ",
       syncOk_ ? "" : "sync word ", cadOk_ ? "" : "CAD");
  nextWrite();
}

void Rak3172::nextWrite() {
  if (!p2pOk_) {
    go(Step::WriteP2p);
  } else if (!syncOk_) {
    go(Step::WriteSync);
  } else if (!cadOk_) {
    go(Step::WriteCad);
  } else {
    go(Step::ReadP2p);  // verify what we wrote
  }
}

// ------------------------------------------------------------------ poll

void Rak3172::poll(uint32_t nowMs) {
  now_ = nowMs;
  for (int i = 0; i < 1024; i++) {
    const int c = port_.read();
    if (c < 0) break;
    onByte(static_cast<uint8_t>(c));
  }
  sendPending();
  if (waiting_ && !unsent_ && atOrAfter(now_, deadline_)) {
    stats_.cmdTimeouts++;
    if (triesLeft_ > 1) {
      triesLeft_--;
      unsent_ = true;
      sendPending();
    } else {
      waiting_ = false;
      haveResult_ = true;
      reply_ = Reply::Timeout;
    }
  }

  char buf[sizeof(cmd_)];
  switch (step_) {
    case Step::ResetLow:
      if (!entered_) {
        entered_ = true;
        port_.setReset(true);
        lineLen_ = 0;
        lineOverflow_ = false;
        break;
      }
      if (atOrAfter(now_, stepAt_ + kResetPulseMs)) {
        port_.setReset(false);
        stats_.resets++;
        bannerSeen_ = false;
        go(Step::BootWait);
      }
      break;

    case Step::BootWait:
      if ((bannerSeen_ && atOrAfter(now_, bannerAt_ + kBootSettleMs)) ||
          atOrAfter(now_, stepAt_ + kBootWaitMs)) {
        go(Step::Probe);
      }
      break;

    case Step::Probe:
      if (!command("AT", 500)) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT");
      } else {
        go(Step::QueryVersion);
      }
      break;

    case Step::QueryVersion:
      if (!command("AT+VER=?", kCmdTimeoutMs, 1)) break;
      if (reply_ == Reply::Ok && value_[0] != '\0') {
        const char* v = std::strchr(value_, '=');
        const char* src = v != nullptr ? v + 1 : value_;
        std::strncpy(version_, src, sizeof(version_) - 1);
        version_[sizeof(version_) - 1] = '\0';
      }
      writeRounds_ = 0;
      p2pKhzTried_ = false;
      go(Step::QueryNwm);
      break;

    case Step::QueryNwm:
      if (!command("AT+NWM=?")) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+NWM=?");
      } else {
        const char* v = std::strchr(value_, '=');
        v = v != nullptr ? v + 1 : value_;
        if (reply_ == Reply::Ok && v[0] == '0' && v[1] == '\0') {
          go(Step::RxOffCfg);
        } else {
          go(Step::SetNwm);
        }
      }
      break;

    case Step::SetNwm:
      if (nwmSwitches_ >= 2) {
        recoveries_ = kMaxRecoveries;
        recover("won't switch to P2P mode (AT+NWM=0)");
        break;
      }
      // The module answers and reboots (or just reboots): wait for the banner.
      if (!command("AT+NWM=0", kCmdTimeoutMs, 1)) break;
      // Answered (or timed out) before its reboot banner: wait for the banner.
      nwmSwitches_++;
      bannerSeen_ = false;
      go(Step::BootWait);
      break;

    case Step::RxOffCfg:
      if (!command("AT+PRECV=0")) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+PRECV=0");
      } else {
        go(Step::ReadP2p);
      }
      break;

    case Step::ReadP2p:
      if (!command("AT+P2P=?")) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+P2P=?");
        break;
      }
      p2pOk_ = reply_ == Reply::Ok && parseP2p(value_, have_) && sameP2p(have_, want_);
      go(Step::ReadSync);
      break;

    case Step::ReadSync:
      if (!command("AT+SYNCWORD=?")) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+SYNCWORD=?");
        break;
      }
      if (reply_ == Reply::Error && std::strcmp(error_, "AT_BUSY_ERROR") != 0) {
        if (syncSupported_) logf("[RADIO] this RUI3 has no AT+SYNCWORD (%s): default sync word", error_);
        syncSupported_ = false;
        syncOk_ = true;
      } else {
        syncSupported_ = true;
        syncOk_ = reply_ == Reply::Ok && parseSyncWord(value_, have_.syncWord) &&
                  have_.syncWord == want_.syncWord;
      }
      go(Step::ReadCad);
      break;

    case Step::ReadCad:
      if (!command("AT+CAD=?")) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+CAD=?");
        break;
      }
      if (reply_ == Reply::Error && std::strcmp(error_, "AT_BUSY_ERROR") != 0) {
        if (cadSupported_) logf("[RADIO] this RUI3 has no AT+CAD (%s): random backoff only", error_);
        cadSupported_ = false;
        cadOk_ = true;
      } else {
        cadSupported_ = true;
        cadOk_ = reply_ == Reply::Ok && parseFlag(value_, have_.cad) && have_.cad == want_.cad;
      }
      afterRead();
      break;

    case Step::WriteP2p:
      formatP2pSet(want_, p2pKhz_, buf, sizeof(buf));
      if (!command(buf)) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+P2P=");
      } else if (reply_ == Reply::Error && !p2pKhzTried_) {
        // Some RUI3 versions take the bandwidth in kHz instead of as an index.
        p2pKhzTried_ = true;
        p2pKhz_ = !p2pKhz_;
        go(Step::WriteP2p);
      } else {
        p2pOk_ = true;  // verified by the next read-back
        nextWrite();
      }
      break;

    case Step::WriteSync:
      std::snprintf(buf, sizeof(buf), "AT+SYNCWORD=%04X", want_.syncWord);
      if (!command(buf)) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+SYNCWORD=");
      } else {
        syncOk_ = true;
        nextWrite();
      }
      break;

    case Step::WriteCad:
      std::snprintf(buf, sizeof(buf), "AT+CAD=%d", want_.cad ? 1 : 0);
      if (!command(buf)) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+CAD=");
      } else {
        cadOk_ = true;
        nextWrite();
      }
      break;

    case Step::ArmRx:
      if (!entered_) {
        rearm_ = false;
        stats_.rearms++;
      }
      // OK, or an error meaning "already in continuous RX": both are fine.
      if (!command("AT+PRECV=65534")) break;
      if (reply_ == Reply::Timeout) {
        recover("no answer to AT+PRECV=65534");
      } else {
        goOnline();
      }
      break;

    case Step::Idle:
      if (reconfigure_) {
        reconfigure_ = false;
        writeRounds_ = 0;
        p2pKhzTried_ = false;
        go(Step::RxOffCfg);
      } else if (rearm_) {
        go(Step::ArmRx);
      } else if (atOrAfter(now_, lastLineAt_ + kHealthEveryMs) &&
                 atOrAfter(now_, stepAt_ + kHealthEveryMs)) {
        go(Step::Health);
      }
      break;

    case Step::Health:
      if (!command("AT", 500)) break;
      if (reply_ == Reply::Timeout) {
        recover("stopped answering");
      } else {
        go(Step::ArmRx);  // make sure RX is on
      }
      break;

    case Step::TxRxOff:
      if (!command("AT+PRECV=0")) break;
      if (reply_ == Reply::Timeout) {
        stats_.txFailed++;
        recover("no answer to AT+PRECV=0");
      } else {
        go(Step::TxSend);
      }
      break;

    case Step::TxSend: {
      if (!entered_) {
        std::memcpy(buf, "AT+PSEND=", 9);
        static const char kHex[] = "0123456789ABCDEF";
        for (size_t i = 0; i < txLen_; i++) {
          buf[9 + 2 * i] = kHex[tx_[i] >> 4];
          buf[10 + 2 * i] = kHex[tx_[i] & 0x0F];
        }
        buf[9 + 2 * txLen_] = '\0';
        txDoneSeen_ = false;
      }
      // One try: a lost OK doesn't mean it wasn't sent, and a double send is worse.
      if (!command(buf, kCmdTimeoutMs, 1)) break;
      if (reply_ == Reply::Ok) {
        const mesh::LoraParams lp = loraParams(want_);
        txDeadline_ = now_ + mesh::loraAirtimeMs(lp, txLen_) + kTxDoneMarginMs;
        go(Step::TxWaitDone);
      } else if (reply_ == Reply::Error && ++txTries_ < 2) {
        go(Step::TxRxOff);  // e.g. AT_BUSY_ERROR: RX was still on
      } else {
        stats_.txFailed++;
        if (reply_ == Reply::Timeout) {
          go(Step::Health);
        } else {
          logf("[RADIO] AT+PSEND refused: %s", error_);
          go(Step::ArmRx);
        }
      }
      break;
    }

    case Step::TxWaitDone:
      if (txDoneSeen_) {
        stats_.txDone++;
        go(Step::ArmRx);
      } else if (atOrAfter(now_, txDeadline_)) {
        stats_.txFailed++;
        logf("[RADIO] no +EVT:TXP2P DONE; checking the module");
        go(Step::Health);
      }
      break;

    case Step::OfflineWait:
      if (atOrAfter(now_, stepAt_ + kOfflineRetryMs) && link_ == Link::Offline) {
        recoveries_ = 0;
        go(Step::ResetLow);
      }
      break;
  }
}

// ------------------------------------------------------------------ mesh::Radio

bool Rak3172::ready() {
  return step_ == Step::Idle && link_ == Link::Online && !rearm_ && !reconfigure_ &&
         rxCount_ < kRxQueue;
}

bool Rak3172::transmit(const uint8_t* data, size_t n) {
  if (n == 0 || n > mesh::kMaxFrame || !ready()) return false;
  std::memcpy(tx_, data, n);
  txLen_ = n;
  txTries_ = 0;
  go(Step::TxRxOff);
  return true;
}

bool Rak3172::takePacket(uint8_t* out, size_t& n, int8_t& rssi, int8_t& snr) {
  if (rxCount_ == 0) return false;
  const RxPacket& p = rx_[rxHead_];
  std::memcpy(out, p.bytes, p.n);
  n = p.n;
  rssi = p.rssi;
  snr = p.snr;
  rxHead_ = (rxHead_ + 1) % kRxQueue;
  rxCount_--;
  return true;
}

}  // namespace rak
