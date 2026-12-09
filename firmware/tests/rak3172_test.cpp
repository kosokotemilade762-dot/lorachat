// RAK3172 AT P2P driver (DECISIONS #77) against FakeRak3172.
#include <doctest/doctest.h>

#include <string>
#include <vector>

#include "fake_rak3172.h"
#include "rak3172.h"

using rak::Link;
using rak::Rak3172;

namespace {

struct LogLines : rak::Log {
  std::vector<std::string> lines;
  void line(const char* t) override { lines.emplace_back(t); }
};

struct Bench {
  FakeRak3172 fake;
  LogLines log;
  Rak3172 radio{fake, &log};
  uint32_t now = 0;

  void start(const rak::RadioConfig& c = rak::RadioConfig{}) { radio.begin(c, now); }
  void run(uint32_t ms) {
    for (uint32_t i = 0; i < ms; i++) {
      now++;
      fake.tick(now);
      radio.poll(now);
    }
  }
  // Runs until online (or gives up after `ms`).
  bool runUntilOnline(uint32_t ms = 20000) {
    for (uint32_t i = 0; i < ms; i++) {
      run(1);
      if (radio.ready()) return true;
    }
    return false;
  }
  // A module already set up the way we want.
  void preconfigure() {
    fake.nwm = 0;
    fake.p2p = "921500000:7:0:0:12:22";
    fake.sync = 0x54C4;
    fake.cad = 1;
  }
};

std::vector<uint8_t> packet(size_t n, uint8_t seed = 1) {
  std::vector<uint8_t> v(n);
  for (size_t i = 0; i < n; i++) v[i] = static_cast<uint8_t>(seed + i * 7);
  return v;
}

}  // namespace

TEST_CASE("factory-fresh module: RST pulse, P2P mode, full config, read-back, continuous RX") {
  Bench b;
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK(b.radio.online());
  CHECK(b.fake.resets == 1);
  CHECK(b.fake.nwm == 0);
  CHECK(b.fake.count("AT+NWM=0") == 1);
  CHECK(b.fake.count("AT+P2P=921500000:7:0:0:12:22") == 1);
  CHECK(b.fake.count("AT+SYNCWORD=54C4") == 1);
  CHECK(b.fake.count("AT+CAD=1") == 1);
  CHECK(b.fake.p2p == "921500000:7:0:0:12:22");
  CHECK(b.fake.sync == 0x54C4);
  CHECK(b.fake.cad == 1);
  CHECK(b.fake.rxMode == 65534);
  // Read back after writing: two rounds of reads.
  CHECK(b.fake.count("AT+P2P=?") == 2);
  CHECK(b.radio.stats().configWrites == 1);
  CHECK(std::string(b.radio.version()) == "RUI_4.1.0_RAK3172-E");
}

TEST_CASE("module already configured: nothing is rewritten (no flash wear)") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.flashWrites == 0);
  CHECK(b.radio.stats().configWrites == 0);
  CHECK(b.fake.count("AT+P2P=?") == 1);
  CHECK(b.fake.rxMode == 65534);
}

TEST_CASE("read-back accepts the bandwidth in kHz") {
  Bench b;
  b.preconfigure();
  b.fake.answerP2pInKhz = true;  // "921500000:7:125:0:12:22"
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.flashWrites == 0);
}

TEST_CASE("a module that wants the bandwidth in kHz gets it in kHz") {
  Bench b;
  b.fake.bwInKhzOnly = true;
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.count("AT+P2P=921500000:7:0:0:12:22") == 1);
  CHECK(b.fake.count("AT+P2P=921500000:7:125:0:12:22") == 1);
  CHECK(b.fake.p2p == "921500000:7:0:0:12:22");
}

TEST_CASE("config that won't stick: offline after two write rounds, no endless flash writes") {
  Bench b;
  b.fake.configWontStick = true;
  b.start();
  CHECK_FALSE(b.runUntilOnline(10000));
  CHECK(b.radio.link() == Link::Offline);
  CHECK_FALSE(b.radio.ready());
  CHECK(b.fake.count("AT+P2P=921500000:7:0:0:12:22") <= 2);
}

TEST_CASE("RUI3 without AT+SYNCWORD / AT+CAD: still online, features reported missing") {
  Bench b;
  b.preconfigure();
  b.fake.hasSyncWord = false;
  b.fake.hasCad = false;
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK_FALSE(b.radio.syncWordSupported());
  CHECK_FALSE(b.radio.cadSupported());
}

TEST_CASE("AT+NWM=0 that reboots without answering OK still works") {
  Bench b;
  b.fake.nwmRebootsWithoutOk = 1;
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.nwm == 0);
  CHECK(b.radio.stats().unexpectedBoots == 0);
}

TEST_CASE("send: RX off, PSEND as hex, TXP2P DONE, RX re-armed") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  const auto p = packet(200);
  REQUIRE(b.radio.transmit(p.data(), p.size()));
  CHECK_FALSE(b.radio.ready());  // busy until done
  REQUIRE(b.runUntilOnline());
  REQUIRE(b.fake.sent.size() == 1);
  CHECK(b.fake.sent[0] == p);
  CHECK(b.radio.stats().txDone == 1);
  CHECK(b.fake.rxMode == 65534);
  const size_t n = b.fake.commands.size();
  CHECK(b.fake.commands[n - 3] == "AT+PRECV=0");
  CHECK(b.fake.commands[n - 2].rfind("AT+PSEND=", 0) == 0);
  CHECK(b.fake.commands[n - 2].size() == 9 + 400);
  CHECK(b.fake.commands[n - 1] == "AT+PRECV=65534");
}

TEST_CASE("receive: packet, RSSI and SNR come out; RX re-armed after every packet") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  const int armsBefore = b.fake.count("AT+PRECV=65534");
  const auto p = packet(57, 3);
  REQUIRE(b.fake.inject(p, -97, -6));
  b.run(50);
  uint8_t out[200];
  size_t n = 0;
  int8_t rssi = 0, snr = 0;
  REQUIRE(b.radio.takePacket(out, n, rssi, snr));
  CHECK(std::vector<uint8_t>(out, out + n) == p);
  CHECK(rssi == -97);
  CHECK(snr == -6);
  CHECK(b.fake.count("AT+PRECV=65534") == armsBefore + 1);
  CHECK(b.radio.ready());
  CHECK_FALSE(b.radio.takePacket(out, n, rssi, snr));
}

TEST_CASE("garbage and malformed events are ignored and counted") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  b.fake.say("+EVT:RXP2P:-50:5:ABC");  // odd hex
  b.fake.say("+EVT:RXP2P:-50:5:ZZ");   // not hex
  b.fake.say("\x01\x02 noise");
  b.fake.say(std::string(900, 'A'));   // longer than any line
  b.run(100);
  uint8_t out[200];
  size_t n;
  int8_t r, s;
  CHECK_FALSE(b.radio.takePacket(out, n, r, s));
  CHECK(b.radio.stats().rxBad == 3);
  CHECK(b.radio.online());
  const auto p = packet(20);
  REQUIRE(b.radio.transmit(p.data(), p.size()));
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.sent.size() == 1);
}

TEST_CASE("a lost answer is retried, not fatal") {
  Bench b;
  b.preconfigure();
  b.fake.dropAnswers = 2;  // the first two final answers vanish
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK(b.radio.stats().cmdTimeouts == 2);
  CHECK(b.fake.resets == 1);  // just the start-up reset
}

TEST_CASE("module stops answering: RST pulse, banner, full config, back online") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  b.fake.silent = true;
  b.fake.silentUntilReset = true;
  b.fake.rxMode = 0;
  b.run(Rak3172::kHealthEveryMs + 5000);  // health check notices
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.resets == 2);
  CHECK(b.fake.rxMode == 65534);
  CHECK(b.fake.count("AT+P2P=?") == 2);  // config read back again after the reset
}

TEST_CASE("dead module: offline after 3 resets, ready() false, retried every 30 s") {
  Bench b;
  b.preconfigure();
  b.fake.silent = true;
  b.start();
  b.run(20000);
  CHECK(b.radio.link() == Link::Offline);
  CHECK_FALSE(b.radio.ready());
  const auto p = packet(10);
  CHECK_FALSE(b.radio.transmit(p.data(), p.size()));
  CHECK(b.fake.resets == 1 + Rak3172::kMaxRecoveries);
  // It comes back (e.g. a loose wire): found at the next 30 s retry.
  b.fake.silent = false;
  REQUIRE(b.runUntilOnline(Rak3172::kOfflineRetryMs + 10000));
  CHECK(b.radio.online());
}

TEST_CASE("module reboots by itself (brown-out): config re-checked, RX re-armed") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  b.fake.rebootNow();
  b.run(5);
  CHECK_FALSE(b.radio.ready());
  REQUIRE(b.runUntilOnline());
  CHECK(b.radio.stats().unexpectedBoots == 1);
  CHECK(b.fake.rxMode == 65534);
  CHECK(b.fake.resets == 1);  // no RST pulse needed
}

TEST_CASE("no TXP2P DONE: counted as failed, module checked, stays usable") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  b.fake.noTxDone = true;
  const auto p = packet(30);
  REQUIRE(b.radio.transmit(p.data(), p.size()));
  REQUIRE(b.runUntilOnline(10000));
  CHECK(b.radio.stats().txFailed == 1);
  CHECK(b.fake.rxMode == 65534);
}

TEST_CASE("new settings at runtime are written and read back") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  rak::RadioConfig c = rak::presetConfig(rak::Preset::LongRange);
  REQUIRE(b.radio.setConfig(c));
  CHECK_FALSE(b.radio.ready());
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.p2p == "921500000:9:0:0:12:22");
  CHECK(b.fake.rxMode == 65534);
  c.sf = 13;
  CHECK_FALSE(b.radio.setConfig(c));
}

TEST_CASE("echo on (ATE): echoed commands are not taken as answers") {
  Bench b;
  b.preconfigure();
  b.fake.echo = true;
  b.start();
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.flashWrites == 0);
}

TEST_CASE("requestReset: RST pulse and full config") {
  Bench b;
  b.preconfigure();
  b.start();
  REQUIRE(b.runUntilOnline());
  b.radio.requestReset();
  CHECK_FALSE(b.radio.ready());
  REQUIRE(b.runUntilOnline());
  CHECK(b.fake.resets == 2);
}
