#include "radio_e220.h"

#include <Preferences.h>

namespace {
// Fixed config (PLAN.md §3) except REG0 (byte 5), which carries the air rate.
// C0 = write, from address 0x00, 6 bytes: ADDH ADDL REG0 REG1 REG2 REG3.
const uint8_t kConfigCmd[9] = {0xC0, 0x00, 0x06, 0x00, 0x00, 0x62, 0x00, 0x41, 0x93};
const uint8_t kReadCmd[3] = {0xC1, 0x00, 0x06};
// End of a received packet: no byte for ~19 byte-times at 9600 baud (as in Phase 0).
const uint32_t kRxGapMs = 20;
const char* kPrefsNs = "lorachat";
const char* kPrefsRate = "air_rate";
}  // namespace

bool E220::waitAux(uint32_t timeoutMs) {
  const uint32_t start = millis();
  while (digitalRead(kPinAux) == LOW) {
    if (millis() - start > timeoutMs) return false;
    delay(1);
  }
  delay(2);  // datasheet: ~2 ms after AUX rises
  return true;
}

void E220::setMode(bool m0, bool m1) {
  waitAux(1000);
  digitalWrite(kPinM0, m0 ? HIGH : LOW);
  digitalWrite(kPinM1, m1 ? HIGH : LOW);
  delay(10);
  waitAux(1000);
}

size_t E220::readBytes(uint8_t* buf, size_t n, uint32_t timeoutMs) {
  size_t got = 0;
  const uint32_t start = millis();
  while (got < n && millis() - start < timeoutMs) {
    if (Serial1.available()) buf[got++] = Serial1.read();
  }
  return got;
}

// Writes the whole config with the current air rate and checks the read-back.
// Leaves the module in normal (transparent) mode.
bool E220::writeConfig(Stream* log) {
  uint8_t cmd[9];
  memcpy(cmd, kConfigCmd, sizeof(cmd));
  cmd[5] = mesh::e220Reg0(profile_.airRateCode);

  setMode(true, true);  // config mode
  while (Serial1.available()) Serial1.read();
  Serial1.write(cmd, sizeof(cmd));
  uint8_t resp[9];
  readBytes(resp, sizeof(resp), 500);
  waitAux(1000);
  while (Serial1.available()) Serial1.read();
  Serial1.write(kReadCmd, sizeof(kReadCmd));
  const size_t n = readBytes(resp, sizeof(resp), 500);
  const bool ok = n == 9 && resp[0] == 0xC1 && memcmp(resp + 3, cmd + 3, 6) == 0;
  if (log != nullptr) {
    log->print("E220 config read-back:");
    for (size_t i = 0; i < n; i++) log->printf(" %02X", resp[i]);
    log->println(ok ? " (OK)" : " (MISMATCH - check wiring, see docs/PHASE0.md)");
  }
  setMode(false, false);  // normal (transparent) mode
  while (Serial1.available()) Serial1.read();
  rxLen_ = 0;
  rxOverflow_ = false;
  return ok;
}

bool E220::begin(Stream& log) {
  pinMode(kPinAux, INPUT);
  pinMode(kPinM0, OUTPUT);
  pinMode(kPinM1, OUTPUT);
  // Buffers big enough for a whole 200-byte frame, so write() never blocks the loop.
  Serial1.setRxBufferSize(512);
  Serial1.setTxBufferSize(256);
  Serial1.begin(9600, SERIAL_8N1, kPinRx, kPinTx);

  Preferences prefs;
  prefs.begin(kPrefsNs, true);
  const uint8_t saved = prefs.getUChar(kPrefsRate, mesh::kAirRate2k4);
  prefs.end();
  profile_ = mesh::e220Profile(saved);
  const uint16_t r = mesh::airRateTenthsKbps(profile_.airRateCode);
  log.printf("E220 air rate %u.%u kbps (saved setting)\n", r / 10, r % 10);
  configOk_ = writeConfig(&log);
  return configOk_;
}

bool E220::setAirRate(uint8_t code) {
  if (code > mesh::kAirRate19k2) return false;
  const mesh::RadioProfile old = profile_;
  // Let a frame that is still going out finish first (AUX HIGH = idle).
  while (handingOver()) delay(1);
  waitAux(3000);
  trackAux();
  txPending_ = false;
  profile_ = mesh::e220Profile(code);
  const uint16_t tenths = mesh::airRateTenthsKbps(code);
  if (!writeConfig(nullptr)) {
    profile_ = old;  // put the old rate back so we still hear the mesh
    configOk_ = writeConfig(nullptr);
    Serial.printf("[E220] could not switch to %u.%u kbps; old rate kept\n", tenths / 10,
                  tenths % 10);
    return false;
  }
  configOk_ = true;
  Preferences prefs;
  const bool saved = prefs.begin(kPrefsNs, false) && prefs.putUChar(kPrefsRate, code) == 1;
  prefs.end();
  if (!saved) {
    // After a restart this board would be back on the old rate, alone.
    profile_ = old;
    configOk_ = writeConfig(nullptr);
    Serial.println("[E220] could not save the new air rate; old rate kept");
    return false;
  }
  // Also printed when the app changes the rate over Bluetooth.
  Serial.printf("[E220] air rate now %u.%u kbps (saved)\n", tenths / 10, tenths % 10);
  return true;
}

// Our frame is still going through the UART into the module.
bool E220::handingOver() {
  if (handoff_ && millis() - handoffAt_ >= handoffMs_) handoff_ = false;
  return handoff_;
}

void E220::trackAux() {
  const bool low = digitalRead(kPinAux) == LOW;
  const uint32_t now = millis();
  if (low && !auxWasLow_) auxLowAt_ = now;
  if (!low && auxWasLow_ && txPending_) {
    // AUX back HIGH after our write: the frame has left the antenna.
    timing_.count++;
    timing_.lastWriteMs = now - txStartMs_;
    timing_.sumWriteMs += timing_.lastWriteMs;
    if (timing_.lastWriteMs > timing_.maxWriteMs) timing_.maxWriteMs = timing_.lastWriteMs;
    timing_.lastAuxLowMs = now - auxLowAt_;
    timing_.sumAuxLowMs += timing_.lastAuxLowMs;
    txPending_ = false;
  }
  auxWasLow_ = low;
  if (!txPending_ || now - txStartMs_ < txExpectMs_) return;
  // Twice the expected time is over. AUX HIGH: sent, we only missed the edge.
  // Still LOW: listen-before-talk may hold it back a little longer.
  if (!low) {
    txPending_ = false;
  } else if (now - txStartMs_ >= txExpectMs_ + kStuckMs) {
    txPending_ = false;
    txFailed_ = true;
  }
}

mesh::TxState E220::txState() {
  trackAux();
  if (txPending_) return mesh::TxState::Pending;
  return txFailed_ ? mesh::TxState::Failed : mesh::TxState::Done;
}

bool E220::ready() {
  trackAux();
  // Not while our last frame is still going into the module, not mid-packet
  // from the module, and only with AUX HIGH (PLAN §3). AUX HIGH again after a
  // write also means the module finished sending it.
  if (handingOver()) return false;
  if (txPending_) return false;
  if (rxLen_ > 0 || Serial1.available()) return false;
  return digitalRead(kPinAux) == HIGH;
}

bool E220::transmit(const uint8_t* data, size_t n) {
  if (n == 0 || n > profile_.maxFrame) return false;
  if (digitalRead(kPinAux) == LOW) return false;  // AUX HIGH before every write
  if (Serial1.availableForWrite() < static_cast<int>(n)) return false;
  Serial1.write(data, n);  // one write per packet
  // ~1.04 ms per byte at 9600 8N1; AUX goes LOW once the module has it.
  handoff_ = true;
  handoffAt_ = millis();
  handoffMs_ = (n * 1042) / 1000 + 5;
  txPending_ = true;
  txStartMs_ = millis();
  txExpectMs_ = 2 * (profile_.handoffMs(n) + profile_.airtimeMs(n)) + 200;
  txFailed_ = false;
  auxWasLow_ = false;
  return true;
}

bool E220::poll(uint8_t* out, size_t& n, int8_t& rssi) {
  trackAux();
  while (Serial1.available()) {
    const uint8_t c = Serial1.read();
    if (rxLen_ < sizeof(rx_)) {
      rx_[rxLen_++] = c;
    } else {
      rxOverflow_ = true;  // longer than any valid frame: noise or two packets
    }
    lastByteAt_ = millis();
  }
  if (rxLen_ == 0 || millis() - lastByteAt_ < kRxGapMs) return false;
  const bool bad = rxOverflow_ || rxLen_ < 2;
  if (rxOverflow_) overflows_++;
  // Last byte = RSSI appended by the E220 (REG3 bit 7): dBm = -(256 - value).
  const int dbm = -(256 - static_cast<int>(rx_[rxLen_ - 1]));
  rssi = static_cast<int8_t>(dbm < -128 ? -128 : dbm);
  n = rxLen_ - 1;
  if (!bad) memcpy(out, rx_, n);
  rxLen_ = 0;
  rxOverflow_ = false;
  return !bad;
}
