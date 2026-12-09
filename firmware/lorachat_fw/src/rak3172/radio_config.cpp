#include "radio_config.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace rak {

namespace {

// Skips an "AT+XXX=" echo prefix if present.
const char* afterPrefix(const char* text) {
  if (std::strncmp(text, "AT+", 3) == 0) {
    const char* eq = std::strchr(text, '=');
    if (eq != nullptr) return eq + 1;
  }
  return text;
}

bool parseULong(const char*& p, unsigned long& v) {
  if (*p < '0' || *p > '9') return false;
  char* end = nullptr;
  v = std::strtoul(p, &end, 10);
  p = end;
  return true;
}

}  // namespace

RadioConfig presetConfig(Preset p) {
  RadioConfig c;
  switch (p) {
    case Preset::Standard: c.sf = 7; c.bwKhz = 125; break;
    case Preset::Fast: c.sf = 7; c.bwKhz = 250; break;
    case Preset::LongRange: c.sf = 9; c.bwKhz = 125; break;
  }
  return c;
}

const char* presetName(Preset p) {
  switch (p) {
    case Preset::Standard: return "standard";
    case Preset::Fast: return "fast";
    case Preset::LongRange: return "long";
  }
  return "?";
}

bool presetOf(const RadioConfig& c, Preset& out) {
  static const Preset kAll[] = {Preset::Standard, Preset::Fast, Preset::LongRange};
  for (Preset p : kAll) {
    const RadioConfig q = presetConfig(p);
    if (q.sf == c.sf && q.bwKhz == c.bwKhz) {
      out = p;
      return true;
    }
  }
  return false;
}

const char* validate(const RadioConfig& c) {
  if (c.sf < 7 || c.sf > 12) return "SF must be 7-12";
  if (c.bwKhz != 125 && c.bwKhz != 250 && c.bwKhz != 500) return "BW must be 125, 250 or 500 kHz";
  if (c.cr > 3) return "CR must be 0-3";
  if (c.preamble < 5) return "preamble must be at least 5";
  if (c.txPowerDbm < 5 || c.txPowerDbm > 22) return "TX power must be 5-22 dBm";
  const uint32_t half = static_cast<uint32_t>(c.bwKhz) * 500;
  if (c.freqHz < 902000000u + half || c.freqHz > 928000000u - half) {
    return "frequency must keep the channel inside 902-928 MHz";
  }
  return nullptr;
}

size_t formatP2pSet(const RadioConfig& c, bool bwAsKhz, char* out, size_t cap) {
  unsigned bw = c.bwKhz;
  if (!bwAsKhz) bw = c.bwKhz == 125 ? 0 : (c.bwKhz == 250 ? 1 : 2);
  const int n = std::snprintf(out, cap, "AT+P2P=%lu:%u:%u:%u:%u:%u",
                              static_cast<unsigned long>(c.freqHz), c.sf, bw, c.cr,
                              c.preamble, c.txPowerDbm);
  return (n > 0 && static_cast<size_t>(n) < cap) ? static_cast<size_t>(n) : 0;
}

bool parseP2p(const char* text, RadioConfig& out) {
  const char* p = afterPrefix(text);
  unsigned long v[6];
  for (int i = 0; i < 6; i++) {
    if (!parseULong(p, v[i])) return false;
    if (i < 5) {
      if (*p != ':') return false;
      p++;
    }
  }
  while (*p == ' ') p++;
  if (*p != '\0') return false;
  uint16_t bw;
  switch (v[2]) {
    case 0: case 125: bw = 125; break;
    case 1: case 250: bw = 250; break;
    case 2: case 500: bw = 500; break;
    default: return false;  // narrow bandwidths: never ours
  }
  if (v[1] > 12 || v[3] > 3 || v[4] > 65535 || v[5] > 22) return false;
  out.freqHz = static_cast<uint32_t>(v[0]);
  out.sf = static_cast<uint8_t>(v[1]);
  out.bwKhz = bw;
  out.cr = static_cast<uint8_t>(v[3]);
  out.preamble = static_cast<uint16_t>(v[4]);
  out.txPowerDbm = static_cast<uint8_t>(v[5]);
  return true;
}

bool parseSyncWord(const char* text, uint16_t& out) {
  const char* p = afterPrefix(text);
  if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) p += 2;
  if (*p == '\0') return false;
  unsigned long v = 0;
  int digits = 0;
  for (; *p != '\0' && *p != ' '; p++, digits++) {
    const char ch = *p;
    int d;
    if (ch >= '0' && ch <= '9') d = ch - '0';
    else if (ch >= 'a' && ch <= 'f') d = ch - 'a' + 10;
    else if (ch >= 'A' && ch <= 'F') d = ch - 'A' + 10;
    else return false;
    v = v * 16 + static_cast<unsigned long>(d);
    if (digits >= 4) return false;
  }
  out = static_cast<uint16_t>(v);
  return true;
}

bool parseFlag(const char* text, bool& out) {
  const char* p = afterPrefix(text);
  if ((p[0] == '0' || p[0] == '1') && (p[1] == '\0' || p[1] == ' ')) {
    out = p[0] == '1';
    return true;
  }
  return false;
}

bool sameP2p(const RadioConfig& a, const RadioConfig& b) {
  return a.freqHz == b.freqHz && a.sf == b.sf && a.bwKhz == b.bwKhz && a.cr == b.cr &&
         a.preamble == b.preamble && a.txPowerDbm == b.txPowerDbm;
}

mesh::LoraParams loraParams(const RadioConfig& c) {
  mesh::LoraParams p;
  p.sf = c.sf;
  p.bwHz = static_cast<uint32_t>(c.bwKhz) * 1000;
  p.crDenom = static_cast<uint8_t>(c.cr + 5);
  p.preamble = c.preamble;
  return p;
}

}  // namespace rak
