import 'dart:typed_data';

/// CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF). See protocol/PROTOCOL.md §1.
int crc16(List<int> data) {
  var crc = 0xFFFF;
  for (final b in data) {
    crc ^= (b & 0xFF) << 8;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x8000) != 0
          ? ((crc << 1) ^ 0x1021) & 0xFFFF
          : (crc << 1) & 0xFFFF;
    }
  }
  return crc;
}

/// Big-endian helpers shared by the codecs.
int readU16(Uint8List b, int o) => (b[o] << 8) | b[o + 1];
// Multiplication instead of `<< 24` so values stay positive when compiled to JavaScript (web preview).
int readU32(Uint8List b, int o) =>
    b[o] * 0x1000000 + ((b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]);
void writeU16(BytesBuilder out, int v) => out.add([(v >> 8) & 0xFF, v & 0xFF]);
void writeU32(BytesBuilder out, int v) =>
    out.add([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]);
