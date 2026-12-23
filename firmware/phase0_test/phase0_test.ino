// LoRaChat Phase 0 — hardware bring-up test.
// Flash the same sketch to two boards. Each board:
//   1. puts the E220 into config mode, writes the fixed config, reads it back
//   2. switches to normal (transparent) mode
//   3. sends "PING <nodeid> #<n>" every ~5 s
//   4. prints everything it receives as hex + text + RSSI
// Board: ESP32-C3 SuperMini, FQBN esp32:esp32:esp32c3:CDCOnBoot=cdc, 115200 baud monitor.

#include <Arduino.h>

static const int PIN_E220_TX = 4;   // C3 TX -> E220 RXD
static const int PIN_E220_RX = 5;   // C3 RX <- E220 TXD
static const int PIN_AUX = 3;       // HIGH = ready
static const int PIN_M0 = 6;
static const int PIN_M1 = 7;

static const uint8_t CONFIG_CMD[9] = {0xC0, 0x00, 0x06, 0x00, 0x00, 0x62, 0x00, 0x41, 0x93};
static const uint8_t READ_CMD[3] = {0xC1, 0x00, 0x06};
static const uint32_t PING_INTERVAL_MS = 5000;
static const uint32_t RX_IDLE_GAP_MS = 20;  // ~19 byte-times at 9600 baud: end of a packet

static uint16_t nodeId = 0;
static uint32_t pingCount = 0;
static uint32_t nextPingAt = 0;

uint16_t readNodeId() {
  // getEfuseMac() packs the 6 MAC bytes little-endian: mac[0] in bits 0-7 ... mac[5] in bits 40-47.
  uint64_t mac = ESP.getEfuseMac();
  uint8_t b4 = (mac >> 32) & 0xFF;
  uint8_t b5 = (mac >> 40) & 0xFF;
  return (uint16_t(b4) << 8) | b5;
}

void printMac() {
  uint64_t mac = ESP.getEfuseMac();
  for (int i = 0; i < 6; i++) {
    Serial.printf("%02X%s", (unsigned)((mac >> (8 * i)) & 0xFF), i < 5 ? ":" : "");
  }
}

bool waitAux(uint32_t timeoutMs) {
  uint32_t start = millis();
  while (digitalRead(PIN_AUX) == LOW) {
    if (millis() - start > timeoutMs) return false;
    delay(1);
  }
  delay(2);  // datasheet: allow ~2 ms after AUX rises
  return true;
}

void setMode(bool m0, bool m1) {
  if (!waitAux(1000)) Serial.println("WARN: AUX stuck LOW before mode change");
  digitalWrite(PIN_M0, m0 ? HIGH : LOW);
  digitalWrite(PIN_M1, m1 ? HIGH : LOW);
  delay(10);
  if (!waitAux(1000)) Serial.println("WARN: AUX stuck LOW after mode change");
}

void drainRx() {
  while (Serial1.available()) Serial1.read();
}

// Reads up to n bytes, giving up after timeoutMs. Returns bytes read.
size_t readBytes(uint8_t* buf, size_t n, uint32_t timeoutMs) {
  size_t got = 0;
  uint32_t start = millis();
  while (got < n && millis() - start < timeoutMs) {
    if (Serial1.available()) buf[got++] = Serial1.read();
  }
  return got;
}

void printHex(const uint8_t* b, size_t n) {
  for (size_t i = 0; i < n; i++) Serial.printf("%02X ", b[i]);
}

bool configureE220() {
  Serial.println("Entering config mode (M0=1, M1=1)...");
  setMode(true, true);
  drainRx();

  Serial1.write(CONFIG_CMD, sizeof(CONFIG_CMD));
  uint8_t resp[9];
  size_t n = readBytes(resp, sizeof(resp), 500);
  Serial.print("Write response: ");
  printHex(resp, n);
  Serial.println(n == 9 && resp[0] == 0xC1 ? "(OK)" : "(UNEXPECTED)");
  waitAux(1000);

  drainRx();
  Serial1.write(READ_CMD, sizeof(READ_CMD));
  n = readBytes(resp, sizeof(resp), 500);
  Serial.print("Read-back:      ");
  printHex(resp, n);
  bool ok = n == 9 && resp[0] == 0xC1 && memcmp(resp + 3, CONFIG_CMD + 3, 6) == 0;
  Serial.println(ok ? "(MATCHES CONFIG)" : "(MISMATCH!)");

  Serial.println("Entering normal mode (M0=0, M1=0)...");
  setMode(false, false);
  drainRx();
  return ok;
}

void sendPing() {
  if (!waitAux(1000)) {
    Serial.println("WARN: AUX LOW, skipping ping");
    return;
  }
  char msg[40];
  int len = snprintf(msg, sizeof(msg), "PING %04X #%lu", nodeId, (unsigned long)++pingCount);
  Serial1.write((const uint8_t*)msg, len);
  Serial.printf("[TX] %s\n", msg);
}

void pollRx() {
  static uint8_t buf[256];
  static size_t len = 0;
  static uint32_t lastByteAt = 0;

  while (Serial1.available()) {
    uint8_t c = Serial1.read();
    if (len < sizeof(buf)) buf[len++] = c;
    lastByteAt = millis();
  }
  if (len > 0 && millis() - lastByteAt > RX_IDLE_GAP_MS) {
    // Last byte is the RSSI byte appended by the E220 (REG3 bit 7 = 1).
    size_t dataLen = len - 1;
    int rssiDbm = -(256 - (int)buf[len - 1]);
    Serial.printf("[RX] %u bytes, RSSI %d dBm\n     hex: ", (unsigned)dataLen, rssiDbm);
    printHex(buf, dataLen);
    Serial.print("\n     txt: ");
    for (size_t i = 0; i < dataLen; i++) Serial.print(isprint(buf[i]) ? (char)buf[i] : '.');
    Serial.println();
    len = 0;
  }
}

void setup() {
  Serial.begin(115200);
  uint32_t t = millis();
  while (!Serial && millis() - t < 3000) delay(10);  // give USB CDC time to attach
  delay(500);

  pinMode(PIN_AUX, INPUT);
  pinMode(PIN_M0, OUTPUT);
  pinMode(PIN_M1, OUTPUT);
  Serial1.begin(9600, SERIAL_8N1, PIN_E220_RX, PIN_E220_TX);

  nodeId = readNodeId();
  Serial.println("\n=== LoRaChat Phase 0 test ===");
  Serial.print("MAC: ");
  printMac();
  Serial.printf("\nNode ID: %04X\n", nodeId);
  Serial.printf("AUX at boot: %s\n", digitalRead(PIN_AUX) ? "HIGH" : "LOW");

  bool ok = configureE220();
  Serial.println(ok ? "CONFIG OK" : "CONFIG FAILED — check wiring, see docs/PHASE0.md");

  randomSeed(esp_random());
  nextPingAt = millis() + random(1000, PING_INTERVAL_MS);
}

void loop() {
  pollRx();
  if ((int32_t)(millis() - nextPingAt) >= 0) {
    sendPing();
    nextPingAt = millis() + PING_INTERVAL_MS + random(0, 1000);  // jitter avoids lock-step collisions
  }
}
