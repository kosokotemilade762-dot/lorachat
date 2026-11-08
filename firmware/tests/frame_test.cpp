// Edge cases beyond the shared vectors.
#include <doctest/doctest.h>

#include "ble_msg.h"
#include "frame.h"

TEST_CASE("encodeFrame refuses out-of-range fields") {
  mesh::Frame f;
  uint8_t out[mesh::kMaxFrame];
  f.ttl = 8;
  CHECK(mesh::encodeFrame(f, out, sizeof(out)) == 0);
  f.ttl = 3;
  f.type = 16;
  CHECK(mesh::encodeFrame(f, out, sizeof(out)) == 0);
  f.type = 1;
  f.len = 188;
  CHECK(mesh::encodeFrame(f, out, sizeof(out)) == 0);
  f.len = 0;
  CHECK(mesh::encodeFrame(f, out, 12) == 0);  // buffer too small
  CHECK(mesh::encodeFrame(f, out, 13) == 13);
}

TEST_CASE("relay: decrement ttl and re-encode keeps the frame valid") {
  mesh::Frame f;
  f.type = 2;
  f.ttl = 3;
  f.src = 0x1A2B;
  f.dst = 0xFFFF;
  f.msgId = 42;
  f.len = 3;
  f.payload[0] = 1;
  f.payload[1] = 2;
  f.payload[2] = 3;
  uint8_t buf[mesh::kMaxFrame];
  size_t n = mesh::encodeFrame(f, buf, sizeof(buf));
  mesh::Frame g;
  REQUIRE(mesh::decodeFrame(buf, n, g) == mesh::FrameError::Ok);
  g.ttl--;
  uint8_t buf2[mesh::kMaxFrame];
  size_t n2 = mesh::encodeFrame(g, buf2, sizeof(buf2));
  mesh::Frame h;
  REQUIRE(mesh::decodeFrame(buf2, n2, h) == mesh::FrameError::Ok);
  CHECK(h.ttl == 2);
  CHECK(h.src == 0x1A2B);
  CHECK(h.msgId == 42);
}

TEST_CASE("encodeBle refuses out-of-range fields and small buffers") {
  mesh::BleMsg m;
  uint8_t out[mesh::kMaxBleMsg];
  m.kind = mesh::BleKind::SetTtl;
  m.ttl = 0;
  CHECK(mesh::encodeBle(m, out, sizeof(out)) == 0);
  m.ttl = 3;
  CHECK(mesh::encodeBle(m, out, 1) == 0);
  CHECK(mesh::encodeBle(m, out, 2) == 2);
  m.kind = mesh::BleKind::Recv;
  m.dataLen = 12;
  CHECK(mesh::encodeBle(m, out, sizeof(out)) == 0);
}
