#!/usr/bin/env bash
# Creates the Android release signing key used by CI (run once, in the Codespace).
# Writes files to your HOME folder (NOT the repo), so the key is never committed.
set -euo pipefail
OUT_DIR="$HOME/lorachat-signing"
mkdir -p "$OUT_DIR"
JKS="$OUT_DIR/lorachat-release.jks"
if [ -e "$JKS" ]; then
  echo "Keystore already exists at $JKS — refusing to overwrite."; exit 1
fi
PW="$(openssl rand -base64 24 | tr -d '/+=' | head -c 24)"
keytool -genkeypair -keystore "$JKS" -storetype PKCS12 -alias lorachat \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -storepass "$PW" -keypass "$PW" -dname "CN=LoRaChat" >/dev/null 2>&1
base64 -w0 "$JKS" > "$OUT_DIR/ANDROID_KEYSTORE_BASE64.txt"
printf '%s' "$PW" > "$OUT_DIR/ANDROID_KEYSTORE_PASSWORD.txt"
echo "Done. Files in $OUT_DIR:"
ls -1 "$OUT_DIR"
echo
echo "Next: open each .txt file, and paste its content into a GitHub repo secret with the SAME name."
echo "Then download lorachat-release.jks + the password file and keep them somewhere safe."
