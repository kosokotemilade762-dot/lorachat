import 'dart:typed_data';

import 'crc16.dart';
import 'payloads.dart';

typedef ListedPosition = ({int user, int latE7, int lonE7, int ageS});

/// The live positions of several members of a room in one frame, before
/// encryption (PROTOCOL.md §3.11). Whole numbers only, so that every phone
/// gets the same bytes.
class LocationList {
  const LocationList({
    required this.writer,
    required this.sentAt,
    required this.latE7,
    required this.lonE7,
    required this.people,
  });

  final int writer;
  final int sentAt;

  /// The start point; each person is an offset from it.
  final int latE7;
  final int lonE7;
  final List<ListedPosition> people;

  static const maxPeople = 16;

  /// 180 x 10^-7 degrees: about 2 m north-south.
  static const step = 180;
  static const maxSteps = 2047;
  static const _ageStep = 5;
  static const _head = 16;
  static const _each = 8;

  static int _steps(int d) {
    final n = (d.abs() + step ~/ 2) ~/ step;
    return d < 0 ? -n : n;
  }

  /// Whether somebody there fits in a list that starts at [latE7], [lonE7].
  static bool inRange(int latE7, int lonE7, ListedPosition p) {
    final lat = _steps(p.latE7 - latE7);
    final lon = _steps(p.lonE7 - lonE7);
    return lat.abs() <= maxSteps &&
        lon.abs() <= maxSteps &&
        // Rounding must not carry anybody over a pole or the date line.
        (latE7 + lat * step).abs() <= maxLatE7 &&
        (lonE7 + lon * step).abs() <= maxLonE7;
  }

  static LocationList decode(Uint8List b) {
    final n = (b.length - _head) ~/ _each;
    if (n < 1 || n > maxPeople || b.length != _head + n * _each) {
      _bad('length ${b.length}');
    }
    final lat = readU32(b, 8).toSigned(32);
    final lon = readU32(b, 12).toSigned(32);
    _check(lat, lon);
    final people = <ListedPosition>[];
    for (var o = _head; o < b.length; o += _each) {
      final user = readU32(b, o);
      final packed = (b[o + 4] << 16) | (b[o + 5] << 8) | b[o + 6];
      final dLat = (packed >> 12).toSigned(12);
      final dLon = (packed & 0xFFF).toSigned(12);
      if (dLat < -maxSteps || dLon < -maxSteps) _bad('offset');
      if (people.any((p) => p.user == user)) _bad('$user is there twice');
      final p = (
        user: user,
        latE7: lat + dLat * step,
        lonE7: lon + dLon * step,
        ageS: b[o + 7] * _ageStep,
      );
      _check(p.latE7, p.lonE7);
      people.add(p);
    }
    return LocationList(
      writer: readU32(b, 0),
      sentAt: readU32(b, 4),
      latE7: lat,
      lonE7: lon,
      people: people,
    );
  }

  Uint8List encode() {
    if (people.isEmpty || people.length > maxPeople) {
      _bad('${people.length} people');
    }
    _check(latE7, lonE7);
    if ({for (final p in people) p.user}.length != people.length) {
      _bad('somebody is there twice');
    }
    final out = BytesBuilder(copy: false);
    writeU32(out, writer);
    writeU32(out, sentAt);
    writeU32(out, latE7.toUnsigned(32));
    writeU32(out, lonE7.toUnsigned(32));
    for (final p in people) {
      _check(p.latE7, p.lonE7);
      if (!inRange(latE7, lonE7, p)) _bad('${p.user} is too far away');
      final packed =
          (_steps(p.latE7 - latE7).toUnsigned(12) << 12) |
          _steps(p.lonE7 - lonE7).toUnsigned(12);
      writeU32(out, p.user);
      out
        ..addByte(packed >> 16)
        ..addByte((packed >> 8) & 0xFF)
        ..addByte(packed & 0xFF)
        ..addByte((p.ageS ~/ _ageStep).clamp(0, 255));
    }
    return out.toBytes();
  }

  static void _check(int lat, int lon) {
    if (lat.abs() > maxLatE7 || lon.abs() > maxLonE7) _bad('position');
  }

  static Never _bad(String why) =>
      throw PayloadFormatException('location list: $why');
}
