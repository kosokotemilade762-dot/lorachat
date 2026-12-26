#include "ble_phone.h"

#include <Preferences.h>

#include "src/mesh_core/node_id.h"

namespace {
const char* kPrefsNs = "phones";
const char* kPrefsLock = "lock";
constexpr uint32_t kSaveDelayMs = 300;
}  // namespace

void BlePhone::begin(uint16_t nodeId, const char* boardName) {
  char id[5];
  mesh::formatNodeId(nodeId, id);
  idName_ = std::string("LoRaChat-") + id;
  advertised_ = boardName[0] != '\0' ? boardName : idName_;

  NimBLEDevice::init(advertised_);
  NimBLEDevice::setMTU(247);  // PROTOCOL.md §4: one message = one write/notify
  NimBLEDevice::setPower(ESP_PWR_LVL_P9);

  // Paired phones only (DECISIONS #108). Bonding with Secure Connections and
  // no code: a board has no screen, and a fixed code can be worked out by
  // trying. What counts is who may pair, and when (PhoneGate).
  NimBLEDevice::setSecurityAuth(true, false, true);
  NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);
  // The identity key too, or a phone's changing address looks like a new phone.
  NimBLEDevice::setSecurityInitKey(BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID);
  NimBLEDevice::setSecurityRespKey(BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID);
  Preferences prefs;
  prefs.begin(kPrefsNs, true);
  const bool locked = prefs.getBool(kPrefsLock, true);
  prefs.end();
  rememberBonds();
  gate_.begin(locked, bondCount_ > 0);

  server_ = NimBLEDevice::createServer();
  server_->setCallbacks(this, false);
  server_->advertiseOnDisconnect(true);

  NimBLEService* svc = server_->createService(kServiceUuid);
  NimBLECharacteristic* rx =
      svc->createCharacteristic(kRxUuid, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR,
                                mesh::kMaxBleMsg);
  rx->setCallbacks(this);
  tx_ = svc->createCharacteristic(kTxUuid, NIMBLE_PROPERTY::NOTIFY, mesh::kMaxBleMsg);
  svc->start();

  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->addServiceUUID(kServiceUuid);  // 128-bit UUID in the advertising packet ...
  adv->setScanResponse(true);         // ... and the name in the scan response
  adv->setName(advertised_);
  // Fix 8 (DECISIONS #80): advertise every 160-250 ms instead of the stack's
  // 30-60 ms default. A phone scanning in the foreground still finds the
  // board within about a second, and an idle board uses less power.
  adv->setMinInterval(256);  // x 0.625 ms = 160 ms
  adv->setMaxInterval(400);  // = 250 ms
  adv->start();
}

void BlePhone::setBoardName(const char* boardName) {
  advertised_ = boardName[0] != '\0' ? boardName : idName_;
  NimBLEDevice::setDeviceName(advertised_);
  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->setName(advertised_);
  // With a phone connected it isn't advertising: the new name goes out when
  // that starts again.
  if (adv->isAdvertising()) {
    adv->stop();
    adv->start();
  }
}

void BlePhone::onConnect(NimBLEServer* s, ble_gap_conn_desc* desc) {
  portENTER_CRITICAL(&mux_);
  linkUp_ = true;
  linkSession_++;
  pendingMtu_ = 23;  // until this phone asks for more
  connHandle_ = desc->conn_handle;
  gate_.onConnect(millis());
  const bool open = gate_.allowed();
  portEXIT_CRITICAL(&mux_);
  // Asks the phone to encrypt: with the key it has, or by pairing.
  if (!open) NimBLEDevice::startSecurity(desc->conn_handle);
  // Fix 8: ask for a 30-60 ms connection interval and let the board skip up
  // to 2 idle events (latency): chat-speed, not game-speed. 4 s supervision
  // timeout. The phone decides; Android and iOS usually accept this range.
  s->updateConnParams(desc->conn_handle, 24, 48, 2, 400);
  // One phone at a time: the stack stops advertising once a central connects.
}

void BlePhone::onDisconnect(NimBLEServer*, ble_gap_conn_desc*) {
  portENTER_CRITICAL(&mux_);
  linkUp_ = false;
  gate_.onDisconnect();
  portEXIT_CRITICAL(&mux_);
  // advertising restarts by itself (advertiseOnDisconnect)
}

void BlePhone::onMTUChange(uint16_t mtu, ble_gap_conn_desc*) {
  portENTER_CRITICAL(&mux_);
  pendingMtu_ = mtu;
  portEXIT_CRITICAL(&mux_);
}

void BlePhone::onAuthenticationComplete(ble_gap_conn_desc* desc) {
  // The stack stores the keys of a new pairing just after this call, and
  // drops the old ones before it. So a stored key now means it was used.
  const bool known = NimBLEDevice::isBonded(NimBLEAddress(desc->peer_id_addr));
  const uint32_t now = millis();
  portENTER_CRITICAL(&mux_);
  const bool stays = !restoreDue_ && gate_.onEncrypted(desc->sec_state.encrypted, known, now);
  if (!stays) {
    refused_++;
    restoreDue_ = true;
  } else if (!known && desc->sec_state.encrypted) {
    saveDue_ = true;
    saveAtMs_ = now;
  }
  portEXIT_CRITICAL(&mux_);
  if (!stays) NimBLEDevice::getServer()->disconnect(desc->conn_handle);
}

// Copies of the stored keys, so a phone we refuse can't replace them by
// claiming the address of one that belongs here.
void BlePhone::rememberBonds() {
  bondCount_ = 0;
  const int n = NimBLEDevice::getNumBonds();
  for (int i = 0; i < n && bondCount_ < kMaxBonds; i++) {
    const NimBLEAddress a = NimBLEDevice::getBondedAddress(i);
    ble_store_key_sec key = {};
    memcpy(key.peer_addr.val, a.getNative(), 6);
    key.peer_addr.type = a.getType();
    Bond b;
    b.hasOurs = ble_store_read_our_sec(&key, &b.ours) == 0;
    b.hasTheirs = ble_store_read_peer_sec(&key, &b.theirs) == 0;
    if (b.hasOurs || b.hasTheirs) bonds_[bondCount_++] = b;
  }
}

void BlePhone::restoreBonds() {
  NimBLEDevice::deleteAllBonds();
  for (int i = 0; i < bondCount_; i++) {
    if (bonds_[i].hasOurs) ble_store_write_our_sec(&bonds_[i].ours);
    if (bonds_[i].hasTheirs) ble_store_write_peer_sec(&bonds_[i].theirs);
  }
}

void BlePhone::openPairing(uint32_t nowMs) {
  portENTER_CRITICAL(&mux_);
  gate_.openWindow(nowMs);
  portEXIT_CRITICAL(&mux_);
}

bool BlePhone::pairingOpen(uint32_t nowMs) {
  portENTER_CRITICAL(&mux_);
  const bool open = gate_.locked() && gate_.windowOpen(nowMs);
  portEXIT_CRITICAL(&mux_);
  return open;
}

bool BlePhone::locked() {
  portENTER_CRITICAL(&mux_);
  const bool l = gate_.locked();
  portEXIT_CRITICAL(&mux_);
  return l;
}

void BlePhone::setLocked(bool locked) {
  Preferences prefs;
  prefs.begin(kPrefsNs, false);
  prefs.putBool(kPrefsLock, locked);
  prefs.end();
  portENTER_CRITICAL(&mux_);
  gate_.setLocked(locked);
  const bool up = linkUp_;
  const uint16_t handle = connHandle_;
  portEXIT_CRITICAL(&mux_);
  if (up) server_->disconnect(handle);  // the new rule counts from the next connection
}

void BlePhone::forgetPhones() {
  portENTER_CRITICAL(&mux_);
  const bool up = linkUp_;
  const uint16_t handle = connHandle_;
  gate_.setHasOwner(false);
  gate_.onDisconnect();
  bondCount_ = 0;
  saveDue_ = false;
  restoreDue_ = true;  // deletes them once the link is down
  portEXIT_CRITICAL(&mux_);
  if (up) server_->disconnect(handle);
}

void BlePhone::onWrite(NimBLECharacteristic* c, ble_gap_conn_desc*) {
  NimBLEAttValue v = c->getValue();
  const size_t n = v.length();
  if (n == 0 || n > mesh::kMaxBleMsg) return;
  portENTER_CRITICAL(&mux_);
  if (inLen_ == kInboxCap) {
    droppedInbox_++;  // the phone wrote faster than loop() runs (shouldn't happen)
  } else {
    InMsg& m = inbox_[(inHead_ + inLen_) % kInboxCap];
    m.session = linkSession_;
    m.n = static_cast<uint8_t>(n);
    memcpy(m.bytes, v.data(), n);
    inLen_++;
  }
  portEXIT_CRITICAL(&mux_);
}

bool BlePhone::canTakeMore() const {
  return connected_ && tx_ != nullptr && tx_->getSubscribedCount() > 0 &&
         outbox_.size() < mesh::PhoneOutbox::kCap / 4;
}

void BlePhone::notify(const uint8_t* data, size_t n) {
  if (!connected_) return;
  outbox_.push(data, n);
}

BlePhone::Event BlePhone::poll(mesh::MeshNode& node, uint32_t nowMs) {
  Event event = Event::None;
  // The link as it is now, not the events: a phone can come and go (or come
  // back) between two loops.
  portENTER_CRITICAL(&mux_);
  const bool linkUp = linkUp_;
  const bool up = linkUp_ && gate_.allowed();
  const uint32_t session = linkSession_;
  const uint16_t mtu = pendingMtu_;
  const uint16_t handle = connHandle_;
  const bool expired = linkUp_ && kickedSession_ != linkSession_ && gate_.expired(nowMs);
  if (expired) kickedSession_ = linkSession_;
  const bool restore = restoreDue_ && !linkUp_;
  const bool save = saveDue_ && nowMs - saveAtMs_ >= kSaveDelayMs;
  if (save) saveDue_ = false;
  if (expired) refused_++;
  portEXIT_CRITICAL(&mux_);
  if (restore) {
    restoreBonds();
    portENTER_CRITICAL(&mux_);
    restoreDue_ = false;
    portEXIT_CRITICAL(&mux_);
    NimBLEDevice::startAdvertising();  // changing the stored keys can stop it
  } else if (save) {
    rememberBonds();
  }
  if (expired) server_->disconnect(handle);
  if (connected_ && (!up || session != session_)) {
    event = Event::Disconnected;
    connected_ = false;
    outbox_.clear();
  }
  if (up && !connected_) {
    connected_ = true;
    session_ = session;
    outbox_.clear();
    event = Event::Connected;
  }
  mtu_ = up ? mtu : 23;

  // The phone's writes, one at a time, outside the critical section.
  for (;;) {
    InMsg m;
    bool have = false;
    portENTER_CRITICAL(&mux_);
    // Wait with what a phone writes before it's let in: apps ask for the
    // board's id at once.
    if (inLen_ > 0 && !(linkUp && !up && inbox_[inHead_].session == session)) {
      m = inbox_[inHead_];
      inHead_ = (inHead_ + 1) % kInboxCap;
      inLen_--;
      have = true;
    }
    portEXIT_CRITICAL(&mux_);
    if (!have) break;
    if (m.session != session_) continue;  // from a phone that never got in
    node.onPhoneMessage(m.bytes, m.n, nowMs);
  }

  // Notifications: only once the phone has subscribed, and spaced out a little.
  if (connected_ && tx_ != nullptr && tx_->getSubscribedCount() > 0 &&
      nowMs - lastNotifyMs_ >= kNotifyGapMs) {
    size_t n = 0;
    const uint8_t* data = outbox_.front(n);
    if (data != nullptr) {
      if (n + 3 > mtu_) {
        droppedTooBig_++;  // PROTOCOL §4.0: never send a partial message
      } else {
        tx_->notify(data, n);
        lastNotifyMs_ = nowMs;
      }
      outbox_.pop();
    }
  }
  return event;
}
