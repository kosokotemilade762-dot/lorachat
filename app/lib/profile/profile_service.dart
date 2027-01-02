import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../chat/models.dart';
import '../media/image_shrink.dart';
import '../protocol/image_payloads.dart';
import '../protocol/payloads.dart';
import 'avatar_code.dart';

/// Your profile (avatar, picture, bio) and other people's (DECISIONS #93).
///
/// Nobody gets yours by asking alone: they need the random code in your QR.
/// The person who scanned asks; the other side only ever answers, so an
/// unscanned stranger never costs any airtime.
class ProfileService extends ChangeNotifier {
  ProfileService({required this.store, required this.service, Random? random})
    : _rng = random ?? Random.secure() {
    service
      ..onProfileRequest = _onRequest
      ..onProfile = _onProfile
      ..onPeerHeard = _onPeerHeard
      ..onProfilePicture = _onPicture
      ..wantsProfileFrom = _wantsPicture;
  }

  final ChatStore store;
  final ChatService service;
  final Random _rng;

  static const settingKey = 'profile';
  static const _myPicture = 'pic:me';
  static String pictureKey(int userId) => 'pic:$userId';

  /// An update goes to each person at most this often.
  static const updateEvery = Duration(hours: 1);

  /// Ask again for something that didn't arrive, and answer the same person
  /// again, no sooner than this.
  static const askEvery = Duration(minutes: 10);
  static const answerEvery = Duration(seconds: 30);

  AvatarCode? _avatar;
  String _bio = '';
  int _pic = 0;
  int _version = 1;
  late Uint8List _code;

  /// The avatar you built, or the one drawn from your id.
  AvatarCode get avatar => _avatar ?? AvatarCode.fromUserId(store.me.userId);
  String get bio => _bio;
  Uint8List? get picture => _pic == 0 ? null : store.blob(_myPicture);
  int get version => _version;

  /// Loads your profile, or makes a new code on first run.
  void load(Map<String, String> saved) {
    final s = saved[settingKey];
    final j = s == null ? null : jsonDecode(s) as Map<String, Object?>;
    if (j == null) {
      _code = _newCode();
      _save();
    } else {
      final a = j['a'] as int?;
      _avatar = a == null ? null : AvatarCode.of(a);
      _bio = j['b'] as String? ?? '';
      _pic = j['p'] as int? ?? 0;
      _version = j['v'] as int? ?? 1;
      _code = base64Decode(j['c']! as String);
    }
    service.profileCode = _code;
  }

  Uint8List _newCode() => Uint8List.fromList(
    List.generate(profileCodeLength, (_) => _rng.nextInt(256)),
  );

  void _save() {
    // In order with the people saved before it: if the app dies halfway
    // through [resetCode], the old code is still the one in use.
    store.saveSetting(
      settingKey,
      jsonEncode({
        if (_avatar != null) 'a': _avatar!.code,
        'b': _bio,
        'p': _pic,
        'v': _version,
        'c': base64Encode(_code),
      }),
    );
  }

  void _changed() {
    _version = _version % 0xFFFF + 1; // 1–65535, never 0
    _save();
    notifyListeners();
  }

  void setAvatar(AvatarCode a) {
    if (a == avatar && _avatar != null) return;
    _avatar = a;
    _changed();
  }

  /// Bios over [maxBioBytes] are refused (the field already limits them).
  void setBio(String bio) {
    final b = bio.trim();
    if (b == _bio || utf8.encode(b).length > maxBioBytes) return;
    _bio = b;
    _changed();
  }

  Thumbnail? _thumb;

  void setPicture(Thumbnail? t) {
    if (t == null && _pic == 0) return;
    _thumb = t;
    store.setBlob(_myPicture, t?.bytes);
    _pic = t == null ? 0 : _nextPic;
    if (t != null) _lastPic = _pic;
    _changed();
  }

  late int _lastPic = _pic;
  int get _nextPic => max(_lastPic, _pic) % 0xFF + 1;

  /// A new QR code: photos of the old one stop working, and people who
  /// scanned it keep what they have but get no updates.
  void resetCode() {
    _code = _newCode();
    service.profileCode = _code;
    for (final p in store.peers.where((p) => p.scannedMe).toList()) {
      p
        ..scannedMe = false
        ..sentVersion = 0;
      store.savePeer(p);
    }
    _save();
    notifyListeners();
  }

  // -------------------------------------------------------------- pictures

  Uint8List? pictureOf(int userId) {
    if (userId == store.me.userId) return picture;
    final p = store.peer(userId);
    return p == null || p.pic == 0 ? null : store.blob(pictureKey(userId));
  }

  AvatarCode avatarOf(int userId) {
    if (userId == store.me.userId) return avatar;
    final a = store.peer(userId)?.avatar;
    return a == null ? AvatarCode.fromUserId(userId) : AvatarCode.of(a);
  }

  // ------------------------------------------------- asking for a profile

  final Map<int, DateTime> _asked = {};

  /// Pictures that came before the profile that numbers them.
  final Set<int> _early = {};

  bool _missing(Peer p) =>
      p.profileVersion == 0 || (p.pic != 0 && p.picHave != p.pic);

  void _onPeerHeard(Peer p) {
    if (p.blocked) return;
    final now = service.link.now();
    final code = p.profileCode;
    if (code != null && _missing(p)) {
      final last = _asked[p.userId];
      if (last == null || now.difference(last) >= askEvery) {
        _asked[p.userId] = now;
        service.sendExtTo(
          p,
          ProfileReqBody(
            code: base64Url.decode(code),
            haveVersion: p.profileVersion,
            wantPic: true,
          ),
        );
      }
    }
    final sent = p.sentAt;
    if (p.scannedMe &&
        p.sentVersion != _version &&
        (sent == null || now.difference(sent) >= updateEvery)) {
      _sendProfile(p);
    }
  }

  /// An older profile than the one we have was recorded and sent again. Counts
  /// go 1–65535 and start over, so "newer" is less than half a round ahead.
  static bool _isOld(int version, int have) =>
      have != 0 && (version - have) % 0xFFFF > 0xFFFF ~/ 2;

  void _onProfile(Peer p, ProfileBody b) {
    if (p.profileCode == null || p.blocked) return; // you never scanned them
    if (_isOld(b.version, p.profileVersion)) return;
    if (p.pic != 0 && p.pic != b.pic) {
      // Still loading the old picture: it must not end up as the new one.
      service.images.forgetIncoming(p.userId, imageMimeProfile);
    }
    p
      ..avatar = b.avatar
      ..bio = b.bio
      ..profileVersion = b.version
      ..pic = b.pic;
    if (b.pic == 0) {
      p.picHave = 0;
      store.setBlob(pictureKey(p.userId), null);
    } else if (_early.remove(p.userId)) {
      p.picHave = b.pic;
    }
    store.savePeer(p);
    // A new picture comes with an update nobody asked for: ask for it now.
    // (After your own request it's already on its way.)
    final last = _asked[p.userId];
    if (_missing(p) &&
        (last == null || service.link.now().difference(last) >= askEvery)) {
      _onPeerHeard(p);
    }
  }

  /// A picture written longer than this before we asked is a recording. Loose,
  /// because it compares two phones' clocks.
  static const _pictureSlack = Duration(hours: 1);

  /// Pictures only ever come because we asked, and the offer doesn't say which
  /// one it holds: an old one must not pass for the one we are waiting for.
  bool _wantsPicture(Peer p, DateTime? written) {
    final asked = _asked[p.userId];
    return p.profileCode != null &&
        !p.blocked &&
        _missing(p) &&
        asked != null &&
        !(written?.isBefore(asked.subtract(_pictureSlack)) ?? false);
  }

  void _onPicture(int userId, Uint8List bytes) {
    final p = store.peer(userId);
    if (p == null || p.profileCode == null || p.blocked) return;
    store.setBlob(pictureKey(userId), bytes);
    if (p.pic == 0) {
      _early.add(userId);
    } else {
      p.picHave = p.pic;
    }
    store.savePeer(p);
  }

  // ------------------------------------------------------------- answering

  final Map<int, DateTime> _answered = {};

  void _onRequest(Peer p, ProfileReqBody req) {
    if (!_sameCode(req.code) || p.blocked) return;
    final now = service.link.now();
    final last = _answered[p.userId];
    // A retried copy of the same request, or someone asking all the time.
    if (last != null && now.difference(last) < answerEvery) return;
    _answered[p.userId] = now;
    p.scannedMe = true;
    store.savePeer(p);
    if (req.haveVersion != _version) _sendProfile(p);
    final pic = picture;
    final size = pic == null ? null : webpSize(pic);
    if (req.wantPic && pic != null && size != null) {
      final t =
          _thumb ?? Thumbnail(bytes: pic, width: size.$1, height: size.$2);
      service.sendProfilePicture(p, t);
    }
  }

  void _sendProfile(Peer p) {
    final version = _version;
    p.sentAt = service.link.now();
    store.savePeer(p);
    service.sendExtTo(
      p,
      ProfileBody(version: version, avatar: avatar.code, pic: _pic, bio: _bio),
      // Only what their phone confirmed counts; else it goes out again.
      onDelivered: () {
        p.sentVersion = version;
        store.savePeer(p);
      },
    );
  }

  /// Takes the same time whatever the guess.
  bool _sameCode(Uint8List guess) {
    if (guess.length != _code.length) return false;
    var diff = 0;
    for (var i = 0; i < guess.length; i++) {
      diff |= guess[i] ^ _code[i];
    }
    return diff == 0;
  }
}
