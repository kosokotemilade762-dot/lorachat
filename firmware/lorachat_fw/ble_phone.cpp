#include "ble_phone.h"

#include "src/mesh_core/node_id.h"

void BlePhone::begin(uint16_t nodeId) {
  char id[5];
  mesh::formatNodeId(nodeId, id);
  const std::string name = std::string("LoRaChat-") + id;

  NimBLEDevice::init(name);
  NimBLEDevice::setMTU(247);  // PROTOCOL.md §4: one message = one write/notify
  NimBLEDevice::setPower(ESP_PWR_LVL_P9);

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
  adv->setName(name);
  // Fix 8 (DECISIONS #80): advertise every 160-250 ms instead of the stack's
  // 30-60 ms default. A phone scanning in the foreground still finds the
  // board within about a second, and an idle board uses less power.
  adv->setMinInterval(256);  // x 0.625 ms = 160 ms
  adv->setMaxInterval(400);  // = 250 ms
  adv->start();
}

void BlePhone::onConnect(NimBLEServer* s, ble_gap_conn_desc* desc) {
  portENTER_CRITICAL(&mux_);
  linkUp_ = true;
  linkSession_++;
  pendingMtu_ = 23;  // until this phone asks for more
  portEXIT_CRITICAL(&mux_);
  // Fix 8: ask for a 30-60 ms connection interval and let the board skip up
  // to 2 idle events (latency): chat-speed, not game-speed. 4 s supervision
  // timeout. The phone decides; Android and iOS usually accept this range.
  s->updateConnParams(desc->conn_handle, 24, 48, 2, 400);
  // One phone at a time: the stack stops advertising once a central connects.
}

void BlePhone::onDisconnect(NimBLEServer*, ble_gap_conn_desc*) {
  portENTER_CRITICAL(&mux_);
  linkUp_ = false;
  portEXIT_CRITICAL(&mux_);
  // advertising restarts by itself (advertiseOnDisconnect)
}

void BlePhone::onMTUChange(uint16_t mtu, ble_gap_conn_desc*) {
  portENTER_CRITICAL(&mux_);
  pendingMtu_ = mtu;
  portEXIT_CRITICAL(&mux_);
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
  const bool up = linkUp_;
  const uint32_t session = linkSession_;
  const uint16_t mtu = pendingMtu_;
  portEXIT_CRITICAL(&mux_);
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
