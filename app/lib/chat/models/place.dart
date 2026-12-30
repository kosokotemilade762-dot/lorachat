import 'dart:math' as math;

import '../../geo/geo.dart';
import '../../protocol/payloads.dart';

/// A mark on the map that a whole group sees (DECISIONS #122). Every change
/// makes a new version; the newest one counts.
typedef Place = PlaceBody;

extension PlaceInfo on PlaceBody {
  PlaceType get kind => PlaceType.of(type);
  GeoPoint get point => GeoPoint.fromE7(latE7, lonE7);
  int get versionHash => placeVersionHash(id: id, at: at, by: by);
  DateTime get changedAt => DateTime.fromMillisecondsSinceEpoch(at * 1000);

  /// What to call it: its name, or what it is.
  String get label => name.isEmpty ? kind.label : name;

  /// When to meet, for a meet-up with a time.
  DateTime? get meetTime => kind != PlaceType.meetUp || meetAt == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(meetAt * 1000);

  /// "21:30", "tomorrow at 00:15", or null for anything but a meet-up with
  /// a time.
  String? meetText(DateTime now) => switch (meetTime) {
    null => null,
    final t => dayAndClock(t, now),
  };

  /// Whether this version replaces [other]. Every phone decides the same, so
  /// the order in which they hear things doesn't matter.
  bool beats(PlaceBody other) =>
      at != other.at ? at > other.at : by > other.by;

  /// The same place [here] or removed, as changed by [by] at [now] (unix
  /// seconds): always newer than this version.
  PlaceBody changed({required bool here, required int by, required int now}) =>
      PlaceBody(
        id: id,
        by: by,
        at: math.max(now, at + 1),
        latE7: latE7,
        lonE7: lonE7,
        type: type,
        here: here,
        meetAt: meetAt,
        name: name,
      );

  List<Object> toJson() => [
    id,
    by,
    at,
    latE7,
    lonE7,
    type,
    here ? 1 : 0,
    meetAt,
    name,
  ];
}

PlaceBody placeFromJson(List<Object?> j) => PlaceBody(
  id: j[0]! as int,
  by: j[1]! as int,
  at: j[2]! as int,
  latE7: j[3]! as int,
  lonE7: j[4]! as int,
  type: j[5]! as int,
  here: j[6] == 1,
  meetAt: j[7]! as int,
  name: j[8]! as String,
);

/// "21:30" today, else "tomorrow at 00:15" or with the date.
String dayAndClock(DateTime t, DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  final clock = '${two(t.hour)}:${two(t.minute)}';
  // Noon to noon, so a night with 23 or 25 hours doesn't matter.
  final days = DateTime(t.year, t.month, t.day, 12)
      .difference(DateTime(now.year, now.month, now.day, 12))
      .inHours;
  return switch ((days / 24).round()) {
    0 => clock,
    1 => 'tomorrow at $clock',
    -1 => 'yesterday at $clock',
    _ => '${t.year}-${two(t.month)}-${two(t.day)} at $clock',
  };
}

/// The order that decides what a phone keeps: the same on all of them.
int newestPlaceFirst(PlaceBody a, PlaceBody b) => a.at != b.at
    ? b.at.compareTo(a.at)
    : a.by != b.by
    ? b.by.compareTo(a.by)
    : b.id.compareTo(a.id);

/// A place on the map, and the group it belongs to.
class GroupPlace {
  const GroupPlace(this.conversationId, this.groupName, this.place);
  final String conversationId;
  final String groupName;
  final Place place;
}
