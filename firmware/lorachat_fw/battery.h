// battery.h - battery voltage on board v2 (GPIO3, 100k/100k divider), fix 8.
// The E220 board (v1) uses GPIO3 for AUX, so it has no battery reading.
#pragma once
#include <stdint.h>

// Battery voltage in mV, averaged over 16 samples; 0 = no battery sense on
// this board, or nothing connected (below 2.5 V).
uint16_t readBatteryMv();
