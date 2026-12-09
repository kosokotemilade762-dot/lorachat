#include "e220.h"

#if defined(LORACHAT_RADIO_E220)

namespace {
const uint8_t kConfigCmd[9] = {0xC0, 0x00, 0x06, 0x00, 0x00, 0x62, 0x00, 0x41, 0x93};
const uint8_t kReadCmd[3] = {0xC1, 0x00, 0x06};
// End of a received packet: no byte for ~19 byte-times at 9600 baud (as in Phase 0).
const uint32_t kRxGapMs = 20;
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

bool E220::begin(Stream& log) {
  pinMode(kPinAux, INPUT);
  pinMode(kPinM0, OUTPUT);
  pinMode(kPinM1, OUTPUT);
  // Buffers big enough for a whole 200-byte frame, so write() never blocks the loop.
  Serial1.setRxBufferSize(512);
  Serial1.setTxBufferSize(256);
  Serial1.begin(9600, SERIAL_8N1, kPinRx, kPinTx);

  setMode(true, true);  // config mode
  while (Serial1.available()) Serial1.read();
  Serial1.write(kConfigCmd, sizeof(kConfigCmd));
  uint8_t resp[9];
  readBytes(resp, sizeof(resp), 500);
  waitAux(1000);
  while (Serial1.available()) Serial1.read();
  Serial1.write(kReadCmd, sizeof(kReadCmd));
  const size_t n = readBytes(resp, sizeof(resp), 500);
  configOk_ = n == 9 && resp[0] == 0xC1 && memcmp(resp + 3, kConfigCmd + 3, 6) == 0;
  log.print("E220 config read-back:");
  for (size_t i = 0; i < n; i++) log.printf(" %02X", resp[i]);
  log.println(configOk_ ? " (OK)" : " (MISMATCH - check wiring, see docs/PHASE0.md)");

  setMode(false, false);  // normal (transparent) mode
  while (Serial1.available()) Serial1.read();
  rxLen_ = 0;
  return configOk_;
}

bool E220::ready() {
  // Not while our last frame is still going into the module, not mid-packet
  // from the module, and only with AUX HIGH (PLAN §3).
  if (static_cast<int32_t>(millis() - busyUntil_) < 0) return false;
  if (rxLen_ > 0 || Serial1.available()) return false;
  return digitalRead(kPinAux) == HIGH;
}

bool E220::transmit(const uint8_t* data, size_t n) {
  if (n == 0 || n > mesh::kMaxFrame) return false;
  if (Serial1.availableForWrite() < static_cast<int>(n)) return false;
  Serial1.write(data, n);
  // ~1.04 ms per byte at 9600 8N1; AUX goes LOW once the module has it.
  busyUntil_ = millis() + (n * 1042) / 1000 + 5;
  return true;
}

bool E220::poll(uint8_t* out, size_t& n, int8_t& rssi) {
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

#endif  // LORACHAT_RADIO_E220
