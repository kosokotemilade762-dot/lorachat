#include "ble_phone.h"

#include "src/mesh_core/node_id.h"

void BlePhone::begin(uint16_t nodeId, const char* boardName, uint32_t passkey) {
  char id[5];
  mesh::formatNodeId(nodeId, id);
  defaultName_ = std::string("LoRaChat-") + id;
  const std::string name =
      (boardName != nullptr && boardName[0] != '\0') ? std::string(boardName) : defaultName_;
  advName_ = name;

  NimBLEDevice::init(name);
  NimBLEDevice::setMTU(247);  // PROTOCOL.md §4: one message = one write/notify
  NimBLEDevice::setPower(ESP_PWR_LVL_P9);

  // Passkey lock (PROTOCOL.md §4.6): bonding + MITM + LE Secure Connections,
  // the node "displays" a static passkey that the user types on the phone.
  locked_ = passkey <= mesh::kMaxPasskey;
  passkey_ = locked_ ? passkey : 0;
  if (locked_) {
    NimBLEDevice::setSecurityAuth(true, true, true);
    NimBLEDevice::setSecurityPasskey(passkey_);
    NimBLEDevice::setSecurityIOCap(BLE_HS_IO_DISPLAY_ONLY);
  }

  server_ = NimBLEDevice::createServer();
  server_->setCallbacks(this, false);
  server_->advertiseOnDisconnect(true);

  NimBLEService* svc = server_->createService(kServiceUuid);
  // Locked: writes (and reads) need an encrypted, authenticated (bonded) link,
  // so the phone's OS asks for the passkey the first time.
  uint32_t rxProps = NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR;
  uint32_t txProps = NIMBLE_PROPERTY::NOTIFY;
  if (locked_) {
    rxProps |= NIMBLE_PROPERTY::WRITE_ENC | NIMBLE_PROPERTY::WRITE_AUTHEN;
    txProps |= NIMBLE_PROPERTY::READ_ENC | NIMBLE_PROPERTY::READ_AUTHEN;
  }
  NimBLECharacteristic* rx = svc->createCharacteristic(kRxUuid, rxProps, mesh::kMaxBleMsg);
  rx->setCallbacks(this);
  tx_ = svc->createCharacteristic(kTxUuid, txProps, mesh::kMaxBleMsg);
  svc->start();

  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->addServiceUUID(kServiceUuid);  // 128-bit UUID in the advertising packet ...
  adv->setScanResponse(true);         // ... and the name in the scan response
  adv->setName(name);
  adv->start();
}

void BlePhone::setName(const char* boardName) {
  const std::string name =
      (boardName != nullptr && boardName[0] != '\0') ? std::string(boardName) : defaultName_;
  if (name == advName_) return;
  advName_ = name;
  NimBLEDevice::setDeviceName(name);  // GAP name (what a connected phone reads)
  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->setName(name);  // scan response (what scanning phones see)
  // While a phone is connected we aren't advertising; the new name goes out
  // when advertising restarts after it disconnects.
  if (adv->isAdvertising()) {
    adv->stop();
    adv->start();
  }
}

void BlePhone::onConnect(NimBLEServer*, ble_gap_conn_desc*) {
  connectEvent_ = true;
  // One phone at a time: the stack stops advertising once a central connects.
}

void BlePhone::onDisconnect(NimBLEServer*, ble_gap_conn_desc*) {
  disconnectEvent_ = true;  // advertising restarts by itself (advertiseOnDisconnect)
}

void BlePhone::onAuthenticationComplete(ble_gap_conn_desc* desc) {
  // Wrong passkey (or the phone gave up): drop the link so the board is free.
  if (locked_ && !(desc->sec_state.encrypted && desc->sec_state.authenticated)) {
    authFailures_ = authFailures_ + 1;
    NimBLEDevice::getServer()->disconnect(desc->conn_handle);
  }
}

void BlePhone::onMTUChange(uint16_t mtu, ble_gap_conn_desc*) { pendingMtu_ = mtu; }

void BlePhone::onWrite(NimBLECharacteristic* c, ble_gap_conn_desc*) {
  NimBLEAttValue v = c->getValue();
  const size_t n = v.length();
  if (n == 0 || n > mesh::kMaxBleMsg) return;
  portENTER_CRITICAL(&mux_);
  if (inLen_ == kInboxCap) {
    droppedInbox_++;  // the phone wrote faster than loop() runs (shouldn't happen)
  } else {
    InMsg& m = inbox_[(inHead_ + inLen_) % kInboxCap];
    m.n = static_cast<uint8_t>(n);
    memcpy(m.bytes, v.data(), n);
    inLen_++;
  }
  portEXIT_CRITICAL(&mux_);
}

void BlePhone::notify(const uint8_t* data, size_t n) {
  if (!connected_) return;
  outbox_.push(data, n);
}

BlePhone::Event BlePhone::poll(mesh::MeshNode& node, uint32_t nowMs) {
  Event event = Event::None;
  if (disconnectEvent_) {
    event = Event::Disconnected;
    disconnectEvent_ = false;
    connected_ = false;
    outbox_.clear();
    mtu_ = 23;
  }
  if (connectEvent_) {
    connectEvent_ = false;
    connected_ = true;
    outbox_.clear();
    event = Event::Connected;
  }
  mtu_ = pendingMtu_;

  // The phone's writes, one at a time, outside the critical section.
  for (;;) {
    InMsg m;
    bool have = false;
    portENTER_CRITICAL(&mux_);
    if (inLen_ > 0) {
      m = inbox_[inHead_];
      inHead_ = (inHead_ + 1) % kInboxCap;
      inLen_--;
      have = true;
    }
    portEXIT_CRITICAL(&mux_);
    if (!have) break;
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
