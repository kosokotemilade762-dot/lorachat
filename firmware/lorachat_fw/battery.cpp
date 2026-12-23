#include "battery.h"

#include <Arduino.h>

#ifndef LORACHAT_E220
#include "board_pins.h"
#endif

uint16_t readBatteryMv() {
#ifdef LORACHAT_E220
  return 0;  // GPIO3 is the E220's AUX pin here: never read it as analog
#else
  // analogReadMilliVolts uses the chip's eFuse ADC calibration. 11 dB
  // attenuation (the core's default) covers up to ~2.5 V at the pin, and the
  // divider halves VBAT (4.2 V -> 2.1 V).
  uint32_t sum = 0;
  for (int i = 0; i < 16; ++i) sum += analogReadMilliVolts(PIN_VBAT_SENSE);
  const float mv = (sum / 16.0f) * VBAT_DIVIDER_RATIO;
  if (mv < 2500.0f) return 0;  // no battery (USB only) or a floating pin
  return static_cast<uint16_t>(mv);
#endif
}
