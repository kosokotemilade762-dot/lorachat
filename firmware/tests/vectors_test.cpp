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
    case mesh::BleKind::Stored: return "STORED";
    case mesh::BleKind::SetRadio: return "SET_RADIO";
    case mesh::BleKind::GetStatus: return "GET_STATUS";
    case mesh::BleKind::SetPower: return "SET_POWER";
    case mesh::BleKind::Status: return "STATUS";
    case mesh::BleKind::SetName: return "SET_NAME";
    case mesh::BleKind::NodeName: return "NODE_NAME";
  }
  return "?";
}

mesh::BleKind kindFromName(const std::string& n) {
  const mesh::BleKind all[] = {mesh::BleKind::Send,   mesh::BleKind::GetInfo,
                               mesh::BleKind::GetPeers, mesh::BleKind::SetTtl,
                               mesh::BleKind::Recv,   mesh::BleKind::TxDone,
                               mesh::BleKind::NodeInfo, mesh::BleKind::Peer,
                               mesh::BleKind::SetRadio, mesh::BleKind::GetStatus,
                               mesh::BleKind::Status, mesh::BleKind::Stored,
                               mesh::BleKind::SetPower, mesh::BleKind::SetName,
                               mesh::BleKind::NodeName};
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
    if (!payload.empty()) std::memcpy(built.payload, payload.data(), payload.size());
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
      if (!p.empty()) std::memcpy(built.data, p.data(), p.size());
    } else if (kind == "SET_TTL") {
      CHECK(msg.ttl == m["ttl"].get<int>());
      built.ttl = m["ttl"];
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
    } else if (kind == "SET_POWER") {
      CHECK(msg.txPower == m["tx_power"].get<int>());
      built.txPower = m["tx_power"];
    } else if (kind == "SET_RADIO") {
      CHECK(msg.airRate == m["air_rate"].get<int>());
      built.airRate = m["air_rate"];
    } else if (kind == "STATUS") {
      CHECK(msg.queueDepth == m["queue_depth"].get<int>());
      CHECK(msg.imgQueued == m["img_queued"].get<int>());
      CHECK(msg.radio == m["radio"].get<int>());
      CHECK(msg.airRate == m["air_rate"].get<int>());
      CHECK(msg.maxFrame == m["max_frame"].get<int>());
      CHECK(msg.airtimeMs == m["airtime_ms"].get<int>());
      built.queueDepth = m["queue_depth"];
      built.imgQueued = m["img_queued"];
      built.radio = m["radio"];
      built.airRate = m["air_rate"];
      built.maxFrame = m["max_frame"];
      built.airtimeMs = m["airtime_ms"];
      CHECK(msg.hasTxStats == m.contains("tx_power"));
      if (m.contains("tx_power")) {
        CHECK(msg.txPower == m["tx_power"].get<int>());
        CHECK(msg.txCount == m["tx_count"].get<uint32_t>());
        CHECK(msg.airS == m["air_s"].get<uint32_t>());
        built.hasTxStats = true;
        built.txPower = m["tx_power"];
        built.txCount = m["tx_count"];
        built.airS = m["air_s"];
      }
    } else if (kind == "SET_NAME" || kind == "NODE_NAME") {
      const std::string name = m["name"];
      CHECK(std::string(msg.name) == name);
      std::strncpy(built.name, name.c_str(), sizeof(built.name) - 1);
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

// Images (PROTOCOL.md §3.8): boards never parse image payloads, but they must
// see the reference image frames as valid frames of the right (image) type.
TEST_CASE("vectors: image frames decode with image types") {
  const auto& img = vectors()["crypto"]["image"];
  std::vector<std::pair<std::string, int>> frames = {{img["offer"]["frame_hex"], 6}};
  for (const auto& c : img["chunk_frames"]) frames.push_back({c["frame_hex"], 7});
  for (const auto& r : img["requests"]) frames.push_back({r["frame_hex"], 8});
  for (const auto& [hx, type] : frames) {
    CAPTURE(hx);
    auto raw = unhex(hx);
    mesh::Frame f;
    REQUIRE(mesh::decodeFrame(raw.data(), raw.size(), f) == mesh::FrameError::Ok);
    CHECK(f.type == type);
    CHECK(mesh::isImageType(f.type));
  }
  for (int t : {0, 1, 2, 3, 4, 5, 9, 15}) CHECK_FALSE(mesh::isImageType(static_cast<uint8_t>(t)));
}

// Boards carry envelopes and location lists without reading them (§3.10, §3.11).
TEST_CASE("vectors: envelopes and location lists are valid frames") {
  std::vector<std::pair<std::string, int>> frames;
  for (const auto& v : vectors()["bridged"]["valid"]) frames.push_back({v["frame_hex"], 10});
  for (const auto& v : vectors()["crypto"]["loc_list"]["valid"]) frames.push_back({v["frame_hex"], 11});
  REQUIRE(frames.size() == 5);
  for (const auto& [hx, type] : frames) {
    CAPTURE(hx);
    const auto raw = unhex(hx);
    mesh::Frame f;
    REQUIRE(mesh::decodeFrame(raw.data(), raw.size(), f) == mesh::FrameError::Ok);
    CHECK(f.type == type);
    CHECK(f.dst == 0xFFFF);
    CHECK_FALSE(mesh::isImageType(f.type));
  }
}
