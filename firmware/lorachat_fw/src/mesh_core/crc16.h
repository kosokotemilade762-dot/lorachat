// mesh_core: pure C++ — no Arduino headers allowed in this folder.
#pragma once
#include <cstddef>
#include <cstdint>

namespace mesh {

// CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF). See protocol/PROTOCOL.md §1.
uint16_t crc16(const uint8_t* data, size_t len);

}  // namespace mesh
