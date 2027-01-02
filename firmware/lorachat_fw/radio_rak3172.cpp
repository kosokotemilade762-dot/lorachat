// RAK3172 P2P driver (RUI3 AT firmware). See radio_rak3172.h for the commands.
// Every line we rely on is from RAKwireless' RUI3 AT Command Manual; the points
// the manual leaves open are marked "check on hardware" (docs/PHASE_RAK.md).
#include "radio_rak3172.h"

#include <Preferences.h>

#include "board_pins.h"

namespace {

const char* kPrefsNs = "radio";
const char* kPrefsPreset = "rak_preset";
const char* kPrefsPower = "rak_power";

// Fixed channel, same as the E220 boards' CH 65 (no hopping).
const uint32_t kFrequencyHz = 915125000;
// RUI3: 65533 = receive continuously but still accept AT+PSEND, back to
// receive after each transmission.
const char* kRxContinuous = "AT+PRECV=65533";

int hexNibble(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

}  // namespace

bool RAK3172::readLine(uint32_t timeoutMs) {
  const uint32_t start = millis();
  do {
    while (port_.available()) {
      const char c = static_cast<char>(port_.read());
      if (c == '\r') continue;
      if (c == '\n') {
        line_[lineLen_] = '\0';
        const bool got = lineLen_ > 0 && !lineOverflow_;
        if (lineOverflow_) overflows_++;
        lineLen_ = 0;
        lineOverflow_ = false;
        if (got) return true;
        continue;
      }
      if (lineLen_ < sizeof(line_) - 1) {
        line_[lineLen_++] = c;
      } else {
        lineOverflow_ = true;  // a line longer than any valid packet: drop it
      }
    }
    if (timeoutMs == 0) return false;
    delay(1);
  } while (millis() - start < timeoutMs);
  return false;
}

bool RAK3172::handleEvent() {
  if (strncmp(line_, "+EVT:", 5) != 0) return false;
  if (strncmp(line_, "+EVT:TXP2P", 10) == 0) {  // "+EVT:TXP2P DONE": our send finished
    const bool done = strstr(line_, "DONE") != nullptr;
    if (busy_) txFailed_ = !done;
    if (done) reportsDone_ = true;
    if (busy_ && done) {
      const uint32_t took = millis() - busySince_;
      timing_.count++;
      timing_.lastWriteMs = took;
      timing_.sumWriteMs += took;
      if (took > timing_.maxWriteMs) timing_.maxWriteMs = took;
    }
    busy_ = false;
    return true;
  }
  // "+EVT:RXP2P:<rssi>:<snr>:<hex payload>". Other RXP2P lines (e.g.
  // "+EVT:RXP2P RECEIVE TIMEOUT") have no ':' after RXP2P and are ignored.
  if (strncmp(line_, "+EVT:RXP2P:", 11) != 0) return true;
  char* p = line_ + 11;
  const long rssi = strtol(p, &p, 10);
  if (*p != ':') return true;
  strtol(p + 1, &p, 10);  // SNR: not used
  if (*p != ':') return true;
  p++;
  const size_t hexLen = strlen(p);
  if (hexLen == 0 || hexLen % 2 != 0) return true;
  if (hexLen / 2 > mesh::kMaxFrame) {  // longer than any LoRaChat frame: not ours
    overflows_++;
    return true;
  }
  for (size_t i = 0; i < hexLen; i++) {
    if (hexNibble(p[i]) < 0) return true;  // garbled line: must not push out a good one
  }
  if (rxCount_ == kRxSlots) {  // the loop isn't keeping up: drop the oldest
    rxHead_ = (rxHead_ + 1) % kRxSlots;
    rxCount_--;
    overflows_++;
  }
  RxSlot& slot = rx_[(rxHead_ + rxCount_) % kRxSlots];
  size_t n = 0;
  for (size_t i = 0; i < hexLen; i += 2) {
    const int hi = hexNibble(p[i]), lo = hexNibble(p[i + 1]);
    slot.data[n++] = static_cast<uint8_t>((hi << 4) | lo);
  }
  slot.n = n;
  slot.rssi = static_cast<int8_t>(rssi < -128 ? -128 : (rssi > 127 ? 127 : rssi));
  rxCount_++;
  return true;
}

bool RAK3172::command(const char* cmd, uint32_t timeoutMs) {
  port_.print(cmd);
  port_.print("\r\n");
  const uint32_t start = millis();
  for (;;) {
    // One clock reading: two could make the rest of the time negative (huge).
    const uint32_t gone = millis() - start;
    if (gone >= timeoutMs) return false;
    if (!readLine(timeoutMs - gone)) continue;
    if (handleEvent()) continue;
    if (strcmp(line_, "OK") == 0) return true;
    // AT_ERROR, AT_PARAM_ERROR, AT_BUSY_ERROR, AT_TEST_PARAM_OVERFLOW, ...
    if (strncmp(line_, "AT_", 3) == 0) return false;
    // Anything else is an echo or a query answer; queryP2pMode reads it.
  }
}

bool RAK3172::waitBanner(uint32_t timeoutMs) {
  // After a reset RUI3 prints "RAKwireless RAK3172", a version and
  // "Current Work Mode: LoRa P2P." (or LoRaWAN).
  const uint32_t start = millis();
  bool seen = false;
  while (millis() - start < timeoutMs) {
    if (!readLine(50)) {
      if (seen) return true;  // banner finished
      continue;
    }
    if (strstr(line_, "RAKwireless") || strstr(line_, "Current Work Mode")) seen = true;
  }
  return seen;
}

bool RAK3172::queryP2pMode() {
  // "AT+NWM=?" answers "AT+NWM=<mode>" (or just the value) then OK.
  // Check on hardware: the exact form of the answer line.
  port_.print("AT+NWM=?\r\n");
  const uint32_t start = millis();
  bool p2p = false;
  while (millis() - start < 1000) {
    if (!readLine(50)) continue;
    if (handleEvent()) continue;
    if (strcmp(line_, "OK") == 0) return p2p;
    if (strncmp(line_, "AT_", 3) == 0) return false;
    const size_t len = strlen(line_);
    if (len > 0 && line_[len - 1] == '0' && (len == 1 || line_[len - 2] == '=')) p2p = true;
  }
  return false;
}

bool RAK3172::applySettings() {
  char cmd[40];
  bool ok = command("AT+PRECV=0");  // leave receive so the settings are accepted
  snprintf(cmd, sizeof(cmd), "AT+PFREQ=%lu", (unsigned long)kFrequencyHz);
  ok = command(cmd) && ok;
  snprintf(cmd, sizeof(cmd), "AT+PSF=%u", profile_.loraSf);
  ok = command(cmd) && ok;
  snprintf(cmd, sizeof(cmd), "AT+PBW=%u", mesh::rakBandwidthIndex(profile_.loraBwHz));
  ok = command(cmd) && ok;
  snprintf(cmd, sizeof(cmd), "AT+PCR=%u", profile_.loraCr - 1);  // index 0 = 4/5
  ok = command(cmd) && ok;
  snprintf(cmd, sizeof(cmd), "AT+PPL=%u", profile_.loraPreamble);
  ok = command(cmd) && ok;
  snprintf(cmd, sizeof(cmd), "AT+PTP=%d", txPower_);
  ok = command(cmd) && ok;
  // Channel activity detection: PSEND waits until nobody else is transmitting
  // (RUI3 manual, AT+CAD; our listen-before-talk, DECISIONS #72). Not fatal if
  // an older RUI3 lacks it.
  cadOn_ = command("AT+CAD=1");
  ok = command(kRxContinuous) && ok;
  return ok;
}

bool RAK3172::begin(Stream& log) {
  Preferences prefs;
  prefs.begin(kPrefsNs, true);
  const uint8_t preset = prefs.getUChar(kPrefsPreset, mesh::kRakPresetDefault);
  const int8_t power = prefs.getChar(kPrefsPower, mesh::kRakTxPowerDefault);
  prefs.end();
  profile_ = mesh::rak3172Profile(preset);
  txPower_ = (power >= mesh::kRakTxPowerMin && power <= mesh::kRakTxPowerMax)
                 ? power
                 : mesh::kRakTxPowerDefault;

  port_.setRxBufferSize(1024);  // a 200-byte packet is ~430 characters of hex
  port_.begin(LORA_UART_BAUD, SERIAL_8N1, PIN_LORA_RX, PIN_LORA_TX);

  // Hardware reset: NRST LOW for LORA_RST_PULSE_MS, then let the module's own
  // pull-up bring it back (we stop driving the pin).
  pinMode(PIN_LORA_RST, OUTPUT);
  digitalWrite(PIN_LORA_RST, LOW);
  delay(LORA_RST_PULSE_MS);
  pinMode(PIN_LORA_RST, INPUT);
  const bool banner = waitBanner(3000);
  if (!banner) log.println("[RAK]  no boot banner after reset; trying AT anyway");

  if (!command("AT", 1000)) {
    log.println("[RAK]  module did not answer AT (check wiring/baud)");
    configOk_ = false;
    return false;
  }
  if (!queryP2pMode()) {
    log.println("[RAK]  switching to LoRa P2P (AT+NWM=0, the module restarts)");
    command("AT+NWM=0", 2000);
    waitBanner(5000);
  }
  configOk_ = applySettings();
  const uint16_t r = mesh::airRateTenthsKbps(mesh::RadioKind::Rak3172, profile_.airRateCode);
  log.printf("[RAK]  P2P %s: %.3f MHz SF%u BW%lu kHz %d dBm (~%u.%u kbps), CAD %s\n",
             configOk_ ? "ready" : "CONFIG FAILED", kFrequencyHz / 1e6, profile_.loraSf,
             (unsigned long)(profile_.loraBwHz / 1000), txPower_, r / 10, r % 10,
             cadOn_ ? "on" : "NOT SUPPORTED");
  return configOk_;
}

bool RAK3172::ready() {
  // Free again after "+EVT:TXP2P DONE" (handled in poll) or a safety timeout
  // in case the event was lost.
  if (busy_ && millis() - busySince_ > 2 * profile_.airtimeMs(profile_.maxFrame) + 500) {
    busy_ = false;
    // A module that has said "DONE" before and now doesn't: it didn't send.
    // One that never says it can't be judged by that.
    txFailed_ = reportsDone_;
    configOk_ = command(kRxContinuous);
  }
  return !busy_ && configOk_;
}

mesh::TxState RAK3172::txState() {
  if (!ready() && busy_) return mesh::TxState::Pending;
  return txFailed_ ? mesh::TxState::Failed : mesh::TxState::Done;
}

// Settings are refused while a packet is going out: let it finish first.
void RAK3172::waitSent() {
  while (busy_ && !ready()) {
    if (readLine(20)) handleEvent();
  }
}

bool RAK3172::transmit(const uint8_t* data, size_t n) {
  if (busy_ || !configOk_ || n == 0 || n > profile_.maxFrame) return false;
  // With PRECV=65533 the module accepts PSEND while receiving and goes back to
  // receive afterwards (RUI3 manual, AT+PRECV).
  static char cmd[10 + 2 * mesh::kMaxFrame + 1];
  size_t k = snprintf(cmd, sizeof(cmd), "AT+PSEND=");
  static const char kHex[] = "0123456789ABCDEF";
  for (size_t i = 0; i < n; i++) {
    cmd[k++] = kHex[data[i] >> 4];
    cmd[k++] = kHex[data[i] & 0x0F];
  }
  cmd[k] = '\0';
  // With CAD on, the module may wait for a clear channel before it sends, and
  // the manual doesn't say whether "OK" comes before or after
  // "+EVT:TXP2P DONE": mark busy first so a DONE seen inside command() counts.
  busySince_ = millis();
  busy_ = true;
  txFailed_ = false;
  if (!command(cmd, 1000)) {  // AT_BUSY_ERROR etc.
    busy_ = false;
    return false;
  }
  return true;
}

bool RAK3172::setAirRate(uint8_t code) {
  if (code > mesh::kAirRate19k2) return false;
  waitSent();
  const mesh::RadioProfile old = profile_;
  profile_ = mesh::rak3172Profile(code);
  configOk_ = applySettings();
  if (!configOk_) {
    profile_ = old;
    configOk_ = applySettings();
    Serial.println(configOk_ ? "[RAK]  could not switch preset; old settings kept"
                             : "[RAK]  could not switch preset, and the radio is off");
    return false;
  }
  Preferences prefs;
  prefs.begin(kPrefsNs, false);
  prefs.putUChar(kPrefsPreset, code);
  prefs.end();
  const uint16_t r = mesh::airRateTenthsKbps(mesh::RadioKind::Rak3172, code);
  Serial.printf("[RAK]  now SF%u BW%lu kHz (~%u.%u kbps, saved)\n", profile_.loraSf,
                (unsigned long)(profile_.loraBwHz / 1000), r / 10, r % 10);
  return true;
}

bool RAK3172::setTxPower(int8_t dbm) {
  if (dbm < mesh::kRakTxPowerMin || dbm > mesh::kRakTxPowerMax) return false;
  char cmd[16];
  snprintf(cmd, sizeof(cmd), "AT+PTP=%d", dbm);
  waitSent();
  // Settings are only accepted outside receive: stop, set, receive again.
  bool ok = command("AT+PRECV=0");
  ok = command(cmd) && ok;
  if (ok) txPower_ = dbm;  // the module has it, whatever comes next
  configOk_ = command(kRxContinuous);
  if (!ok || !configOk_) return false;
  Preferences prefs;
  prefs.begin(kPrefsNs, false);
  prefs.putChar(kPrefsPower, dbm);
  prefs.end();
  Serial.printf("[RAK]  TX power now %d dBm (saved)\n", dbm);
  return true;
}

bool RAK3172::poll(uint8_t* out, size_t& n, int8_t& rssi) {
  while (readLine(0)) handleEvent();  // replies outside a command are ignored
  // A module that lost its settings (or never got them) can't hear anyone: try
  // again now and then, with a short question first so a dead one costs little.
  if (!configOk_ && !busy_ && millis() - retriedAt_ >= kRetryMs) {
    if (command("AT", 200)) {
      configOk_ = applySettings();
      Serial.println(configOk_ ? "[RAK]  radio is back" : "[RAK]  radio still not ready");
    }
    retriedAt_ = millis();
  }
  if (rxCount_ == 0) return false;
  const RxSlot& slot = rx_[rxHead_];
  memcpy(out, slot.data, slot.n);
  n = slot.n;
  rssi = slot.rssi;
  rxHead_ = (rxHead_ + 1) % kRxSlots;
  rxCount_--;
  return true;
}
