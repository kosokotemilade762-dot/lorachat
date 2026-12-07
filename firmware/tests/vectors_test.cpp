// Runs mesh_core's codecs against the shared golden vectors (protocol/vectors.json).
// Payload vectors are app-only (the node never parses payloads) and are tested in Dart.
#include <doctest/doctest.h>

#include <cstring>
#include <fstream>
#include <nlohmann/json.hpp>
#include <string>
#include <vector>

#include "ble_msg.h"
#include "crc16.h"
#include "frame.h"

using nlohmann::json;

namespace {

const json& vectors() {
  static const json j = [] {
    std::ifstream f(VECTORS_PATH);
    REQUIRE_MESSAGE(f.good(), "cannot open " VECTORS_PATH);
    return json::parse(f);
  }();
  return j;
}

std::vector<uint8_t> unhex(const std::string& s) {
  std::vector<uint8_t> out;
  for (size_t i = 0; i + 1 < s.size(); i += 2) {
    out.push_back(static_cast<uint8_t>(std::stoul(s.substr(i, 2), nullptr, 16)));
  }
  return out;
}

std::string hex(const uint8_t* p, size_t n) {
  static const char* d = "0123456789abcdef";
  std::string s;
  for (size_t i = 0; i < n; i++) {
    s += d[p[i] >> 4];
    s += d[p[i] & 0xF];
  }
  return s;
}

const char* kindName(mesh::BleKind k) {
  switch (k) {
    case mesh::BleKind::Send: return "SEND";
    case mesh::BleKind::GetInfo: return "GET_INFO";
    case mesh::BleKind::GetPeers: return "GET_PEERS";
    case mesh::BleKind::SetTtl: return "SET_TTL";
    case mesh::BleKind::Recv: return "RECV";
    case mesh::BleKind::TxDone: return "TX_DONE";
    case mesh::BleKind::NodeInfo: return "NODE_INFO";
    case mesh::BleKind::Peer: return "PEER";
    case mesh::BleKind::SetName: return "SET_NAME";
    case mesh::BleKind::NodeName: return "NODE_NAME";
    case mesh::BleKind::GetStored: return "GET_STORED";
    case mesh::BleKind::SetPasskey: return "SET_PASSKEY";
    case mesh::BleKind::Stored: return "STORED";
    case mesh::BleKind::NodeSecurity: return "NODE_SECURITY";
  }
  return "?";
}

mesh::BleKind kindFromName(const std::string& n) {
  const mesh::BleKind all[] = {mesh::BleKind::Send,   mesh::BleKind::GetInfo,
                               mesh::BleKind::GetPeers, mesh::BleKind::SetTtl,
                               mesh::BleKind::Recv,   mesh::BleKind::TxDone,
                               mesh::BleKind::NodeInfo, mesh::BleKind::Peer,
                               mesh::BleKind::SetName, mesh::BleKind::NodeName,
                               mesh::BleKind::GetStored, mesh::BleKind::SetPasskey,
                               mesh::BleKind::Stored, mesh::BleKind::NodeSecurity};
  for (auto k : all) {
    if (n == kindName(k)) return k;
  }
  FAIL("unknown kind " << n);
  return mesh::BleKind::GetInfo;
}

}  // namespace

TEST_CASE("vectors: protocol version matches") {
  CHECK(vectors()["protocol_version"].get<int>() == 1);
}

TEST_CASE("vectors: crc16") {
  for (const auto& v : vectors()["crc16"]) {
    auto in = unhex(v["input_hex"]);
    CAPTURE(v["name"].get<std::string>());
    CHECK(mesh::crc16(in.data(), in.size()) == v["crc"].get<int>());
  }
}

TEST_CASE("vectors: valid frames decode and re-encode byte-exact") {
  for (const auto& v : vectors()["frames"]["valid"]) {
    CAPTURE(v["name"].get<std::string>());
    auto raw = unhex(v["hex"]);
    const auto& f = v["fields"];
    mesh::Frame fr;
    REQUIRE(mesh::decodeFrame(raw.data(), raw.size(), fr) == mesh::FrameError::Ok);
    CHECK(fr.type == f["type"].get<int>());
    CHECK(fr.ttl == f["ttl"].get<int>());
    CHECK(fr.flags == f["flags"].get<int>());
    CHECK(fr.src == f["src"].get<int>());
    CHECK(fr.dst == f["dst"].get<int>());
    CHECK(fr.msgId == f["msg_id"].get<uint32_t>());
    CHECK(hex(fr.payload, fr.len) == f["payload_hex"].get<std::string>());

    mesh::Frame built;
    built.type = f["type"].get<uint8_t>();
    built.ttl = f["ttl"].get<uint8_t>();
    built.flags = f["flags"].get<uint8_t>();
    built.src = f["src"].get<uint16_t>();
    built.dst = f["dst"].get<uint16_t>();
    built.msgId = f["msg_id"].get<uint32_t>();
    auto payload = unhex(f["payload_hex"]);
    built.len = static_cast<uint8_t>(payload.size());
    std::memcpy(built.payload, payload.data(), payload.size());
    uint8_t out[mesh::kMaxFrame];
    size_t n = mesh::encodeFrame(built, out, sizeof(out));
    CHECK(hex(out, n) == v["hex"].get<std::string>());
  }
}

TEST_CASE("vectors: invalid frames report the expected error") {
  for (const auto& v : vectors()["frames"]["invalid"]) {
    CAPTURE(v["name"].get<std::string>());
    auto raw = unhex(v["hex"]);
    mesh::Frame fr;
    CHECK(std::string(mesh::frameErrorName(mesh::decodeFrame(raw.data(), raw.size(), fr))) ==
          v["error"].get<std::string>());
  }
}

TEST_CASE("vectors: valid BLE messages decode and re-encode byte-exact") {
  for (const auto& v : vectors()["ble"]["valid"]) {
    CAPTURE(v["name"].get<std::string>());
    auto raw = unhex(v["hex"]);
    const auto& m = v["msg"];
    mesh::BleMsg msg;
    REQUIRE(mesh::decodeBle(raw.data(), raw.size(), msg) == mesh::BleError::Ok);
    const std::string kind = m["kind"];
    CHECK(std::string(kindName(msg.kind)) == kind);

    mesh::BleMsg built;
    built.kind = kindFromName(kind);
    if (kind == "SEND") {
      CHECK(msg.type == m["type"].get<int>());
      CHECK(msg.dst == m["dst"].get<int>());
      CHECK(msg.ttl == m["ttl"].get<int>());
      CHECK(msg.msgId == m["msg_id"].get<uint32_t>());
      CHECK(hex(msg.data, msg.dataLen) == m["payload_hex"].get<std::string>());
      built.type = m["type"];
      built.dst = m["dst"];
      built.ttl = m["ttl"];
      built.msgId = m["msg_id"];
      auto p = unhex(m["payload_hex"]);
      built.dataLen = static_cast<uint8_t>(p.size());
      std::memcpy(built.data, p.data(), p.size());
    } else if (kind == "SET_TTL") {
      CHECK(msg.ttl == m["ttl"].get<int>());
      built.ttl = m["ttl"];
    } else if (kind == "SET_PASSKEY") {
      CHECK(msg.owner == m["owner"].get<uint32_t>());
      CHECK(msg.passkey == m["passkey"].get<uint32_t>());
      built.owner = m["owner"];
      built.passkey = m["passkey"];
    } else if (kind == "NODE_SECURITY") {
      CHECK(msg.status == m["status"].get<int>());
      CHECK(msg.passkeyOn == m["passkey_on"].get<int>());
      CHECK(msg.stored == m["stored"].get<int>());
      built.status = m["status"];
      built.passkeyOn = m["passkey_on"];
      built.stored = m["stored"];
    } else if (kind == "RECV" || kind == "PEER" || kind == "STORED") {
      CHECK(msg.rssi == m["rssi"].get<int>());
      CHECK(hex(msg.data, msg.dataLen) == m["frame_hex"].get<std::string>());
      built.rssi = m["rssi"];
      auto fb = unhex(m["frame_hex"]);
      built.dataLen = static_cast<uint8_t>(fb.size());
      std::memcpy(built.data, fb.data(), fb.size());
      if (kind == "PEER" || kind == "STORED") {
        CHECK(msg.ageS == m["age_s"].get<int>());
        built.ageS = m["age_s"];
      }
    } else if (kind == "TX_DONE") {
      CHECK(msg.msgId == m["msg_id"].get<uint32_t>());
      CHECK(msg.status == m["status"].get<int>());
      built.msgId = m["msg_id"];
      built.status = m["status"];
    } else if (kind == "SET_NAME" || kind == "NODE_NAME") {
      const std::string name = m["name"];
      CHECK(msg.owner == m["owner"].get<uint32_t>());
      CHECK(std::string(msg.name, msg.nameLen) == name);
      built.owner = m["owner"];
      built.nameLen = static_cast<uint8_t>(name.size());
      std::memcpy(built.name, name.data(), name.size());
      if (kind == "NODE_NAME") {
        CHECK(msg.status == m["status"].get<int>());
        built.status = m["status"];
      }
    } else if (kind == "NODE_INFO") {
      CHECK(msg.nodeId == m["node_id"].get<int>());
      CHECK(msg.protoVer == m["proto_ver"].get<int>());
      CHECK(msg.defaultTtl == m["default_ttl"].get<int>());
      CHECK(msg.queueDepth == m["queue_depth"].get<int>());
      CHECK(msg.batteryMv == m["battery_mv"].get<int>());
      CHECK(std::string(msg.fwVersion) == m["fw_version"].get<std::string>());
      built.nodeId = m["node_id"];
      built.protoVer = m["proto_ver"];
      built.defaultTtl = m["default_ttl"];
      built.queueDepth = m["queue_depth"];
      built.batteryMv = m["battery_mv"];
      const std::string ver = m["fw_version"];
      std::strncpy(built.fwVersion, ver.c_str(), sizeof(built.fwVersion) - 1);
    }
    uint8_t out[mesh::kMaxBleMsg];
    size_t n = mesh::encodeBle(built, out, sizeof(out));
    CHECK(hex(out, n) == v["hex"].get<std::string>());
  }
}

TEST_CASE("vectors: invalid BLE messages report the expected error") {
  for (const auto& v : vectors()["ble"]["invalid"]) {
    CAPTURE(v["name"].get<std::string>());
    auto raw = unhex(v["hex"]);
    mesh::BleMsg msg;
    CHECK(std::string(mesh::bleErrorName(mesh::decodeBle(raw.data(), raw.size(), msg))) ==
          v["error"].get<std::string>());
  }
}
