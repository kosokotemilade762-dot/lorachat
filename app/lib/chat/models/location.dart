import 'dart:convert';
import 'dart:math' as math;

import '../../geo/geo.dart';
import 'message.dart';

enum LocationKind { pin, live, sos }

/// The kind of emergency (DECISIONS #92). In a public SOS it travels as text at
/// the start of the note, so older apps still show the SOS.
enum SosType {
  none(''),
  medical('Medical'),
  lost('Lost'),
  unsafe('Unsafe'),
  other('Other');

  const SosType(this.label);
  final String label;

  static SosType of(int code) =>
      code >= 0 && code < values.length ? values[code] : none;

  /// "[Medical] twisted ankle".
  static String tag(SosType t, String note) =>
      t == none ? note : '[${t.label}] $note'.trimRight();

  /// Splits a tagged note back into its type and the note itself.
  static (SosType, String) parse(String note) {
    for (final t in values.skip(1)) {
      final p = '[${t.label}]';
      if (note.startsWith(p)) return (t, note.substring(p.length).trim());
    }
    return (none, note);
  }

  /// Bytes the longest tag takes from the note's 100.
  static const maxTagBytes = 10;
}

/// Whether an SOS really comes from the person it names (PROTOCOL.md §5.13).
enum SosProof {
  /// Not signed, or the signature is wrong.
  none,

  /// Signed, but we don't know their key yet.
  unknown,
  confirmed,

  /// Signed, but with another key than the one we know for them. Either could
  /// be the real one, so it is shown apart from a [confirmed] one.
  disputed,
}

/// A position someone shared in a conversation (PROTOCOL.md §3.6.2).
class SharedLocation {
  SharedLocation({
    required this.kind,
    required this.updatedAt,
    this.point,
    this.accuracyM = 0,
    this.ended = false,
    this.liveUntil,
    this.note = '',
    this.rssi,
    this.approximate = false,
    this.removed = false,
    this.untilStopped = false,
    this.sosId,
    this.safeOwed = false,
    this.proof = SosProof.none,
    this.safeClaimed = false,
    this.signedBy,
    this.via,
    Set<int>? seenBy,
  }) : seenBy = seenBy ?? {};

  /// Private SOS in a group chat: its id, the same for every repeat.
  int? sosId;

  /// Someone's SOS: is it really theirs?
  SosProof proof;

  /// The key that signed a [SosProof.disputed] one.
  List<int>? signedBy;

  /// An "I'm safe" arrived that we can't check, so the SOS stays on.
  bool safeClaimed;

  /// What to say about an SOS from [name] that may not be theirs, or null.
  String? doubtAbout(String name) => ended
      ? null
      : safeClaimed
      ? '"I\'m safe" arrived, but nothing proves $name sent it'
      : switch (proof) {
          SosProof.none =>
            'Not confirmed: anyone could have sent this as $name',
          SosProof.unknown => 'Not confirmed yet that this is $name',
          SosProof.confirmed => null,
          SosProof.disputed =>
            'Signed with another key than the one you know for $name. '
                'It could still be them',
        };

  /// Whose list the latest position came from; null = from the person.
  String? via;

  /// Your own SOS: "I'm safe" hasn't gone out twice yet. Saved, so closing
  /// the app can't leave others looking for you.
  bool safeOwed;

  /// Your own private SOS: who tapped "I see it".
  final Set<int> seenBy;

  /// The SOS type, and the note without its tag.
  SosType get sosType => SosType.parse(note).$1;
  String get plainNote => SosType.parse(note).$2;

  /// "Medical", "Medical: twisted ankle" or just the note (a non-empty SOS note).
  String get sosLine => switch ((sosType, plainNote)) {
    (SosType.none, final n) => '"$n"',
    (final t, '') => t.label,
    (final t, final n) => '${t.label}: "$n"',
  };

  final LocationKind kind;

  /// Live share with no end time: runs until the sender taps Stop
  /// (DECISIONS #83). [liveUntil] is then "ended if no update by" (10 min
  /// after the last update).
  bool untilStopped;

  /// How long an until-stopped share stays live without an update.
  static const untilStoppedStale = Duration(minutes: 10);

  /// Signal strength (dBm) of the latest update we received; null for your own.
  int? rssi;

  /// Your own share, sent snapped to a ~1 km grid (DECISIONS #66).
  bool approximate;

  /// The position was deleted from this phone after the history limit
  /// (Settings → Location history, DECISIONS #66). [point] is null.
  bool removed;

  /// Null only for an SOS sent before the phone had a GPS fix.
  GeoPoint? point;

  /// GPS accuracy in metres (0 = unknown).
  int accuracyM;

  /// Live share stopped, or SOS cancelled ("I'm safe").
  bool ended;

  /// Live shares: when the sender said it ends.
  DateTime? liveUntil;

  /// When the last update arrived (or was sent).
  DateTime updatedAt;

  /// SOS only: the sender's optional note.
  String note;

  /// A live share that's still running, or an SOS that hasn't been cancelled.
  bool isActive(DateTime now) => switch (kind) {
    LocationKind.pin => false,
    LocationKind.live => !ended && (liveUntil?.isAfter(now) ?? false),
    LocationKind.sos => !ended,
  };

  /// Walking pace used to guess how far someone may have gone since their
  /// last update.
  static const walkingMps = 1.4;

  /// The guess stops growing here.
  static const maxDriftM = 2000.0;

  /// How far from [point] they probably are now, in metres: GPS accuracy,
  /// plus walking time since the update for a running live share or SOS
  /// (updates can be missed on a weak link). Pins and ended shares mark a
  /// place, so they don't grow.
  double likelyWithinM(DateTime now) {
    final acc = accuracyM.toDouble();
    if (!isActive(now) || kind == LocationKind.pin) return acc;
    final ageS = math.max(0, now.difference(updatedAt).inSeconds);
    return acc + math.min(ageS * walkingMps, maxDriftM);
  }

  SharedLocation copy() => SharedLocation(
    kind: kind,
    updatedAt: updatedAt,
    point: point,
    accuracyM: accuracyM,
    ended: ended,
    liveUntil: liveUntil,
    note: note,
    rssi: rssi,
    approximate: approximate,
    removed: removed,
    untilStopped: untilStopped,
    sosId: sosId,
    safeOwed: safeOwed,
    proof: proof,
    safeClaimed: safeClaimed,
    signedBy: signedBy,
    via: via,
    seenBy: Set.of(seenBy),
  );

  Map<String, Object?> toJson() => {
    'k': kind.name,
    'u': updatedAt.millisecondsSinceEpoch,
    if (point != null) 'la': point!.lat,
    if (point != null) 'lo': point!.lon,
    'a': accuracyM,
    'e': ended,
    if (liveUntil != null) 'lu': liveUntil!.millisecondsSinceEpoch,
    if (note.isNotEmpty) 'n': note,
    if (rssi != null) 'r': rssi,
    if (approximate) 'ap': true,
    if (removed) 'rm': true,
    if (untilStopped) 'us': true,
    if (sosId != null) 'si': sosId,
    if (safeOwed) 'so': true,
    if (proof != SosProof.none) 'pf': proof.name,
    if (signedBy != null) 'sk': base64Encode(signedBy!),
    if (safeClaimed) 'sc': true,
    if (via != null) 'v': via,
    if (seenBy.isNotEmpty) 'sb': seenBy.toList(),
  };

  static SharedLocation? fromJson(Map<String, Object?> j) {
    final kind = LocationKind.values.asNameMap()[j['k']];
    if (kind == null) return null;
    final la = j['la'] as num?;
    final lo = j['lo'] as num?;
    final lu = j['lu'] as int?;
    return SharedLocation(
      kind: kind,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(j['u'] as int? ?? 0),
      point: la == null || lo == null
          ? null
          : GeoPoint(la.toDouble(), lo.toDouble()),
      accuracyM: j['a'] as int? ?? 0,
      ended: j['e'] == true,
      liveUntil: lu == null ? null : DateTime.fromMillisecondsSinceEpoch(lu),
      note: j['n'] as String? ?? '',
      rssi: j['r'] as int?,
      approximate: j['ap'] == true,
      removed: j['rm'] == true,
      untilStopped: j['us'] == true,
      sosId: j['si'] as int?,
      safeOwed: j['so'] == true,
      proof: SosProof.values.asNameMap()[j['pf']] ?? SosProof.none,
      safeClaimed: j['sc'] == true,
      signedBy: switch (j['sk']) {
        final String key => base64Decode(key),
        _ => null,
      },
      via: j['v'] as String?,
      seenBy: (j['sb'] as List?)?.cast<int>().toSet(),
    );
  }

  /// The text stored with the message (chat list preview, notifications).
  static String previewText(LocationKind kind) => switch (kind) {
    LocationKind.pin => '📍 Location',
    LocationKind.live => '📍 Live location',
    LocationKind.sos => '🆘 SOS',
  };
}

/// Where someone was last seen on the map, from any conversation.
class PersonLocation {
  const PersonLocation({
    required this.userId,
    required this.name,
    required this.conversationId,
    required this.message,
  });
  final int userId;
  final String name;

  /// Where it was shared (to open the chat from the map).
  final String conversationId;
  final ChatMessage message;
  SharedLocation get location => message.location!;
}
