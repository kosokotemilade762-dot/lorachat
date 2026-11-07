#!/usr/bin/env bash
# Merge an arduino-cli ESP32-C3 build into one image to flash at offset 0x0.
# Usage: tools/merge_bin.sh <build-output-dir> <sketch-name> <output.bin>
# Offsets/flash settings mirror arduino-esp32 2.0.17's own upload command for esp32c3.
set -euo pipefail
BUILD_DIR="$1"; SKETCH="$2"; OUT="$3"

CORE_DIR="${ARDUINO_ESP32_DIR:-$HOME/.arduino15/packages/esp32/hardware/esp32/2.0.17}"
ESPTOOL="$(ls -d "$HOME"/.arduino15/packages/esp32/tools/esptool_py/*/esptool.py | head -n1)"

python3 "$ESPTOOL" --chip esp32c3 merge_bin -o "$OUT" \
  --flash_mode dio --flash_freq 80m --flash_size 4MB \
  0x0     "$BUILD_DIR/$SKETCH.ino.bootloader.bin" \
  0x8000  "$BUILD_DIR/$SKETCH.ino.partitions.bin" \
  0xe000  "$CORE_DIR/tools/partitions/boot_app0.bin" \
  0x10000 "$BUILD_DIR/$SKETCH.ino.bin"
echo "Merged image: $OUT ($(stat -c %s "$OUT") bytes)"
