part of 'payloads.dart';

// EXTENDED bodies (PROTOCOL.md §3.6.3, DECISIONS #91).

const int maxPollQuestionBytes = 60;
const int maxPollChoiceBytes = 20;
const int minPollChoices = 2;
const int maxPollChoices = 4;
const int maxBioBytes = 80;
const int profileCodeLength = 8;

/// Message effects, by their code on the air.
enum MessageEffect {
  none(0, 'None'),
  slam(1, 'Slam'),
  loud(2, 'Loud'),
  gentle(3, 'Gentle'),
  hidden(4, 'Hidden until tapped'),
  confetti(5, 'Confetti'),
  fireworks(6, 'Fireworks'),
  lasers(7, 'Lasers');

  const MessageEffect(this.code, this.label);
  final int code;
  final String label;

  static const urgentCode = 15;

  /// Fills the whole screen: not in #mesh.
  bool get fullScreen => index >= confetti.index;

  /// Codes this version doesn't know show as a normal message.
  static MessageEffect of(int code) =>
      code >= 0 && code < values.length ? values[code] : none;
}

/// How long a message stays after it's read, by its code on the air.
enum DisappearTimer {
  off(Duration.zero, 'Off'),
  fiveMinutes(Duration(minutes: 5), '5 minutes'),
  hour(Duration(hours: 1), '1 hour'),
  eightHours(Duration(hours: 8), '8 hours'),
  day(Duration(hours: 24), '24 hours'),
  week(Duration(days: 7), '7 days');

  const DisappearTimer(this.duration, this.label);
  final Duration duration;
  final String label;

  static const maxCode = 5;
  static DisappearTimer of(int code) =>
      code >= 0 && code <= maxCode ? values[code] : off;
}

/// One EXTENDED body (all but the rich texts, which are ordinary messages).
sealed class ExtBody {
  const ExtBody();
  int get sub;
  void _write(BytesBuilder out);

  static ExtBody _decode(int sub, Uint8List b) => switch (sub) {
    3 => PinBody._decode(b),
    4 => TimerBody._decode(b),
    5 => PollBody._decode(b),
    6 => VoteBody._decode(b),
    7 => PollCloseBody._decode(b),
    8 => GroupSosBody._decode(b),
    9 => SosSeenBody._decode(b),
    10 => ProfileReqBody._decode(b),
    11 => ProfileBody._decode(b),
    12 => FindReqBody._decode(b),
    13 => PlaceBody._decode(b),
    14 => PlacesReqBody._decode(b),
    15 => HistReqBody._decode(b),
    16 => HistMsgBody._decode(b),
    17 => PhotoInfoBody._decode(b),
    _ => _bad('unknown extended sub-type $sub'),
  };

  static void _length(Uint8List b, int want, String what) {
    if (b.length != want) _bad('$what length ${b.length}');
  }

  static bool _flag(int v, String what) {
    if (v > 1) _bad('$what $v');
    return v == 1;
  }
}

class PinBody extends ExtBody {
  const PinBody({required this.ref, required this.on});
  final int ref;
  final bool on;
  @override
  int get sub => 3;

  static PinBody _decode(Uint8List b) {
    ExtBody._length(b, 5, 'pin');
    return PinBody(ref: readU32(b, 0), on: ExtBody._flag(b[4], 'pin'));
  }

  @override
  void _write(BytesBuilder out) {
    writeU32(out, ref);
    out.addByte(on ? 1 : 0);
  }

  @override
  String toString() => 'Pin($ref, $on)';
}

class TimerBody extends ExtBody {
  const TimerBody(this.timer);
  final int timer;
  @override
  int get sub => 4;

  static TimerBody _decode(Uint8List b) {
    ExtBody._length(b, 1, 'timer');
    if (b[0] > DisappearTimer.maxCode) _bad('timer ${b[0]}');
    return TimerBody(b[0]);
  }

  @override
  void _write(BytesBuilder out) {
    if (timer < 0 || timer > DisappearTimer.maxCode) _bad('timer $timer');
    out.addByte(timer);
  }

  @override
  String toString() => 'Timer($timer)';
}

class PollBody extends ExtBody {
  const PollBody({required this.question, required this.choices});
  final String question;
  final List<String> choices;
  @override
  int get sub => 5;

  static PollBody _decode(Uint8List b) {
    if (b.isEmpty) _bad('empty poll');
    final n = b[0];
    if (n < minPollChoices || n > maxPollChoices) _bad('poll choices $n');
    var o = 1;
    String next(int max) {
      if (o >= b.length) _bad('poll cut short');
      final len = b[o++];
      if (len < 1 || len > max || o + len > b.length) _bad('poll text $len');
      final s = _utf8Strict(b.sublist(o, o + len));
      o += len;
      return s;
    }

    final question = next(maxPollQuestionBytes);
    final choices = [for (var i = 0; i < n; i++) next(maxPollChoiceBytes)];
    if (o != b.length) _bad('bytes after the poll');
    return PollBody(question: question, choices: choices);
  }

  @override
  void _write(BytesBuilder out) {
    if (choices.length < minPollChoices || choices.length > maxPollChoices) {
      _bad('poll choices ${choices.length}');
    }
    out.addByte(choices.length);
    void text(String s, int max) {
      final t = utf8.encode(s);
      if (t.isEmpty || t.length > max) _bad('poll text ${t.length}');
      out
        ..addByte(t.length)
        ..add(t);
    }

    text(question, maxPollQuestionBytes);
    for (final c in choices) {
      text(c, maxPollChoiceBytes);
    }
  }

  @override
  String toString() => 'Poll($question, $choices)';
}

class VoteBody extends ExtBody {
  const VoteBody({required this.poll, required this.choice});
  final int poll;
  final int choice;
  @override
  int get sub => 6;

  static VoteBody _decode(Uint8List b) {
    ExtBody._length(b, 5, 'vote');
    if (b[4] >= maxPollChoices) _bad('vote ${b[4]}');
    return VoteBody(poll: readU32(b, 0), choice: b[4]);
  }

  @override
  void _write(BytesBuilder out) {
    if (choice < 0 || choice >= maxPollChoices) _bad('vote $choice');
    writeU32(out, poll);
    out.addByte(choice);
  }

  @override
  String toString() => 'Vote($poll, $choice)';
}

class PollCloseBody extends ExtBody {
  const PollCloseBody({required this.poll, required this.counts});
  final int poll;

  /// Votes per choice as the poll's sender counted them (at most 255 each).
  final List<int> counts;
  @override
  int get sub => 7;

  static PollCloseBody _decode(Uint8List b) {
    ExtBody._length(b, 4 + maxPollChoices, 'poll close');
    return PollCloseBody(poll: readU32(b, 0), counts: b.sublist(4).toList());
  }

  @override
  void _write(BytesBuilder out) {
    writeU32(out, poll);
    for (var i = 0; i < maxPollChoices; i++) {
      out.addByte(i < counts.length ? counts[i].clamp(0, 255) : 0);
    }
  }

  @override
  String toString() => 'Close($poll, $counts)';
}

class GroupSosBody extends ExtBody {
  const GroupSosBody({
    required this.sosId,
    required this.sos,
    this.type = 0,
    this.note = '',
  });

  /// The same for every repeat of one SOS.
  final int sosId;
  final SosBody sos;

  /// SosType code; 0 = not given.
  final int type;
  final String note;
  @override
  int get sub => 8;

  static const _header = 15;

  static GroupSosBody _decode(Uint8List b) {
    if (b.length < _header) _bad('group sos length ${b.length}');
    if (b.length - _header > maxSosNoteBytes) _bad('group sos note');
    final lat = _readI32(b, 4);
    final lon = _readI32(b, 8);
    final unknown = lat == positionUnknownE7;
    if (unknown != (lon == positionUnknownE7)) _bad('half-unknown position');
    if (!unknown) _checkPosition(lat, lon);
    return GroupSosBody(
      sosId: readU32(b, 0),
      sos: SosBody(
        latE7: unknown ? null : lat,
        lonE7: unknown ? null : lon,
        accuracy: b[12],
        active: ExtBody._flag(b[13], 'group sos state'),
      ),
      type: b[14],
      note: _utf8Strict(b.sublist(_header)),
    );
  }

  @override
  void _write(BytesBuilder out) {
    if ((sos.latE7 == null) != (sos.lonE7 == null)) {
      _bad('half-unknown position');
    }
    if (sos.hasPosition) _checkPosition(sos.latE7!, sos.lonE7!);
    final n = utf8.encode(note);
    if (n.length > maxSosNoteBytes) _bad('group sos note too long');
    writeU32(out, sosId);
    _writeI32(out, sos.latE7 ?? positionUnknownE7);
    _writeI32(out, sos.lonE7 ?? positionUnknownE7);
    out
      ..addByte(sos.accuracy.clamp(0, 255))
      ..addByte(sos.active ? 1 : 0)
      ..addByte(type)
      ..add(n);
  }

  @override
  String toString() =>
      'GroupSos($sosId, ${sos.latE7}, ${sos.lonE7}, ${sos.accuracy}, '
      '${sos.active}, $type, $note)';
}

class SosSeenBody extends ExtBody {
  const SosSeenBody({required this.toUser, required this.sosId});
  final int toUser;
  final int sosId;
  @override
  int get sub => 9;

  static SosSeenBody _decode(Uint8List b) {
    ExtBody._length(b, 8, 'sos seen');
    return SosSeenBody(toUser: readU32(b, 0), sosId: readU32(b, 4));
  }

  @override
  void _write(BytesBuilder out) {
    writeU32(out, toUser);
    writeU32(out, sosId);
  }

  @override
  String toString() => 'Seen($toUser, $sosId)';
}

/// "I'm looking for you": asks someone who shares live here for more frequent
/// positions for a while (PROTOCOL.md §3.6.3).
class FindReqBody extends ExtBody {
  const FindReqBody(this.toUser);
  final int toUser;
  @override
  int get sub => 12;

  static FindReqBody _decode(Uint8List b) {
    ExtBody._length(b, 4, 'find request');
    return FindReqBody(readU32(b, 0));
  }

  @override
  void _write(BytesBuilder out) => writeU32(out, toUser);

  @override
  String toString() => 'Find($toUser)';
}

class ProfileReqBody extends ExtBody {
  const ProfileReqBody({
    required this.code,
    this.haveVersion = 0,
    this.wantPic = false,
  });

  /// From their QR code: proves you scanned it.
  final Uint8List code;

  /// The profile version you have; 0 = none.
  final int haveVersion;
  final bool wantPic;
  @override
  int get sub => 10;

  static ProfileReqBody _decode(Uint8List b) {
    ExtBody._length(b, profileCodeLength + 3, 'profile request');
    return ProfileReqBody(
      code: Uint8List.fromList(b.sublist(0, profileCodeLength)),
      haveVersion: readU16(b, profileCodeLength),
      wantPic: ExtBody._flag(b[profileCodeLength + 2], 'want picture'),
    );
  }

  @override
  void _write(BytesBuilder out) {
    if (code.length != profileCodeLength) _bad('profile code length');
    out.add(code);
    writeU16(out, haveVersion);
    out.addByte(wantPic ? 1 : 0);
  }

  @override
  String toString() => 'ProfileReq($code, $haveVersion, $wantPic)';
}

class ProfileBody extends ExtBody {
  const ProfileBody({
    required this.version,
    required this.avatar,
    this.pic = 0,
    this.bio = '',
  });

  /// 1–65535, goes up with every change.
  final int version;

  /// Character, color, face, accessory: one byte each, first one highest.
  final int avatar;

  /// 0 = no picture; else a number that changes with the picture.
  final int pic;
  final String bio;
  @override
  int get sub => 11;

  static ProfileBody _decode(Uint8List b) {
    if (b.length < 7) _bad('profile length ${b.length}');
    if (b.length - 7 > maxBioBytes) _bad('bio too long');
    final version = readU16(b, 0);
    if (version == 0) _bad('profile version 0');
    return ProfileBody(
      version: version,
      avatar: readU32(b, 2),
      pic: b[6],
      bio: _utf8Strict(b.sublist(7)),
    );
  }

  @override
  void _write(BytesBuilder out) {
    final t = utf8.encode(bio);
    if (version < 1 || version > 0xFFFF) _bad('profile version $version');
    if (t.length > maxBioBytes) _bad('bio too long');
    writeU16(out, version);
    writeU32(out, avatar);
    out
      ..addByte(pic)
      ..add(t);
  }

  @override
  String toString() => 'Profile($version, $avatar, $pic, $bio)';
}
