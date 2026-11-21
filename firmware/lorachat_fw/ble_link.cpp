#include "ble_link.h"

#include <NimBLEDevice.h>

#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "src/mesh_core/ble_msg.h"
#include "src/mesh_core/node_id.h"

namespace {

// One phone write, copied out of the BLE task.
struct Write {
  uint8_t len;
  uint8_t bytes[mesh::kMaxBleMsg];
};

constexpr int kQueueLen = 8;  // the app writes one message at a time; 8 is plenty

QueueHandle_t writes = nullptr;
NimBLECharacteristic* txChar = nullptr;
volatile bool isConnected = false;
volatile uint32_t connectEvents = 0;
volatile uint32_t disconnectEvents = 0;
volatile uint32_t dropped = 0;

class ServerCallbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer*) override {
    isConnected = true;
    connectEvents = connectEvents + 1;
  }
  void onDisconnect(NimBLEServer*) override {
    isConnected = false;
    disconnectEvents = disconnectEvents + 1;
    // advertiseOnDisconnect is on: NimBLE restarts advertising by itself.
  }
};

class RxCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* c) override {
    NimBLEAttValue v = c->getValue();
    if (v.length() == 0 || v.length() > mesh::kMaxBleMsg) {
      dropped = dropped + 1;  // decodeBle would reject it anyway
      return;
    }
    Write w;
    w.len = (uint8_t)v.length();
    memcpy(w.bytes, v.data(), w.len);
    if (xQueueSend(writes, &w, 0) != pdTRUE) dropped = dropped + 1;
  }
};

ServerCallbacks serverCallbacks;
RxCallbacks rxCallbacks;

}  // namespace

void BleLink::begin(uint16_t nodeId) {
  writes = xQueueCreate(kQueueLen, sizeof(Write));

  char id[5];
  mesh::formatNodeId(nodeId, id);
  char name[16];
  snprintf(name, sizeof(name), "LoRaChat-%s", id);

  NimBLEDevice::init(name);
  NimBLEDevice::setMTU(mesh::kMaxBleMsg + 3);  // 247: one message per write/notify

  NimBLEServer* server = NimBLEDevice::createServer();
  server->setCallbacks(&serverCallbacks, false);
  server->advertiseOnDisconnect(true);

  NimBLEService* svc = server->createService(ble_uuid::kService);
  NimBLECharacteristic* rx = svc->createCharacteristic(
      ble_uuid::kRx, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR);
  rx->setCallbacks(&rxCallbacks);
  txChar = svc->createCharacteristic(ble_uuid::kTx, NIMBLE_PROPERTY::NOTIFY);
  svc->start();

  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->addServiceUUID(ble_uuid::kService);  // the app scans for this UUID
  adv->setScanResponse(true);               // the name goes in the scan response
  NimBLEDevice::startAdvertising();
}

void BleLink::poll(mesh::MeshNode& node, Stream& log, uint32_t nowMs) {
  static uint32_t seenConnects = 0, seenDisconnects = 0;
  if (connectEvents != seenConnects) {
    seenConnects = connectEvents;
    log.println("[BLE]  phone connected");
  }
  if (disconnectEvents != seenDisconnects) {
    seenDisconnects = disconnectEvents;
    log.println("[BLE]  phone disconnected, advertising again");
  }
  Write w;
  while (writes != nullptr && xQueueReceive(writes, &w, 0) == pdTRUE) {
    node.onPhoneMessage(w.bytes, w.len, nowMs);
  }
}

bool BleLink::connected() const { return isConnected; }

void BleLink::notify(const uint8_t* data, size_t n) {
  if (!isConnected || txChar == nullptr || n == 0 || n > mesh::kMaxBleMsg) return;
  txChar->setValue(data, n);
  txChar->notify();
}

uint32_t BleLink::writesDropped() const { return dropped; }
