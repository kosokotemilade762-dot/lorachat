#!/usr/bin/env bash
# One-time Codespace setup. Versions must match the CI workflows.
set -euo pipefail
FLUTTER_VERSION=3.47.9
ESP32_CORE=esp32:esp32@2.0.17

sudo apt-get update -y
sudo apt-get install -y --no-install-recommends cmake g++ make unzip xz-utils
pip install --user pyserial

# Flutter (no Android SDK here: APKs are built in CI).
if [ ! -d "$HOME/flutter" ]; then
  git clone --depth 1 -b "$FLUTTER_VERSION" https://github.com/flutter/flutter.git "$HOME/flutter"
fi
"$HOME/flutter/bin/flutter" config --no-analytics
"$HOME/flutter/bin/flutter" precache --no-android --no-ios --no-web

# arduino-cli + ESP32 core + libraries
mkdir -p "$HOME/bin"
if [ ! -x "$HOME/bin/arduino-cli" ]; then
  curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR="$HOME/bin" sh
fi
"$HOME/bin/arduino-cli" config init --overwrite
"$HOME/bin/arduino-cli" config add board_manager.additional_urls \
  https://espressif.github.io/arduino-esp32/package_esp32_index.json
"$HOME/bin/arduino-cli" core update-index
"$HOME/bin/arduino-cli" core install "$ESP32_CORE"
"$HOME/bin/arduino-cli" lib install "NimBLE-Arduino@1.4.3"

(cd app && "$HOME/flutter/bin/flutter" pub get)
echo "LoRaChat dev environment ready."
