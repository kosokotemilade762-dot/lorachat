#include <doctest/doctest.h>
#include <cstring>
#include "node_id.h"

TEST_CASE("node id is the last two MAC bytes, big-endian") {
  const uint8_t mac[6] = {0xAA, 0xBB, 0xCC, 0xDD, 0x1A, 0x2B};
  CHECK(mesh::nodeIdFromMac(mac) == 0x1A2B);
}

TEST_CASE("node id formats as 4 upper-case hex digits") {
  char out[5];
  mesh::formatNodeId(0x0A0F, out);
  CHECK(std::strcmp(out, "0A0F") == 0);
  mesh::formatNodeId(0xFFFF, out);
  CHECK(std::strcmp(out, "FFFF") == 0);
}
