#!/usr/bin/env bash
# Downloads the ESRGAN ×4 super-resolution model (TensorFlow Lite, ~5 MB,
# 50×50 → 200×200, Apache-2.0) into app/assets/models/esrgan.tflite.
# Used by the image enhancer (DECISIONS #87). CI runs this before building
# the app; the model is not committed to git.
#
# Without the model the app still builds and the enhancer falls back to the
# classic (non-AI) path.
set -euo pipefail

cd "$(dirname "$0")/.."
dest="app/assets/models/esrgan.tflite"
if [[ -s "$dest" ]]; then
  echo "Model already present: $dest"
  exit 0
fi

urls=(
  "https://www.kaggle.com/api/v1/models/kaggle/esrgan-tf2/tfLite/esrgan-tf2/1/download"
  "https://www.kaggle.com/models/kaggle/esrgan-tf2/TfLite/esrgan-tf2/1/download/"
  "https://tfhub.dev/captain-pool/lite-model/esrgan-tf2/1?lite-format=tflite"
)

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for url in "${urls[@]}"; do
  echo "Trying $url"
  if ! curl -fsSL --retry 3 -o "$tmp/download" "$url"; then
    continue
  fi
  # Kaggle serves a .tar.gz with 1.tflite inside; TF Hub serves the raw file.
  if gzip -t "$tmp/download" 2>/dev/null; then
    mkdir -p "$tmp/x"
    tar -xzf "$tmp/download" -C "$tmp/x" || continue
    found="$(find "$tmp/x" -name '*.tflite' | head -n 1)"
    [[ -n "$found" ]] || continue
    mv "$found" "$tmp/model.tflite"
  else
    mv "$tmp/download" "$tmp/model.tflite"
  fi
  # A TFLite flatbuffer has the identifier "TFL3" at byte 4.
  if [[ "$(head -c 8 "$tmp/model.tflite" | tail -c 4)" == "TFL3" ]] &&
     [[ "$(wc -c < "$tmp/model.tflite")" -gt 1000000 ]]; then
    mkdir -p "$(dirname "$dest")"
    mv "$tmp/model.tflite" "$dest"
    echo "Saved $dest ($(wc -c < "$dest") bytes)"
    exit 0
  fi
  echo "Not a valid TFLite model, trying the next source"
done

echo "Could not download the ESRGAN model" >&2
exit 1
