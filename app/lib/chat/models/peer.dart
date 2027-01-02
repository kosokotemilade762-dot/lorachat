import 'dart:convert';
import 'dart:typed_data';

import 'extra_json.dart';

class LocalUser {
  const LocalUser({required this.userId, required this.nickname});
  final int userId;
  final String nickname;

  LocalUser withNickname(String n) => LocalUser(userId: userId, nickname: n);
}

class Peer {
  Peer({
    required this.userId,
    required this.nickname,
    required this.nodeId,
    required this.publicKey,
    required this.lastSeen,
    this.rssi,
    this.verified = false,
    this.keyChangedFrom,
    this.alias,
    this.blocked = false,
    this.avatar,
    this.bio = '',
    this.pic = 0,
    this.picHave = 0,
    this.profileVersion = 0,
    this.profileCode,
    this.scannedMe = false,
    this.sentVersion = 0,
    this.sentAt,
    this.signKey,
    this.provenAt = 0,
  });
  final int userId;

  /// The name they chose (from their ANNOUNCE). Security checks use this one.
  String nickname;

  /// Your own name for them, only on this phone (DECISIONS #89).
  String? alias;

  /// You blocked them: their messages are hidden here (DECISIONS #89).
  bool blocked;

  // Their profile (PROTOCOL.md §3.6.3), only after you scanned their QR.
  int? avatar;
  String bio;

  /// The number of their picture, 0 = none. The bytes are the blob `pic:<id>`.
  int pic;

  /// The number of the picture that's on this phone; differs from [pic]
  /// until the new one has arrived.
  int picHave;

  /// 0 = no profile received yet.
  int profileVersion;

  /// The profile code from their QR (base64url), or null: never scanned.
  String? profileCode;

  /// They asked for your profile with your code: they get your updates.
  bool scannedMe;

  /// Your profile version they have, and when you sent it.
  int sentVersion;
  DateTime? sentAt;

  /// Their key for signatures (PROTOCOL.md §5.13), once a signed ANNOUNCE or
  /// their QR code told us. From then on only signed news changes their name.
  Uint8List? signKey;

  /// When they last proved which board they use, by their clock (unix
  /// seconds). Anything older is a recording.
  int provenAt;

  /// What the app calls them everywhere: your name for them, else theirs.
  String get displayName => alias ?? nickname;

  int nodeId; // their board; noBoardId if we only met over Bluetooth
  final Uint8List publicKey;
  DateTime lastSeen;
  int? rssi;

  /// True after a QR scan or an in-person fingerprint check (PLAN.md §7.4).
  bool verified;

  /// Set when this key showed up with the nickname or board of an existing
  /// contact (user id of that contact). Cleared once the user verifies or
  /// dismisses the warning.
  int? keyChangedFrom;

  Peer copy() => Peer(
    userId: userId,
    nickname: nickname,
    nodeId: nodeId,
    publicKey: publicKey,
    lastSeen: lastSeen,
    rssi: rssi,
    verified: verified,
    keyChangedFrom: keyChangedFrom,
    alias: alias,
    blocked: blocked,
    avatar: avatar,
    bio: bio,
    pic: pic,
    picHave: picHave,
    profileVersion: profileVersion,
    profileCode: profileCode,
    scannedMe: scannedMe,
    sentVersion: sentVersion,
    sentAt: sentAt,
    signKey: signKey,
    provenAt: provenAt,
  );

  /// Everything newer than the first schema, as JSON (null = nothing set).
  String? encodeExtra() => encodeExtraJson({
    if (alias != null) 'al': alias,
    if (blocked) 'bl': true,
    if (avatar != null) 'av': avatar,
    if (bio.isNotEmpty) 'bio': bio,
    if (pic != 0) 'pic': pic,
    if (picHave != 0) 'ph': picHave,
    if (profileVersion != 0) 'pv': profileVersion,
    if (profileCode != null) 'pc': profileCode,
    if (scannedMe) 'sm': true,
    if (sentVersion != 0) 'sv': sentVersion,
    if (sentAt != null) 'sa': sentAt!.millisecondsSinceEpoch,
    if (signKey != null) 'sk': base64Encode(signKey!),
    if (provenAt != 0) 'pt': provenAt,
  });

  void applyExtra(String? s) {
    final j = decodeExtraJson(s);
    alias = j['al'] as String?;
    blocked = j['bl'] == true;
    avatar = j['av'] as int?;
    bio = j['bio'] as String? ?? '';
    pic = j['pic'] as int? ?? 0;
    picHave = j['ph'] as int? ?? 0;
    profileVersion = j['pv'] as int? ?? 0;
    profileCode = j['pc'] as String?;
    scannedMe = j['sm'] == true;
    sentVersion = j['sv'] as int? ?? 0;
    final sa = j['sa'] as int?;
    sentAt = sa == null ? null : DateTime.fromMillisecondsSinceEpoch(sa);
    final sk = j['sk'] as String?;
    signKey = sk == null ? null : base64Decode(sk);
    provenAt = j['pt'] as int? ?? 0;
  }
}
