// board_pins.h — LoRa Node v2.0 (ESP32-C3-MINI-1-H4X + RAK3172-9-SM-I)
// Source: EasyEDA project "LoRa Node v2.0", Nov 29 2026 revision. See board-wiring-v2.md.
// Used by the RAK3172 build only (the E220 boards keep their own pins, radio_e220.h).
#pragma once

// ---- RAK3172 link (RUI3 AT firmware, UART2/LPUART1 on the module) ----
#define PIN_LORA_TX        4   // ESP TX  -> RAK3172 pin 1 PA3/UART2_RX
#define PIN_LORA_RX        5   // ESP RX  <- RAK3172 pin 2 PA2/UART2_TX
#define PIN_LORA_RST       6   // -> RAK3172 pin 22 NRST, active LOW, module has internal pull-up
#define LORA_UART_NUM      1   // use ESP UART1
#define LORA_UART_BAUD     115200
#define LORA_RST_PULSE_MS  10  // hold LOW at least this long, then wait for the boot banner

// ---- UI ----
#define PIN_STATUS_LED     7   // active HIGH, R5 1k -> LED2 (green)
#define PIN_USER_BUTTON    9   // SW3 "BOOT" to GND; strapping pin, read only after boot, active LOW

// ---- Battery ----
#define PIN_VBAT_SENSE     3   // ADC1_CH3, VBAT through 100k/100k divider + 100 nF
#define VBAT_DIVIDER_RATIO 2.0f  // VBAT = measured mV * 2
#define VBAT_FULL_MV       4200
#define VBAT_LOW_MV        3600  // LDO starts dropping out around here under TX load

// ---- Reserved: do not use ----
// GPIO2, GPIO8, GPIO9 strapping (GPIO9 only as the button above)
// GPIO18/GPIO19 native USB Serial/JTAG (flashing + logs)
// Spare, unconnected: GPIO0, GPIO1, GPIO10, GPIO20, GPIO21
