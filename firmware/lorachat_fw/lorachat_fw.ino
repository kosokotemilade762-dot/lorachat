// LoRaChat node firmware.
// Phase 4: E220 radio + mesh_core relay + BLE link to the phone + USB serial console.
// Arduino-specific code lives here; portable logic lives in src/mesh_core (no Arduino calls).
// Console (115200 baud, newline): help, info, stats, ble, peers, send <text>, ping [id], ttl <n>,
// log on|off, name, name reset, passkey, passkey <6 digits>|off, reset

#include <Arduino.h>
#include <Preferences.h>

#include "ble_phone.h"
#include "e220.h"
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
    case mesh::kTypeDebug: return "DEBUG";
    default: return "TYPE?";
  }
}

bool logFrames = true;
uint32_t lastPingId = 0;
uint32_t lastPingAt = 0;

// Prints frames as the node hears and sends them, and answers to our pings.
class ConsoleObserver : public mesh::MeshObserver {
 public:
  void onHeard(const mesh::Frame& f, int8_t rssi, uint32_t nowMs) override {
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
  // Board renamed by its owner's phone (PROTOCOL.md §4.4): keep it in flash
  // and advertise it. Defined after `phone` below.
  void onBoardNameChanged(uint32_t owner, const char* name) override;
  // Passkey set or cleared from the owner's app: save, forget bonds, restart.
  void onPasskeyChanged(uint32_t passkey) override;

  void onTransmit(const mesh::Frame& f, bool relay, uint32_t) override {
    if (!logFrames) return;
    char src[5], dst[5];
    mesh::formatNodeId(f.src, src);
    mesh::formatNodeId(f.dst, dst);
    Serial.printf("[TX]   %-8s %s -> %s  id %08lX  ttl %u  %u B%s\n", typeName(f.type), src, dst,
                  (unsigned long)f.msgId, f.ttl, f.len, relay ? "  (relay)" : "");
  }
};

E220 radio;
BlePhone phone;
EspRng rng;
ConsoleObserver observer;
mesh::MeshNode* node = nullptr;
uint16_t nodeId = 0;
Preferences prefs;  // NVS namespace "lorachat": board name, owner, passkey

uint32_t restartAtMs = 0;  // 0 = no restart pending

// PROTOCOL.md §4.6: save the passkey, forget every bond (all phones pair
// again), and restart ~1 s later so the NODE_SECURITY reply reaches the phone.
void applyPasskey(uint32_t passkey) {
  prefs.putUInt("passkey", passkey);
  NimBLEDevice::deleteAllBonds();
  restartAtMs = millis() + 1000;
  if (restartAtMs == 0) restartAtMs = 1;
  if (passkey <= mesh::kMaxPasskey) {
    Serial.printf("[LOCK] passkey set (%06lu); restarting\n", (unsigned long)passkey);
  } else {
    Serial.println("[LOCK] passkey off; restarting");
  }
}

void ConsoleObserver::onPasskeyChanged(uint32_t passkey) { applyPasskey(passkey); }

void ConsoleObserver::onBoardNameChanged(uint32_t owner, const char* name) {
  prefs.putString("name", name);
  prefs.putUInt("owner", owner);
  phone.setName(name);
  if (name[0] == '\0') {
    Serial.printf("[NAME] cleared; advertising as %s\n", phone.advertisedName().c_str());
  } else {
    Serial.printf("[NAME] \"%s\" (owner %08lX)\n", name, (unsigned long)owner);
  }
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
      "  peers           phones heard announcing (cached for the app)\n"
      "  send <text>     broadcast a DEBUG text message (all nodes print it)\n"
      "  ping [id]       ping all nodes in range, or one node (hex id, e.g. ping 1A2B)\n"
      "  ttl <1-7>       default hop limit\n"
      "  log on|off      print every frame heard / sent\n"
      "  name            the board's name and owner (set from the owner's app)\n"
      "  name reset      forget the name and owner (e.g. lost phone)\n"
      "  passkey         is the passkey lock on? how many phones are paired\n"
      "  passkey <6 digits> | passkey off   set / clear the lock (restarts)\n"
      "  reset           clear name, owner, passkey and pairings (restarts)");
}

void printInfo() {
  char id[5];
  mesh::formatNodeId(nodeId, id);
  Serial.printf("LoRaChat fw %s | protocol v%d | node %s | ttl %u | queue %u | radio %s | uptime %lus\n",
                mesh::kFirmwareVersion, mesh::kProtocolVersion, id, node->defaultTtl(),
                (unsigned)node->queueDepth(), radio.configOk() ? "OK" : "CONFIG FAILED",
                (unsigned long)(millis() / 1000));
}

void printStats() {
  const mesh::MeshStats& s = node->stats();
  Serial.printf(
      "heard %lu (bad %lu, duplicate %lu) | delivered %lu | relayed %lu of %lu queued, %lu "
      "suppressed | sent own %lu | dropped %lu, refused %lu | radio errors %lu | uart overflows %lu\n",
      (unsigned long)s.rxFrames, (unsigned long)s.rxBad, (unsigned long)s.rxDuplicate,
      (unsigned long)s.delivered, (unsigned long)s.relayed, (unsigned long)s.relayQueued,
      (unsigned long)s.suppressed, (unsigned long)s.originated, (unsigned long)s.queueDrops,
      (unsigned long)s.queueFull, (unsigned long)s.radioErrors, (unsigned long)radio.overflows());
}

void printBle() {
  Serial.printf("phone %s | MTU %u | dropped: too big %lu, buffer full %lu, inbox %lu\n",
                phone.connected() ? "connected" : "not connected", phone.mtu(),
                (unsigned long)phone.droppedTooBig(), (unsigned long)phone.droppedFull(),
                (unsigned long)phone.droppedInbox());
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
  } else if (line == "name") {
    const char* n = node->boardName();
    if (n[0] == '\0') {
      Serial.printf("no name yet (advertising as %s); name it from the app\n",
                    phone.advertisedName().c_str());
    } else {
      Serial.printf("\"%s\" (owner %08lX)\n", n, (unsigned long)node->boardOwner());
    }
  } else if (line == "name reset") {
    node->clearBoardName();
  } else if (line == "passkey") {
    Serial.printf("passkey lock %s | paired phones %d | failed pairings %lu | stored %u\n",
                  phone.locked() ? "ON" : "off", phone.bonds(),
                  (unsigned long)phone.authFailures(), (unsigned)node->storedCount());
  } else if (line == "passkey off") {
    applyPasskey(mesh::kPasskeyOff);
  } else if (line.startsWith("passkey ")) {
    const String digits = line.substring(8);
    bool ok = digits.length() == 6;
    for (size_t i = 0; ok && i < digits.length(); i++) ok = isDigit(digits[i]);
    if (!ok) {
      Serial.println("passkey must be exactly 6 digits, e.g. passkey 482913");
    } else {
      applyPasskey((uint32_t)digits.toInt());
    }
  } else if (line == "reset") {
    prefs.clear();
    NimBLEDevice::deleteAllBonds();
    Serial.println("[RESET] name, owner, passkey and pairings cleared; restarting");
    restartAtMs = millis() + 500;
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
  Serial.begin(115200);
  const uint32_t t = millis();
  while (!Serial && millis() - t < 3000) delay(10);  // give USB CDC time to attach
  nodeId = readNodeId();

  char id[5];
  mesh::formatNodeId(nodeId, id);
  Serial.printf("\n=== LoRaChat node %s, fw %s ===\n", id, mesh::kFirmwareVersion);
  radio.begin(Serial);

  mesh::MeshConfig cfg;
  cfg.nodeId = nodeId;
  cfg.fwVersion = mesh::kFirmwareVersion;
  node = new mesh::MeshNode(cfg, radio, rng, &phone, &observer);
  prefs.begin("lorachat", false);
  node->loadBoardName(prefs.getUInt("owner", 0), prefs.getString("name", "").c_str());
  const uint32_t passkey = prefs.getUInt("passkey", mesh::kPasskeyOff);
  node->setPasskeyOn(passkey <= mesh::kMaxPasskey);
  phone.begin(nodeId, node->boardName(), passkey);
  Serial.printf("Bluetooth: advertising as %s, passkey lock %s\n",
                phone.advertisedName().c_str(), phone.locked() ? "ON" : "off");
  printInfo();
  printHelp();
}

void loop() {
  static uint8_t buf[mesh::kMaxFrame];
  size_t n = 0;
  int8_t rssi = 0;
  if (radio.poll(buf, n, rssi)) node->onRadioPacket(buf, n, rssi, millis());
  node->tick(millis());
  switch (phone.poll(*node, millis())) {
    case BlePhone::Event::Connected: Serial.println("[BLE]  phone connected"); break;
    case BlePhone::Event::Disconnected: Serial.println("[BLE]  phone disconnected"); break;
    default: break;
  }
  pollConsole();
  if (restartAtMs != 0 && (int32_t)(millis() - restartAtMs) >= 0) {
    Serial.flush();
    ESP.restart();
  }
}
