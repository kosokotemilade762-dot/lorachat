// RAK3172 P2P driver — STUB, not wired in (see radio_rak3172.h). Untested on hardware.
#include "radio_rak3172.h"

namespace {
int hexNibble(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}
}  // namespace

bool RAK3172::command(const char* cmd, uint32_t timeoutMs) {
  port_.print(cmd);
  port_.print("\r\n");
  const uint32_t start = millis();
  while (millis() - start < timeoutMs) {
    if (readLine(timeoutMs - (millis() - start))) {
      if (strcmp(line_, "OK") == 0) return true;
      if (strncmp(line_, "AT_", 3) == 0) return false;  // AT_ERROR, AT_PARAM_ERROR, ...
    }
  }
  return false;
}

bool RAK3172::readLine(uint32_t timeoutMs) {
  const uint32_t start = millis();
  while (millis() - start <= timeoutMs) {
    while (port_.available()) {
      const char c = static_cast<char>(port_.read());
      if (c == '\r') continue;
      if (c == '\n') {
        line_[lineLen_] = '\0';
        const bool got = lineLen_ > 0;
        lineLen_ = 0;
        if (got) return true;
        continue;
      }
      if (lineLen_ < sizeof(line_) - 1) line_[lineLen_++] = c;
    }
    if (timeoutMs == 0) return false;
  }
  return false;
}

bool RAK3172::begin(Stream& log, int rxPin, int txPin) {
  port_.begin(115200, SERIAL_8N1, rxPin, txPin);
  delay(100);
  // P2P mode, then freq:SF:BW(0 = 125 kHz):CR(0 = 4/5):preamble:power, then
  // receive continuously (65533). TODO(owner hardware): confirm against RUI3 docs.
  char p2p[48];
  snprintf(p2p, sizeof(p2p), "AT+P2P=915125000:%u:125:0:%u:22", profile_.loraSf,
           profile_.loraPreamble);
  const bool ok = command("AT+NWM=0", 2000) && command(p2p) && command("AT+PRECV=65533");
  log.println(ok ? "RAK3172 P2P ready (stub driver)" : "RAK3172 did not answer (stub driver)");
  return ok;
}

bool RAK3172::ready() {
  // Free again after "+EVT:TXP2P DONE" (seen in poll) or a safety timeout.
  if (busy_ && millis() - busySince_ > 2 * profile_.airtimeMs(profile_.maxFrame) + 500) {
    busy_ = false;
    command("AT+PRECV=65533");
  }
  return !busy_;
}

bool RAK3172::transmit(const uint8_t* data, size_t n) {
  if (busy_ || n == 0 || n > profile_.maxFrame) return false;
  // Stop receiving, then send the frame as hex.
  if (!command("AT+PRECV=0")) return false;
  port_.print("AT+PSEND=");
  for (size_t i = 0; i < n; i++) port_.printf("%02X", data[i]);
  port_.print("\r\n");
  busy_ = true;
  busySince_ = millis();
  return true;
}

bool RAK3172::poll(uint8_t* out, size_t& n, int8_t& rssi) {
  if (!readLine(0)) return false;
  if (strncmp(line_, "+EVT:TXP2P", 10) == 0) {  // our send finished
    busy_ = false;
    command("AT+PRECV=65533");
    return false;
  }
  // +EVT:RXP2P:<rssi>:<snr>:<hex payload>
  if (strncmp(line_, "+EVT:RXP2P:", 11) != 0) return false;
  char* p = line_ + 11;
  const long r = strtol(p, &p, 10);
  if (*p != ':') return false;
  strtol(p + 1, &p, 10);  // SNR, unused for now
  if (*p != ':') return false;
  p++;
  size_t len = 0;
  while (p[0] != '\0' && p[1] != '\0' && len < mesh::kMaxFrame) {
    const int hi = hexNibble(p[0]), lo = hexNibble(p[1]);
    if (hi < 0 || lo < 0) return false;
    out[len++] = static_cast<uint8_t>((hi << 4) | lo);
    p += 2;
  }
  n = len;
  rssi = static_cast<int8_t>(r < -128 ? -128 : (r > 127 ? 127 : r));
  return len > 0;
}
