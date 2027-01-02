part of 'payloads.dart';

// Marks on the map (PROTOCOL.md §3.6.5, DECISIONS #122).

const int maxPlaceNameBytes = 24;

/// What a phone keeps per room.
const int maxPlaces = 30;
const int maxRemovedPlaces = 15;

/// What a place is, by its code on the air.
enum PlaceType {
  other('Something else'),
  bathroom('Bathroom'),
  water('Water'),
  food('Food'),
  parking('Parking'),
  meetUp('Meet-up'),
  firstAid('First aid'),
  exit('Exit');

  const PlaceType(this.label);
  final String label;

  int get code => index;

  /// Codes this version doesn't know show as [other].
  static PlaceType of(int code) =>
      code >= 0 && code < values.length ? values[code] : other;
}

/// One version of one place.
class PlaceBody extends ExtBody {
  const PlaceBody({
    required this.id,
    required this.by,
    required this.at,
    required this.latE7,
    required this.lonE7,
    required this.type,
    required this.here,
    this.meetAt = 0,
    this.name = '',
  });

  /// The same for every version of this place.
  final int id;

  /// Who made this version, and when (unix seconds). Whoever sends a copy to
  /// somebody who missed it leaves both alone.
  final int by;
  final int at;
  final int latE7;
  final int lonE7;

  /// [PlaceType] code, also one we don't know: a copy must not change it.
  final int type;

  /// False: removed.
  final bool here;

  /// Meet-ups: when, in unix seconds; 0 = no time.
  final int meetAt;
  final String name;

  @override
  int get sub => 13;

  static const _header = 26;

  static PlaceBody _decode(Uint8List b) {
    if (b.length < _header) _bad('place length ${b.length}');
    if (b.length - _header > maxPlaceNameBytes) _bad('place name too long');
    final lat = _readI32(b, 12);
    final lon = _readI32(b, 16);
    _checkPosition(lat, lon);
    final at = readU32(b, 8);
    if (at == 0) _bad('place without a time');
    return PlaceBody(
      id: readU32(b, 0),
      by: readU32(b, 4),
      at: at,
      latE7: lat,
      lonE7: lon,
      type: b[20],
      here: ExtBody._flag(b[21], 'place state'),
      meetAt: readU32(b, 22),
      name: _utf8Strict(b.sublist(_header)),
    );
  }

  @override
  void _write(BytesBuilder out) {
    _checkPosition(latE7, lonE7);
    if (at == 0) _bad('place without a time');
    if (type < 0 || type > 255) _bad('place type $type');
    final n = utf8.encode(name);
    if (n.length > maxPlaceNameBytes) _bad('place name too long');
    writeU32(out, id);
    writeU32(out, by);
    writeU32(out, at);
    _writeI32(out, latE7);
    _writeI32(out, lonE7);
    out
      ..addByte(type)
      ..addByte(here ? 1 : 0);
    writeU32(out, meetAt);
    out.add(n);
  }

  @override
  String toString() =>
      'Place($id, $by, $at, $latE7, $lonE7, $type, $here, $meetAt, $name)';
}

/// Names one version of a place in 24 bits (FNV-1a, folded).
int placeVersionHash({required int id, required int at, required int by}) {
  final b = BytesBuilder();
  writeU32(b, id);
  writeU32(b, at);
  writeU32(b, by);
  var h = 0x811C9DC5;
  for (final x in b.toBytes()) {
    h ^= x;
    // h * 0x01000193 in two steps: in one, the web preview would round it.
    h = (h * 0x193 + (h & 0xFF) * 0x1000000) & 0xFFFFFFFF;
  }
  return (h & 0xFFFFFF) ^ (h >> 24);
}

/// "Here is what I have, send me the rest."
class PlacesReqBody extends ExtBody {
  const PlacesReqBody(this.versions);

  /// [placeVersionHash] of everything the sender keeps for this room.
  final List<int> versions;

  static const maxVersions = maxPlaces + maxRemovedPlaces;

  @override
  int get sub => 14;

  static PlacesReqBody _decode(Uint8List b) {
    if (b.length % 3 != 0 || b.length > maxVersions * 3) {
      _bad('places request length ${b.length}');
    }
    return PlacesReqBody([
      for (var i = 0; i < b.length; i += 3)
        (b[i] << 16) | (b[i + 1] << 8) | b[i + 2],
    ]);
  }

  @override
  void _write(BytesBuilder out) {
    if (versions.length > maxVersions) _bad('places request too long');
    for (final v in versions) {
      out
        ..addByte((v >> 16) & 0xFF)
        ..addByte((v >> 8) & 0xFF)
        ..addByte(v & 0xFF);
    }
  }

  @override
  String toString() => 'PlacesReq($versions)';
}
