import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../geo/geo.dart';

/// Outgoing message lifecycle (UI_GUIDELINES.md §1, PLAN.md §8).
/// Room messages end at [transmitted]; only DMs reach [delivered] (DECISIONS #18).
/// Ticks of an outgoing message (PROTOCOL.md §5.11), in order. `handed` =
/// the BLE write to the board succeeded; `transmitted` = on air (TX_DONE).
enum DeliveryStatus { queued, handed, transmitted, delivered, failed }

enum ConversationKind { room, direct }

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
  });
  final int userId;

  /// The name they chose (from their ANNOUNCE). Security checks use this one.
  String nickname;

  /// Your own name for them, only on this phone (DECISIONS #89).
  String? alias;

  /// You blocked them: their messages are hidden here (DECISIONS #89).
  bool blocked;

  /// What the app calls them everywhere: your name for them, else theirs.
  String get displayName => alias ?? nickname;

  int nodeId;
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
  );

  /// Everything newer than the first schema, as JSON (null = nothing set).
  String? encodeExtra() => _encodeExtra({
    if (alias != null) 'al': alias,
    if (blocked) 'bl': true,
  });

  void applyExtra(String? s) {
    final j = _decodeExtra(s);
    alias = j['al'] as String?;
    blocked = j['bl'] == true;
  }
}

String? _encodeExtra(Map<String, Object?> j) => j.isEmpty ? null : jsonEncode(j);

Map<String, Object?> _decodeExtra(String? s) {
  if (s == null || s.isEmpty) return const {};
  try {
    return (jsonDecode(s) as Map).cast<String, Object?>();
  } catch (_) {
    return const {}; // unreadable: treat as not set
  }
}

class ChatMessage {
  ChatMessage({
    required this.msgId,
    required this.text,
    required this.outgoing,
    required this.at,
    required this.senderUserId,
    required this.senderName,
    this.status = DeliveryStatus.queued,
    this.rssi,
    this.replyTo,
    Map<int, int>? reactions,
    this.location,
    this.image,
    this.sentAt,
    this.heardBy = 0,
    this.urgent = false,
  }) : reactions = reactions ?? {};
  final int msgId;
  final String text;
  final bool outgoing;
  final DateTime at;
  final int senderUserId;

  /// Changes when you rename them (DECISIONS #89).
  String senderName;
  DeliveryStatus status;
  final int? rssi;

  /// msg_id of the message this one quotes (PROTOCOL.md §3.6.1), if any.
  final int? replyTo;

  /// Reactions on this message: user id -> reaction 1–6 (one per person).
  final Map<int, int> reactions;

  /// Set for location pins, live shares and SOS (PROTOCOL.md §3.6.2).
  /// Live shares and SOS update this object in place.
  final SharedLocation? location;

  /// Set for thumbnails in DMs (PROTOCOL.md §3.8). Updated in place while
  /// it loads.
  final SharedImage? image;

  /// When the sender wrote it, by the sender's clock (`sent_at`, PROTOCOL.md
  /// §3.6). Null for your own messages (they use [at]) or when unknown.
  /// For incoming messages [at] is when this phone received it.
  final DateTime? sentAt;

  /// Room messages you sent: how many members ACKed it (ROOM_ACK, §3.9).
  int heardBy;

  /// Sent as URGENT (PROTOCOL.md §3.6.1, fix 10).
  final bool urgent;

  /// How long an incoming message took to arrive, or null if unknown.
  /// A sender clock ahead of ours counts as no delay.
  Duration? get delay {
    final s = sentAt;
    if (outgoing || s == null) return null;
    final d = at.difference(s);
    return d.isNegative ? Duration.zero : d;
  }

  /// Received more than 2 minutes after it was sent (PROTOCOL.md §3.6).
  bool get delayed => (delay ?? Duration.zero) > delayedAfter;
  static const delayedAfter = Duration(minutes: 2);

  ChatMessage copy() => ChatMessage(
    msgId: msgId,
    text: text,
    outgoing: outgoing,
    at: at,
    senderUserId: senderUserId,
    senderName: senderName,
    status: status,
    rssi: rssi,
    replyTo: replyTo,
    reactions: Map.of(reactions),
    location: location?.copy(),
    image: image?.copy(),
    sentAt: sentAt,
    heardBy: heardBy,
    urgent: urgent,
  );
}

/// Where a thumbnail bubble is (UI_GUIDELINES: placeholder → progress → image).
enum ImageState {
  /// Received the offer; "Tap to load".
  offered,

  /// Asking the sender for chunks.
  loading,

  /// The whole image is here ([SharedImage.bytes] set). Always the case for
  /// your own.
  complete,

  /// Gave up after 2 minutes; tap to try again.
  incomplete,

  /// Arrived whole but didn't match its hash.
  failed,
}

/// A thumbnail in a DM (PROTOCOL.md §3.8, DECISIONS #67).
class SharedImage {
  SharedImage({
    required this.offer,
    required this.width,
    required this.height,
    required this.size,
    required this.chunks,
    this.bytes,
    ImageState? state,
    int? received,
  }) : state =
           state ?? (bytes != null ? ImageState.complete : ImageState.offered),
       received = received ?? (bytes != null ? chunks : 1);

  /// The offer's plaintext (ImageOfferInner), kept so an image can still be
  /// loaded after the app restarts.
  final Uint8List offer;
  final int width;
  final int height;

  /// Bytes of the whole image, and how many chunks it has (PROTOCOL §3.8.1).
  final int size;
  final int chunks;

  /// The WebP bytes, once complete.
  Uint8List? bytes;
  ImageState state;

  /// Chunks received so far (the offer carries chunk 0).
  int received;

  /// Sender side: chunk frames the board has transmitted (incl. resends).
  int chunksSent = 0;

  double get progress => chunks == 0 ? 0 : received / chunks;

  SharedImage copy() => SharedImage(
    offer: offer,
    width: width,
    height: height,
    size: size,
    chunks: chunks,
    bytes: bytes,
    state: state,
    received: received,
  )..chunksSent = chunksSent;

  /// The text stored with the message (chat list preview, notifications).
  static const previewText = '🖼 Thumbnail';
}

enum LocationKind { pin, live, sos }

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
  });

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

/// The six fixed reactions (PROTOCOL.md §3.6.1). Index 0 is "none".
abstract final class Reactions {
  static const emoji = ['', '❤️', '👍', '👎', '😂', '‼️', '❓'];
  static const names = [
    '',
    'Love',
    'Like',
    'Dislike',
    'Haha',
    'Wow',
    'Question',
  ];
  static const verbs = [
    '',
    'loved',
    'liked',
    'disliked',
    'laughed at',
    'emphasized',
    'questioned',
  ];
}

class Conversation {
  Conversation.room({
    required this.id,
    required this.title,
    required int this.roomTag,
    this.joined = false,
    this.protectedRoom = false,
  }) : kind = ConversationKind.room,
       peerUserId = null;
  Conversation.direct({
    required this.id,
    required this.title,
    required int this.peerUserId,
  }) : kind = ConversationKind.direct,
       roomTag = null,
       joined = false,
       protectedRoom = false;

  final String id;
  final ConversationKind kind;
  String title;
  final int? roomTag;
  final int? peerUserId;
  final List<ChatMessage> messages = [];
  int unread = 0;

  /// Place in the pinned grid at the top of Chats, or null (DECISIONS #89).
  int? pinOrder;
  bool get pinned => pinOrder != null;

  /// No alerts until then; [mutedForever] = until turned back on.
  DateTime? mutedUntil;
  static final mutedForever = DateTime.utc(9999);
  static const muteStep = Duration(hours: 1);
  bool isMuted(DateTime now) => mutedUntil?.isAfter(now) ?? false;

  /// This chat's own look, or null to use the main one (DECISIONS #90).
  ChatStyle? style;

  /// Everything newer than the first schema, as JSON (null = nothing set).
  String? encodeExtra() => _encodeExtra({
    if (style != null) 'st': style!.toJson(),
    if (pinOrder != null) 'pin': pinOrder,
    if (mutedUntil != null) 'mu': mutedUntil!.millisecondsSinceEpoch,
  });

  void applyExtra(String? s) {
    final j = _decodeExtra(s);
    pinOrder = j['pin'] as int?;
    style = ChatStyle.fromJson(j['st']);
    final mu = j['mu'] as int?;
    mutedUntil = mu == null ? null : DateTime.fromMillisecondsSinceEpoch(mu);
  }

  /// Rooms the user joined explicitly stay listed even when empty.
  /// #mesh is joined automatically and is only listed once it has messages.
  bool joined;

  /// True for rooms with a password (only people who know it can read them).
  final bool protectedRoom;

  Conversation copyWithoutMessages() {
    final c = kind == ConversationKind.room
        ? Conversation.room(
            id: id,
            title: title,
            roomTag: roomTag!,
            joined: joined,
            protectedRoom: protectedRoom,
          )
        : Conversation.direct(id: id, title: title, peerUserId: peerUserId!);
    c.unread = unread;
    c.applyExtra(encodeExtra());
    return c;
  }

  ChatMessage? get last => messages.isEmpty ? null : messages.last;
}

/// A folder of chats (DECISIONS #89): just a named list of conversation ids,
/// so deleting one never touches the chats. A chat can be in several.
class ChatFolder {
  ChatFolder({required this.id, required this.name, Set<String>? chats})
    : chats = chats ?? {};
  final String id;
  String name;
  final Set<String> chats;

  static const settingKey = 'folders';
  static const maxNameLength = 24;

  static String encodeAll(List<ChatFolder> all) => jsonEncode([
    for (final f in all) {'i': f.id, 'n': f.name, 'c': f.chats.toList()},
  ]);

  static List<ChatFolder> decodeAll(String? s) {
    if (s == null || s.isEmpty) return [];
    try {
      return [
        for (final e in (jsonDecode(s) as List).cast<Map<String, Object?>>())
          ChatFolder(
            id: e['i'] as String,
            name: e['n'] as String,
            chats: (e['c'] as List).cast<String>().toSet(),
          ),
      ];
    } catch (_) {
      return [];
    }
  }
}

/// How a chat looks, on this phone only (DECISIONS #90).
class ChatStyle {
  const ChatStyle({
    this.background,
    this.photo = false,
    this.dim = defaultDim,
    this.bubble,
  });

  /// Id of a built-in background (ChatBackground), or null for the plain one.
  final String? background;

  /// Use the saved photo (blob `bg:<conversation>`) instead.
  final bool photo;

  /// How much of the app's background color covers the photo, 0 to 0.9.
  final double dim;

  /// Your bubbles, as 0xAARRGGBB, or null for the theme's.
  final int? bubble;

  static const defaultDim = 0.35;
  static const settingKey = 'chat_style';

  ChatStyle copyWith({
    String? Function()? background,
    bool? photo,
    double? dim,
    int? Function()? bubble,
  }) => ChatStyle(
    background: background == null ? this.background : background(),
    photo: photo ?? this.photo,
    dim: dim ?? this.dim,
    bubble: bubble == null ? this.bubble : bubble(),
  );

  Map<String, Object?> toJson() => {
    if (background != null) 'b': background,
    if (photo) 'p': true,
    if (dim != defaultDim) 'd': dim,
    if (bubble != null) 'c': bubble,
  };

  static ChatStyle? fromJson(Object? o) {
    if (o is! Map) return null;
    return ChatStyle(
      background: o['b'] as String?,
      photo: o['p'] == true,
      dim: ((o['d'] as num?)?.toDouble() ?? defaultDim).clamp(0.0, 0.9),
      bubble: o['c'] as int?,
    );
  }

  static ChatStyle parse(String? s) {
    if (s == null) return const ChatStyle();
    try {
      return fromJson(jsonDecode(s)) ?? const ChatStyle();
    } catch (_) {
      return const ChatStyle();
    }
  }
}
