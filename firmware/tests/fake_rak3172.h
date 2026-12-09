// A RAK3172 running RUI3 in a box, for the driver tests. Behaviour follows the
// RUI3 AT Command Manual (P2P Instructions): answers end with OK or an AT_* code,
// queries answer "AT+XXX=<value>" first, AT+NWM=0 reboots with a banner,
// continuous RX (AT+PRECV=65534) refuses PSEND/PRECV/P2P changes with
// AT_BUSY_ERROR, received packets come as "+EVT:RXP2P:<rssi>:<snr>:<hex>".
// Faults can be switched on to test recovery.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

#include "rak3172.h"
#include "radio_config.h"

struct FakeRak3172 : rak::Port {
  // ---- module state
  int nwm = 1;               // factory default: LoRaWAN
  std::string p2p = "868000000:7:0:0:8:14";
  uint16_t sync = 0x1424;
  int cad = 0;
  int rxMode = 0;            // 0 off, 65534 continuous
  bool echo = false;
  bool held = false;         // RST asserted

  // ---- options and faults
  bool hasSyncWord = true;
  bool hasCad = true;
  bool bwInKhzOnly = false;     // refuse BW given as an index
  bool answerP2pInKhz = false;  // AT+P2P=? shows the BW in kHz
  bool silent = false;          // no output at all (dead / unplugged)
  bool silentUntilReset = false;
  int dropAnswers = 0;          // swallow this many final answers
  bool configWontStick = false; // writes say OK but nothing changes
  bool noTxDone = false;
  int nwmRebootsWithoutOk = 0;  // reboot banner without the OK first

  // ---- what happened
  std::vector<std::string> commands;
  std::vector<std::vector<uint8_t>> sent;
  int resets = 0;
  int flashWrites = 0;

  uint32_t now = 0;
  std::deque<std::pair<uint32_t, std::string>> out;  // (due time, text)
  std::string toRead;
  std::string inLine;

  // ---- rak::Port
  size_t writable() const override { return 1024; }
  void write(const uint8_t* d, size_t n) override {
    for (size_t i = 0; i < n; i++) {
      const char c = static_cast<char>(d[i]);
      if (c == '\r') continue;
      if (c == '\n') {
        handle(inLine);
        inLine.clear();
      } else {
        inLine += c;
      }
    }
  }
  int read() override {
    if (toRead.empty()) return -1;
    const int c = static_cast<uint8_t>(toRead.front());
    toRead.erase(0, 1);
    return c;
  }
  void setReset(bool asserted) override {
    if (asserted && !held) {
      held = true;
      out.clear();
      toRead.clear();
    } else if (!asserted && held) {
      held = false;
      resets++;
      if (silentUntilReset) silent = false;
      rxMode = 0;
      banner(100);
    }
  }

  // ---- test controls
  void tick(uint32_t t) {
    now = t;
    while (!out.empty() && out.front().first <= now) {
      if (!silent && !held) toRead += out.front().second;
      out.pop_front();
    }
  }
  void say(const std::string& line, uint32_t delay = 2) {
    out.emplace_back(now + delay, line + "\r\n");
  }
  void banner(uint32_t delay) {
    say("RAKwireless RAK3172", delay);
    say("------------------------------------------------------", delay);
    say("Version: RUI_4.1.0_RAK3172-E", delay);
    say(nwm == 0 ? "Current Work Mode: LoRa P2P." : "Current Work Mode: LoRaWAN.", delay);
  }
  // A packet on the air: only heard in RX mode.
  bool inject(const std::vector<uint8_t>& bytes, int rssi = -60, int snr = 9) {
    if (rxMode == 0 || silent || held) return false;
    std::string hex;
    char b[3];
    for (uint8_t x : bytes) {
      std::snprintf(b, sizeof(b), "%02X", x);
      hex += b;
    }
    say("+EVT:RXP2P:" + std::to_string(rssi) + ":" + std::to_string(snr) + ":" + hex);
    return true;
  }
  void rebootNow() {
    rxMode = 0;
    banner(1);
  }
  int count(const std::string& cmd) const {
    int n = 0;
    for (const auto& c : commands) n += c == cmd;
    return n;
  }
  bool sawPrefix(const std::string& p) const {
    for (const auto& c : commands) {
      if (c.rfind(p, 0) == 0) return true;
    }
    return false;
  }

 private:
  void final(const std::string& code) {
    if (dropAnswers > 0) {
      dropAnswers--;
      return;
    }
    say(code);
  }
  static int bwIndex(const std::string& f) {
    if (f == "0" || f == "125") return 0;
    if (f == "1" || f == "250") return 1;
    if (f == "2" || f == "500") return 2;
    return -1;
  }
  std::string p2pAnswer() const {
    if (!answerP2pInKhz) return p2p;
    // swap field 3 from index to kHz
    std::vector<std::string> f;
    size_t s = 0, e;
    while ((e = p2p.find(':', s)) != std::string::npos) {
      f.push_back(p2p.substr(s, e - s));
      s = e + 1;
    }
    f.push_back(p2p.substr(s));
    static const char* kKhz[] = {"125", "250", "500"};
    f[2] = kKhz[bwIndex(f[2])];
    std::string r;
    for (size_t i = 0; i < f.size(); i++) r += (i ? ":" : "") + f[i];
    return r;
  }

  void handle(const std::string& line) {
    if (held) return;
    commands.push_back(line);
    if (silent) return;
    if (echo) say(line, 1);
    const auto eq = line.find('=');
    const std::string name = line.substr(0, eq);
    const std::string arg = eq == std::string::npos ? "" : line.substr(eq + 1);
    const bool query = arg == "?";
    const bool busy = rxMode == 65534;

    if (line == "AT") return final("OK");
    if (name == "AT+VER" && query) {
      say("AT+VER=RUI_4.1.0_RAK3172-E");
      return final("OK");
    }
    if (name == "AT+NWM") {
      if (query) {
        say("AT+NWM=" + std::to_string(nwm));
        return final("OK");
      }
      if (arg != "0" && arg != "1") return final("AT_PARAM_ERROR");
      nwm = std::stoi(arg);
      flashWrites++;
      if (nwmRebootsWithoutOk > 0) {
        nwmRebootsWithoutOk--;
      } else {
        final("OK");
      }
      rxMode = 0;
      banner(300);
      return;
    }
    if (name == "AT+PRECV") {
      // In continuous RX only AT+PRECV=0 is accepted (manual: "RX mode must be
      // disabled first via AT+PRECV=0").
      if (busy && arg != "0") return final("AT_BUSY_ERROR");
      if (arg == "0") {
        rxMode = 0;
      } else if (arg == "65534") {
        rxMode = 65534;
      } else {
        return final("AT_PARAM_ERROR");
      }
      return final("OK");
    }
    if (name == "AT+P2P") {
      if (query) {
        say("AT+P2P=" + p2pAnswer());
        return final("OK");
      }
      if (busy) return final("AT_BUSY_ERROR");
      rak::RadioConfig c;
      if (!rak::parseP2p(arg.c_str(), c)) return final("AT_PARAM_ERROR");
      std::vector<std::string> f;
      size_t s = 0, e;
      while ((e = arg.find(':', s)) != std::string::npos) {
        f.push_back(arg.substr(s, e - s));
        s = e + 1;
      }
      f.push_back(arg.substr(s));
      const bool asIndex = f[2] == "0" || f[2] == "1" || f[2] == "2";
      if (bwInKhzOnly && asIndex) return final("AT_PARAM_ERROR");
      if (!configWontStick) {
        f[2] = std::to_string(bwIndex(f[2]));
        p2p = f[0] + ":" + f[1] + ":" + f[2] + ":" + f[3] + ":" + f[4] + ":" + f[5];
      }
      flashWrites++;
      return final("OK");
    }
    if (name == "AT+SYNCWORD") {
      if (!hasSyncWord) return final("AT_COMMAND_NOT_FOUND");
      if (query) {
        char b[24];
        std::snprintf(b, sizeof(b), "AT+SYNCWORD=%04X", sync);
        say(b);
        return final("OK");
      }
      if (busy) return final("AT_BUSY_ERROR");
      uint16_t v;
      if (!rak::parseSyncWord(arg.c_str(), v)) return final("AT_PARAM_ERROR");
      if (!configWontStick) sync = v;
      flashWrites++;
      return final("OK");
    }
    if (name == "AT+CAD") {
      if (!hasCad) return final("AT_COMMAND_NOT_FOUND");
      if (query) {
        say("AT+CAD=" + std::to_string(cad));
        return final("OK");
      }
      if (arg != "0" && arg != "1") return final("AT_PARAM_ERROR");
      if (!configWontStick) cad = std::stoi(arg);
      flashWrites++;
      return final("OK");
    }
    if (name == "AT+PSEND") {
      if (busy) return final("AT_BUSY_ERROR");
      if (arg.empty() || arg.size() % 2 || arg.size() > 500) return final("AT_PARAM_ERROR");
      std::vector<uint8_t> bytes;
      for (size_t i = 0; i < arg.size(); i += 2) {
        bytes.push_back(static_cast<uint8_t>(std::stoi(arg.substr(i, 2), nullptr, 16)));
      }
      sent.push_back(bytes);
      final("OK");
      if (!noTxDone) say("+EVT:TXP2P DONE", 60);
      return;
    }
    final("AT_COMMAND_NOT_FOUND");
  }
};
