// Pure formatting helpers (no widgets) so they're easy to unit-test.

import '../theme/app_motion.dart';

/// LoRa RSSI (dBm) -> 0..4 bars. 0 when nothing heard for [staleAfter].
/// The E220 at 2.4 kbps hears down to about -124 dBm.
int rssiLevel(
  int? rssi,
  DateTime? heardAt,
  DateTime now, {
  Duration staleAfter = AppMotion.signalStaleAfter,
}) {
  if (rssi == null || heardAt == null) return 0;
  if (now.difference(heardAt) > staleAfter) return 0;
  if (rssi >= -80) return 4;
  if (rssi >= -95) return 3;
  if (rssi >= -105) return 2;
  if (rssi >= -115) return 1;
  return 0;
}

/// Single-cell Li-ion estimate (3.30 V empty .. 4.15 V full), linear.
int? batteryPercent(int? mv) {
  if (mv == null || mv <= 0) return null;
  return (((mv - 3300) / (4150 - 3300)) * 100).round().clamp(0, 100);
}

const lowBatteryPercent = 15;

String formatAgo(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds}s';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  return '${d.inHours}h';
}

String formatTime(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String hex4(int v) => v.toRadixString(16).toUpperCase().padLeft(4, '0');

/// "just now", "3 min ago", "2 h ago" for shared locations.
String formatLocationAge(DateTime at, DateTime now) {
  final d = now.difference(at);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  return '${d.inHours} h ago';
}

/// Minutes left on a live share: "43 min left", "1 h 5 min left".
String formatTimeLeft(Duration d) {
  final m = (d.inSeconds / 60).ceil().clamp(0, 9999);
  if (m < 60) return '$m min left';
  return m % 60 == 0 ? '${m ~/ 60} h left' : '${m ~/ 60} h ${m % 60} min left';
}
