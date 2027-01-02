// Pure formatting helpers (no widgets) so they're easy to unit-test.

import '../chat/models.dart';
import '../protocol/ble_message.dart';
import '../protocol/frame.dart';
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
/// Single-cell LiPo voltage → percent (fix 8). Resting-voltage curve,
/// straight lines between the points. 4200 mV = full and 3600 mV ≈ 10 %
/// (board v2's LDO starts dropping out there: board_pins.h VBAT_LOW_MV).
int? batteryPercent(int? mv) {
  if (mv == null || mv <= 0) return null;
  const curve = [
    (4200, 100),
    (4100, 90),
    (4000, 79),
    (3900, 66),
    (3800, 51),
    (3750, 41),
    (3700, 30),
    (3650, 20),
    (3600, 10),
    (3500, 3),
    (3300, 0),
  ];
  if (mv >= curve.first.$1) return 100;
  for (var i = 1; i < curve.length; i++) {
    final (hiMv, hiPct) = curve[i - 1];
    final (loMv, loPct) = curve[i];
    if (mv >= loMv) {
      return (loPct + (mv - loMv) * (hiPct - loPct) / (hiMv - loMv)).round();
    }
  }
  return 0;
}

/// "3 h 12 min", "4 min", "12 s" (on-air time, fix 8).
String formatDurationShort(int seconds) {
  if (seconds < 60) return '$seconds s';
  final m = seconds ~/ 60;
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${m % 60} min';
}

const lowBatteryPercent = 15;

String formatAgo(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds}s';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  return '${d.inHours}h';
}

String formatTime(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// The time line of an incoming message (PROTOCOL.md §3.6): always when the
/// sender first sent it and when this phone received it ("sent 21:50 ·
/// received 21:52"), starting with "delayed · " after 2 minutes. A send time on
/// another day gets its date. If the sender's app didn't say when it was sent
/// (older apps), only "received 21:52" is shown.
String formatMessageTimes(ChatMessage m) {
  final sent = m.sentAt;
  if (sent == null || m.delay == null) return 'received ${formatTime(m.at)}';
  // A sender clock ahead of ours would show a send time after the receive
  // time; show the receive time for both instead.
  final shown = sent.isAfter(m.at) ? m.at : sent;
  final sameDay =
      shown.year == m.at.year &&
      shown.month == m.at.month &&
      shown.day == m.at.day;
  final sentText = sameDay
      ? formatTime(shown)
      : '${formatDay(shown)} ${formatTime(shown)}';
  final both = 'sent $sentText · received ${formatTime(m.at)}';
  return m.delayed ? 'delayed · $both' : both;
}

/// "16 Dec".
String formatDay(DateTime t) {
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${t.day} ${months[t.month - 1]}';
}

/// The time line of an outgoing message: the time, plus "heard by N" for a
/// room message members ACKed (PROTOCOL.md §3.9).
/// A DM nobody confirmed yet may be on its way with other people's phones.
String formatOutgoingTimes(ChatMessage m) {
  final time = formatTime(m.at);
  if (m.heardBy > 0) return '$time · heard by ${m.heardBy}';
  if (m.carriedBy > 0 && m.status == DeliveryStatus.transmitted) {
    return '$time · carried by '
        '${m.carriedBy == 1 ? '1 phone' : '${m.carriedBy} phones'}';
  }
  // A relay has it. Only "delivered" says that they do.
  if (m.onNet &&
      (m.status == DeliveryStatus.handed ||
          m.status == DeliveryStatus.transmitted)) {
    return '$time · on the internet';
  }
  return time;
}

String hex4(int v) => v.toRadixString(16).toUpperCase().padLeft(4, '0');

String phonesNearby(int n) => n == 1 ? '1 phone nearby' : '$n phones nearby';

String boardLabel(int nodeId) =>
    nodeId == noBoardId ? 'No board heard' : 'Board ${hex4(nodeId)}';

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

/// "820 B", "1.2 KB".
String formatBytes(int n) =>
    n < 1000 ? '$n B' : '${(n / 1000).toStringAsFixed(1)} KB';

/// LoRa air rate for a SET_RADIO / STATUS code: "9.6 kbps" (PROTOCOL §6.1).
String airRateLabel(int code, [int radio = RadioKind.e220]) {
  final bps = AirRate.bpsFor(radio, code);
  // Non-breaking space: "9.6 kbps" never wraps between number and unit.
  return bps == null ? 'unknown rate' : '${(bps / 100).round() / 10}\u00A0kbps';
}

/// "~4 s", "~1 min 10 s" (rounded up; for estimates).
String formatAbout(Duration d) {
  final s = (d.inMilliseconds / 1000).ceil();
  if (s < 60) return '~$s s';
  return s % 60 == 0 ? '~${s ~/ 60} min' : '~${s ~/ 60} min ${s % 60} s';
}
