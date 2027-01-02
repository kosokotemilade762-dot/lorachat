#!/usr/bin/env bash
# Fix 9 (DECISIONS #81, changed by #135): what may use a network. Fails if:
#   - an analytics / crash reporting / ads / push / cloud SDK is in the app;
#   - network code is anywhere but the offline-map download (lib/map/tile_store_*.dart)
#     and the connection to internet relays (lib/net/relay_socket_io.dart);
#   - Android asks for a network permission other than INTERNET;
#   - the firmware turns WiFi on.
# Usage: tools/check_offline.sh [merged AndroidManifest.xml from a build]
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
# A file that isn't there would look like "nothing found".
for need in app/pubspec.lock app/lib firmware app/android/app/src/main/AndroidManifest.xml; do
  [ -r "$need" ] || { echo "OFFLINE CHECK FAILED: can't read $need"; exit 1; }
done
bad() { echo "OFFLINE CHECK FAILED: $*"; fail=1; }

# 1. No tracking or cloud SDKs, direct or transitive (pubspec.lock). ML Kit (the
#    old QR scanner) sends usage data to Google, so it's banned too (DECISIONS #82).
deny='firebase|crashlytics|sentry|analytics|mixpanel|amplitude|appsflyer|adjust_sdk|onesignal|segment_|bugsnag|datadog|newrelic|google_mobile_ads|appcenter|posthog|supabase|amplify|dio|web_socket|grpc|socket_io|graphql|connectivity|mobile_scanner|google_mlkit|mlkit'
if grep -E "^  [a-z0-9_]+:" app/pubspec.lock | grep -Eio "^  ($deny)[a-z0-9_]*" ; then
  bad "a tracking or network package is in app/pubspec.lock (above)"
fi

# 2. Network code only where the map download and the relay connection live.
allowed='lib/map/tile_store.dart|lib/map/tile_store_io.dart|lib/map/tile_store_web.dart|lib/net/relay_socket_io.dart'
hits=$(cd app && grep -rnE "package:http/|HttpClient|WebSocket|Socket\.connect|RawSocket|Network(Vector)?TileProvider|PmTilesVectorTileProvider|StyleReader|NetworkImage|Image\.network|package:url_launcher" lib | grep -vE "^($allowed):" || true)
if [ -n "$hits" ]; then
  echo "$hits"
  bad "network code outside the map download and the relay connection (above)"
fi
# The relay file opens WebSockets to relays and nothing else.
relay=app/lib/net/relay_socket_io.dart
if [ -f "$relay" ] && grep -nE "package:http/|HttpClient|(^|[^b])Socket\.connect|RawSocket|[^s]ws://|Network(Vector)?TileProvider|PmTilesVectorTileProvider|StyleReader|NetworkImage|Image\.network|package:url_launcher" "$relay"; then
  bad "$relay does more than encrypted WebSockets (above)"
fi
# The map must not fetch tiles while browsing on the phone (saved tiles only).
if grep -nE "Network(Vector)?TileProvider" app/lib/map/tile_store_io.dart; then
  bad "the phone's map provider fetches from the network"
fi

# 3. Android permissions.
check_manifest() {
  local m="$1" perms="${2:-ACCESS_NETWORK_STATE ACCESS_WIFI_STATE CHANGE_WIFI_STATE CHANGE_NETWORK_STATE}"
  for perm in $perms; do
    if grep -q "android.permission.$perm" "$m"; then bad "$m asks for $perm"; fi
  done
}
src=app/android/app/src/main/AndroidManifest.xml
check_manifest "$src"
if grep -q "android.permission.INTERNET" "$src"; then
  # Allowed only with the comment that ties it to the map download.
  grep -B3 "android.permission.INTERNET" "$src" | grep -qi "map" ||
    bad "INTERNET permission without the offline-map comment in $src"
fi
if [ "${1:-}" != "" ]; then
  # A library (likely ML Kit's log uploader, DECISIONS #81) adds the read-only
  # ACCESS_NETWORK_STATE; stripping it can crash that library on Android 14+.
  # Everything else that changes or opens networks stays forbidden.
  if [ -f "$1" ]; then
    check_manifest "$1" "ACCESS_WIFI_STATE CHANGE_WIFI_STATE CHANGE_NETWORK_STATE"
    grep -q "android.permission.ACCESS_NETWORK_STATE" "$1" &&
      echo "note: a library adds ACCESS_NETWORK_STATE (read-only; see DECISIONS #81)"
  else
    bad "merged manifest $1 not found"
  fi
fi

# 4. Firmware never turns WiFi on.
if grep -rnE "#include <WiFi\.h>|WiFi\.(begin|mode|softAP)|esp_wifi_start" firmware --include=*.ino --include=*.cpp --include=*.h; then
  bad "firmware uses WiFi (above)"
fi

if [ $fail -eq 0 ]; then echo "OFFLINE CHECK OK"; fi
exit $fail
