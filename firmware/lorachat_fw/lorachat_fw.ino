// LoRaChat node firmware.
// Radio: RAK3172 (board v2, board_pins.h) by default; build with -DLORACHAT_E220 for
// the first E220 boards (DECISIONS #71). Both are a mesh::Radio, so the rest is shared.
// mesh_core relay + BLE link to the phone + USB serial console.
// Arduino-specific code lives here; portable logic lives in src/mesh_core (no Arduino calls).
// Console (115200 baud, newline): help, info, stats, ble, peers, send <text>, ping [id], ttl <n>,
// log on|off, rate <code>, power <dBm>, bench ... (air-rate bench test: docs/BENCH_IMAGES.md)

#include <Arduino.h>
#include <Preferences.h>

#include "battery.h"
#include "board_pins.h"
#include "ble_phone.h"
#if defined(LORACHAT_E220)
#include "radio_e220.h"
using RadioImpl = E220;
#define RADIO_NAME "E220"
#else
#include "radio_rak3172.h"
using RadioImpl = RAK3172;
#define RADIO_NAME "RAK3172"
#endif
#include "src/mesh_core/mesh_node.h"
#include "src/mesh_core/node_id.h"
#include "src/mesh_core/version.h"

namespace {

class EspRng : public mesh::Rng {
 public:
  uint32_t next() override { return esp_random(); }
};

const char* typeName(uint8_t t) {
  switch (t) {
    case 1: return "ANNOUNCE";
    case 2: return "ROOM_MSG";
    case 3: return "DM";
    case 4: return "DM_ACK";
    case 5: return "PING";
    case 6: return "IMG_OFFR";
    case 7: return "IMG_CHNK";
    case 8: return "IMG_REQ";
    case 9: return "ROOM_ACK";
    case mesh::kTypeDebug: return "DEBUG";
    default: return "TYPE?";
  }
}

bool logFrames = true;

// ---------------------------------------------------------------- bench test
// Board A: "bench tx 100 200" sends 100 frames of 200 bytes as fast as the radio
// allows. Board B: "bench rx" before, "bench report" after. Bench frames are
// DEBUG frames with ttl 0 addressed to the sender itself, so nobody relays them
// or passes them to a phone. Payload: "BENCH" seq(2) total(2) filler.
const uint8_t kBenchMagic[5] = {'B', 'E', 'N', 'C', 'H'};
const uint16_t kBenchMaxSeq = 1000;
struct BenchTx {
  bool active = false;
  uint16_t total = 0, sent = 0;
  uint8_t frameLen = 200;
  uint32_t gapMs = 0, startMs = 0, lastSentMs = 0;
} benchTx;
struct BenchRx {
  uint16_t total = 0;       // as announced by the sender
  uint16_t count = 0;       // frames received (incl. duplicates)
  uint16_t unique = 0;
  int32_t rssiSum = 0;
  int8_t rssiMin = 0, rssiMax = -128;
  uint32_t firstMs = 0, lastMs = 0;
  uint8_t frameLen = 0;
  bool seen[kBenchMaxSeq] = {};
} benchRx;

bool isBench(const mesh::Frame& f) {
  return f.type == mesh::kTypeDebug && f.len >= 9 && memcmp(f.payload, kBenchMagic, 5) == 0;
}

void benchHeard(const mesh::Frame& f, int8_t rssi, uint32_t nowMs) {
  const uint16_t seq = (f.payload[5] << 8) | f.payload[6];
  benchRx.total = (f.payload[7] << 8) | f.payload[8];
  if (benchRx.count == 0) {
    benchRx.firstMs = nowMs;
    benchRx.rssiMin = rssi;
  }
  benchRx.count++;
  benchRx.lastMs = nowMs;
  benchRx.frameLen = f.len + mesh::kFrameOverhead;
  benchRx.rssiSum += rssi;
  if (rssi < benchRx.rssiMin) benchRx.rssiMin = rssi;
  if (rssi > benchRx.rssiMax) benchRx.rssiMax = rssi;
  if (seq < kBenchMaxSeq && !benchRx.seen[seq]) {
    benchRx.seen[seq] = true;
    benchRx.unique++;
  }
}
uint32_t lastPingId = 0;
uint32_t lastPingAt = 0;

// Prints frames as the node hears and sends them, and answers to our pings.
class ConsoleObserver : public mesh::MeshObserver {
 public:
  void onHeard(const mesh::Frame& f, int8_t rssi, uint32_t nowMs) override {
    if (isBench(f)) {
      benchHeard(f, rssi, nowMs);
      return;
    }
    char src[5], dst[5];
    mesh::formatNodeId(f.src, src);
    mesh::formatNodeId(f.dst, dst);
    if (f.type == 5 && f.len == 4) {
      const uint32_t answered = (uint32_t(f.payload[0]) << 24) | (uint32_t(f.payload[1]) << 16) |
                                (uint32_t(f.payload[2]) << 8) | f.payload[3];
      if (answered == lastPingId) {
        Serial.printf("[PONG] from %s  %d dBm  round trip %lu ms\n", src, rssi,
                      (unsigned long)(nowMs - lastPingAt));
        return;
      }
    }
    if (f.type == mesh::kTypeDebug) {
      Serial.printf("[MSG]  %s: %.*s  (%d dBm, ttl %u)\n", src, f.len, (const char*)f.payload,
                    rssi, f.ttl);
      return;
    }
    if (logFrames) {
      Serial.printf("[RX]   %-8s %s -> %s  id %08lX  ttl %u  %u B  %d dBm\n", typeName(f.type), src,
                    dst, (unsigned long)f.msgId, f.ttl, f.len, rssi);
    }
  }
  void onTransmit(const mesh::Frame& f, bool relay, uint32_t) override {
    if (!logFrames) return;
    char src[5], dst[5];
    mesh::formatNodeId(f.src, src);
    mesh::formatNodeId(f.dst, dst);
    Serial.printf("[TX]   %-8s %s -> %s  id %08lX  ttl %u  %u B%s\n", typeName(f.type), src, dst,
                  (unsigned long)f.msgId, f.ttl, f.len, relay ? "  (relay)" : "");
  }
  void onNameChanged(const char* name) override;  // below: needs `phone`
};

#if defined(LORACHAT_E220)
RadioImpl radio;
#else
RadioImpl radio(Serial1);
#endif
BlePhone phone;
EspRng rng;
ConsoleObserver observer;
mesh::MeshNode* node = nullptr;
uint16_t nodeId = 0;

const char* kNamePrefs = "board";
const char* kNameKey = "name";

void ConsoleObserver::onNameChanged(const char* name) {
  Preferences prefs;
  prefs.begin(kNamePrefs, false);
  prefs.putString(kNameKey, name);
  prefs.end();
  phone.setBoardName(name);
  Serial.printf("[NAME] phones now see this board as \"%s\"\n", phone.advertisedName());
}

uint16_t readNodeId() {
  // getEfuseMac() packs MAC bytes little-endian: mac[0] in bits 0-7 ... mac[5] in bits 40-47.
  uint64_t raw = ESP.getEfuseMac();
  uint8_t mac[6];
  for (int i = 0; i < 6; i++) mac[i] = (raw >> (8 * i)) & 0xFF;
  return mesh::nodeIdFromMac(mac);
}

void printHelp() {
  Serial.println(
      "Commands:\n"
      "  info            node id, firmware, ttl, radio config\n"
      "  stats           mesh counters\n"
      "  ble             phone connection, MTU, dropped notifications\n"
      "  pair            let one more phone pair for 2 minutes (or hold BOOT for 3 s)\n"
      "  forget          forget all paired phones; the next one to pair owns the board\n"
      "  lock on|off     off = any phone nearby can use this board (saved)\n"
      "  name [text]     show or set the board's name, up to 20 letters (saved)\n"
      "  name reset      back to LoRaChat-XXXX\n"
      "  peers           phones heard announcing (cached for the app)\n"
      "  send <text>     broadcast a DEBUG text message (all nodes print it)\n"
      "  ping [id]       ping all nodes in range, or one node (hex id, e.g. ping 1A2B)\n"
      "  ttl <1-7>       default hop limit (frames are capped at 4 hops)\n"
      "  log on|off      print every frame heard / sent\n"
#if defined(LORACHAT_E220)
      "  rate <kbps>     air rate 2.4 | 4.8 | 9.6 | 19.2 (ALL boards must match; saved)\n"
#else
      "  rate <0-3>      LoRa preset 0=SF9 1=SF8 2=SF7 (default) 3=SF7/250 (ALL boards must match)\n"
      "  power <5-22>    transmit power in dBm (saved)\n"
#endif
      "  bench tx <n> [bytes] [gap_ms]   send n test frames (default 100 x 200 B)\n"
      "  bench rx        clear the receive counters (run on the other board first)\n"
      "  bench report    print what was received / sent");
}

void printInfo() {
  char id[5];
  mesh::formatNodeId(nodeId, id);
  const uint16_t r = mesh::airRateTenthsKbps(radio.profile().kind, radio.airRateCode());
  Serial.printf("LoRaChat fw %s | protocol v%d | node %s | ttl %u | queue %u | radio %s %s | "
                "air rate %u.%u kbps (code %u, 200 B frame ~%lu ms on air) | %d dBm | uptime %lus\n",
                mesh::kFirmwareVersion, mesh::kProtocolVersion, id, node->defaultTtl(),
                (unsigned)node->queueDepth(), RADIO_NAME, radio.configOk() ? "OK" : "CONFIG FAILED",
                r / 10, r % 10, radio.airRateCode(), (unsigned long)radio.airtimeMs(200),
                radio.txPowerDbm(), (unsigned long)(millis() / 1000));
}

void printStats() {
  const mesh::MeshStats& s = node->stats();
  const unsigned busy = node->channelBusyPermille(millis());
  Serial.printf(
      "heard %lu (bad %lu, duplicate %lu) | delivered %lu | relayed %lu of %lu queued, %lu "
      "suppressed | sent own %lu | dropped %lu, refused %lu | radio errors %lu | uart overflows %lu"
      " | images: over budget %lu, no room %lu, channel busy %lu (busy now %u.%u%%)\n",
      (unsigned long)s.rxFrames, (unsigned long)s.rxBad, (unsigned long)s.rxDuplicate,
      (unsigned long)s.delivered, (unsigned long)s.relayed, (unsigned long)s.relayQueued,
      (unsigned long)s.suppressed, (unsigned long)s.originated, (unsigned long)s.queueDrops,
      (unsigned long)s.queueFull, (unsigned long)s.radioErrors, (unsigned long)radio.overflows(),
      (unsigned long)s.imageBudgetDrops, (unsigned long)s.imageQueueDrops,
      (unsigned long)s.imageBusyDrops, busy / 10, busy % 10);
  const uint16_t mv = readBatteryMv();
  Serial.printf("transmitted %lu frames, %lu.%lu s on air | battery %s%u mV | cpu %lu MHz\n",
                (unsigned long)s.txCount, (unsigned long)(s.txAirMs / 1000),
                (unsigned long)((s.txAirMs % 1000) / 100), mv ? "" : "unknown ", mv,
                (unsigned long)getCpuFrequencyMhz());
}

void printBle() {
  Serial.printf("phone %s | MTU %u | dropped: too big %lu, buffer full %lu, inbox %lu\n",
                phone.connected() ? "connected" : "not connected", phone.mtu(),
                (unsigned long)phone.droppedTooBig(), (unsigned long)phone.droppedFull(),
                (unsigned long)phone.droppedInbox());
  Serial.printf("lock %s | paired phones %d | pairing %s | refused %lu\n",
                phone.locked() ? "on" : "OFF", phone.pairedPhones(),
                phone.pairingOpen(millis()) ? "open" : "closed", (unsigned long)phone.refused());
  const auto& in = node->inbox();
  Serial.printf("board inbox (kept while no phone): %u waiting | kept %lu, handed over %lu, "
                "overflow %lu, expired %lu\n",
                (unsigned)in.size(), (unsigned long)node->stats().inboxKept,
                (unsigned long)node->stats().inboxHanded, (unsigned long)in.dropped(),
                (unsigned long)in.expired());
  const auto& c = node->cache();
  Serial.printf("relay cache (DMs for boards that are away): %u waiting | kept %lu, sent %lu, "
                "confirmed %lu\n",
                (unsigned)c.size(), (unsigned long)c.kept(), (unsigned long)c.sent(),
                (unsigned long)c.confirmed());
}

void printPeers() {
  const uint32_t now = millis();
  int count = 0;
  for (size_t i = 0; i < mesh::MeshNode::kPeerCap; i++) {
    const auto& p = node->peers()[i];
    if (!p.used) continue;
    char id[5];
    mesh::formatNodeId(p.src, id);
    Serial.printf("  node %s  %d dBm  heard %lus ago\n", id, p.rssi,
                  (unsigned long)((now - p.heardMs) / 1000));
    count++;
  }
  if (count == 0) Serial.println("  (none yet: phones announce when they connect)");
}

void benchReport() {
  if (benchRx.count > 0) {
    const uint32_t span = benchRx.lastMs - benchRx.firstMs;
    const float loss =
        benchRx.total > 0 ? 100.0f * (benchRx.total - benchRx.unique) / benchRx.total : 0;
    Serial.printf(
        "[BENCH RX] received %u of %u (%u duplicates), loss %.1f%% | %u-byte frames | "
        "RSSI avg %ld, min %d, max %d dBm | first to last %lu ms, %.0f ms per frame\n",
        benchRx.unique, benchRx.total, benchRx.count - benchRx.unique, loss, benchRx.frameLen,
        (long)(benchRx.rssiSum / benchRx.count), benchRx.rssiMin, benchRx.rssiMax,
        (unsigned long)span, benchRx.unique > 1 ? (float)span / (benchRx.unique - 1) : 0.0f);
  } else {
    Serial.println("[BENCH RX] nothing received (did the other board run 'bench tx'?)");
  }
  const auto& t = radio.txTiming();
  if (t.count > 0) {
    Serial.printf(
        "[BENCH TX] %u frames measured | write to AUX HIGH avg %lu ms, max %lu ms | "
        "AUX LOW avg %lu ms | estimate was %lu ms air + %lu ms UART\n",
        (unsigned)t.count, (unsigned long)(t.sumWriteMs / t.count), (unsigned long)t.maxWriteMs,
        (unsigned long)(t.sumAuxLowMs / t.count), (unsigned long)radio.airtimeMs(benchTx.frameLen),
        (unsigned long)(radio.profile().handoffMs(benchTx.frameLen) - radio.profile().rxGapMs));
  }
}

// Sends the next bench frame when the radio is free (called every loop).
void benchStep(uint32_t now) {
  if (!benchTx.active) return;
  // Both the end and the gap count from when a frame has really gone out.
  if (radio.txState() == mesh::TxState::Pending) {
    benchTx.lastSentMs = now;
    return;
  }
  if (benchTx.sent >= benchTx.total) {
    benchTx.active = false;
    Serial.printf("[BENCH TX] sent %u frames in %lu ms\n", benchTx.total,
                  (unsigned long)(now - benchTx.startMs));
    benchReport();
    return;
  }
  if (benchTx.sent > 0 && now - benchTx.lastSentMs < benchTx.gapMs) return;
  if (!radio.ready()) return;
  mesh::Frame f;
  f.type = mesh::kTypeDebug;
  f.ttl = 0;  // never relayed
  f.src = nodeId;
  f.dst = nodeId;  // addressed to ourselves: other boards don't pass it to a phone
  f.msgId = node->randomMsgId();
  f.len = benchTx.frameLen - mesh::kFrameOverhead;
  memset(f.payload, 0x55, f.len);
  memcpy(f.payload, kBenchMagic, 5);
  f.payload[5] = benchTx.sent >> 8;
  f.payload[6] = benchTx.sent & 0xFF;
  f.payload[7] = benchTx.total >> 8;
  f.payload[8] = benchTx.total & 0xFF;
  uint8_t buf[mesh::kMaxFrame];
  const size_t n = mesh::encodeFrame(f, buf, sizeof(buf));
  if (n > 0 && radio.transmit(buf, n)) {
    benchTx.sent++;
    benchTx.lastSentMs = now;
  }
}

bool parseRate(const String& s, uint8_t& code) {
#if !defined(LORACHAT_E220)
  if (s.length() == 1 && s[0] >= '0' && s[0] <= '3') {
    code = s[0] - '0';
    return true;
  }
  return false;
#endif
  if (s == "2.4") code = mesh::kAirRate2k4;
  else if (s == "4.8") code = mesh::kAirRate4k8;
  else if (s == "9.6") code = mesh::kAirRate9k6;
  else if (s == "19.2") code = mesh::kAirRate19k2;
  else return false;
  return true;
}

void openPairing() {
  phone.openPairing(millis());
  Serial.println("[BLE]  one more phone can pair in the next 2 minutes");
}

// BOOT held for 3 s: whoever holds the board decides who may use it.
void pollButton(uint32_t now) {
  static uint32_t downAt = 0;
  static bool down = false, done = false;
  if (digitalRead(PIN_USER_BUTTON) == HIGH) {
    down = done = false;
  } else if (!down) {
    down = true;
    downAt = now;
  } else if (!done && now - downAt >= 3000) {
    done = true;
    openPairing();
  }
#if !defined(LORACHAT_E220)
  // Blinks while another phone can pair. (E220 boards use this pin for M1.)
  digitalWrite(PIN_STATUS_LED, phone.pairingOpen(now) && (now / 250) % 2 == 0 ? HIGH : LOW);
#endif
}

void handleLine(String line) {
  line.trim();
  if (line.length() == 0) return;
  const uint32_t now = millis();
  if (line == "help") {
    printHelp();
  } else if (line == "info") {
    printInfo();
  } else if (line == "stats") {
    printStats();
  } else if (line == "ble") {
    printBle();
  } else if (line == "pair") {
    openPairing();
  } else if (line == "forget") {
    phone.forgetPhones();
    Serial.println("forgot all phones; remove the board in each phone's Bluetooth settings too");
  } else if (line == "lock on" || line == "lock off") {
    phone.setLocked(line == "lock on");
    Serial.println(line == "lock on" ? "only paired phones can use this board"
                                     : "WARNING: any phone nearby can use this board");
  } else if (line == "name") {
    Serial.printf("phones see this board as \"%s\"\n", phone.advertisedName());
  } else if (line == "name reset") {
    node->setName("");
  } else if (line.startsWith("name ")) {
    String name = line.substring(5);
    name.trim();
    if (!node->setName(name.c_str())) Serial.println("at most 20 letters (emoji count as 4)");
  } else if (line == "peers") {
    printPeers();
  } else if (line.startsWith("send ")) {
    const String text = line.substring(5);
    const size_t n = text.length() > mesh::kMaxPayload ? mesh::kMaxPayload : text.length();
    if (node->originate(mesh::kTypeDebug, mesh::kBroadcastId, node->randomMsgId(),
                        (const uint8_t*)text.c_str(), (uint8_t)n, now)) {
      Serial.printf("queued %u bytes\n", (unsigned)n);
    } else {
      Serial.println("queue full, try again");
    }
  } else if (line == "ping" || line.startsWith("ping ")) {
    uint16_t dst = mesh::kBroadcastId;
    if (line.length() > 5) dst = (uint16_t)strtoul(line.substring(5).c_str(), nullptr, 16);
    lastPingId = node->randomMsgId();
    lastPingAt = now;
    if (node->originate(5, dst, lastPingId, nullptr, 0, now)) {
      Serial.println("ping sent; answers show as [PONG]");
    } else {
      Serial.println("queue full, try again");
    }
  } else if (line.startsWith("ttl ")) {
    node->setDefaultTtl((uint8_t)line.substring(4).toInt());
    Serial.printf("default ttl %u\n", node->defaultTtl());
  } else if (line.startsWith("rate ")) {
    uint8_t code;
    if (!parseRate(line.substring(5), code)) {
#if defined(LORACHAT_E220)
      Serial.println("rate must be 2.4, 4.8, 9.6 or 19.2");
#else
      Serial.println("rate must be 0, 1, 2 or 3 (0 = longest range, 3 = fastest)");
#endif
    } else if (radio.setAirRate(code)) {
      Serial.printf("air rate set and saved. Set EVERY other board to the same rate.\n");
      node->sendStatus();
      printInfo();
    } else {
      Serial.println("could not set the air rate; old rate kept");
    }
  } else if (line.startsWith("power ")) {
    const int dbm = line.substring(6).toInt();
    if (radio.setTxPower((int8_t)dbm)) {
      node->sendStatus();
    } else {
      Serial.println("power must be 5-22 dBm (RAK3172 only)");
    }
  } else if (line.startsWith("bench tx")) {
    // bench tx <n> [bytes] [gap_ms]
    char buf[64];
    line.toCharArray(buf, sizeof(buf));
    unsigned n = 100, bytes = 200, gap = 0;
    sscanf(buf, "bench tx %u %u %u", &n, &bytes, &gap);
    if (n < 1 || n > kBenchMaxSeq || bytes < mesh::kFrameOverhead + 9 || bytes > mesh::kMaxFrame) {
      Serial.printf("bench tx <1-%u> [22-200 bytes] [gap ms]\n", kBenchMaxSeq);
    } else {
      benchTx = BenchTx{};
      benchTx.active = true;
      benchTx.total = n;
      benchTx.frameLen = bytes;
      benchTx.gapMs = gap;
      benchTx.startMs = now;
      radio.resetTxTiming();
      Serial.printf("[BENCH TX] sending %u frames of %u bytes...\n", n, bytes);
    }
  } else if (line == "bench rx") {
    benchRx = BenchRx{};
    Serial.println("[BENCH RX] counters cleared; waiting for bench frames");
  } else if (line == "bench report") {
    benchReport();
  } else if (line == "log on" || line == "log off") {
    logFrames = line == "log on";
    Serial.printf("frame log %s\n", logFrames ? "on" : "off");
  } else {
    Serial.println("unknown command; type help");
  }
}

void pollConsole() {
  static String line;
  while (Serial.available()) {
    const char c = (char)Serial.read();
    if (c == '\n' || c == '\r') {
      handleLine(line);
      line = "";
    } else if (line.length() < 200) {
      line += c;
    }
  }
}

}  // namespace

void setup() {
  // Fix 8 (DECISIONS #80): 80 MHz instead of 160 MHz. Plenty for the mesh,
  // BLE and a 115200-baud UART; the APB clock (UART, timers) stays 80 MHz.
  setCpuFrequencyMhz(80);
  Serial.begin(115200);
  const uint32_t t = millis();
  while (!Serial && millis() - t < 3000) delay(10);  // give USB CDC time to attach
  nodeId = readNodeId();
  pinMode(PIN_USER_BUTTON, INPUT_PULLUP);
#if !defined(LORACHAT_E220)
  pinMode(PIN_STATUS_LED, OUTPUT);
#endif

  char id[5];
  mesh::formatNodeId(nodeId, id);
  Serial.printf("\n=== LoRaChat node %s, fw %s ===\n", id, mesh::kFirmwareVersion);
  radio.begin(Serial);

  mesh::MeshConfig cfg;
  cfg.nodeId = nodeId;
  cfg.fwVersion = mesh::kFirmwareVersion;
  node = new mesh::MeshNode(cfg, radio, rng, &phone, &observer);
  node->setBatteryMv(readBatteryMv());
  Preferences prefs;
  prefs.begin(kNamePrefs, false);  // not read-only: that fails until something is saved
  node->loadName(prefs.getString(kNameKey, "").c_str());
  prefs.end();
  phone.begin(nodeId, node->name());
  Serial.printf("Bluetooth: advertising as %s\n", phone.advertisedName());
  printInfo();
  printHelp();
}

void loop() {
  static uint8_t buf[mesh::kMaxFrame];
  size_t n = 0;
  int8_t rssi = 0;
  if (radio.poll(buf, n, rssi)) node->onRadioPacket(buf, n, rssi, millis());
  node->tick(millis());
  benchStep(millis());
  static uint32_t batteryAtMs = 0;
  if (millis() - batteryAtMs >= 30000) {  // battery every 30 s (fix 8)
    batteryAtMs = millis();
    node->setBatteryMv(readBatteryMv());
  }
  switch (phone.poll(*node, millis())) {
    case BlePhone::Event::Connected: Serial.println("[BLE]  phone connected"); break;
    case BlePhone::Event::Disconnected: Serial.println("[BLE]  phone disconnected"); break;
    default: break;
  }
  pollButton(millis());
  pollConsole();
}
