import 'dart:convert';

import '../../crypto/mesh_crypto.dart' show MeshCrypto;
import '../../protocol/payloads.dart' show DisappearTimer;
import 'extra_json.dart';
import 'message.dart';
import 'place.dart';

enum ConversationKind { room, direct }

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
  /// For a room also the name its key is saved under. Show [name] instead.
  String title;

  /// Where every phone hears an SOS (#mesh). Nobody can write there.
  bool get isPublicSos =>
      kind == ConversationKind.room && title == MeshCrypto.meshRoomName;

  /// What people see.
  String get name => isPublicSos ? 'Public SOS' : title;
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

  /// Disappearing messages: the chat's setting, and the `sent_at` of the
  /// change that set it (the newest wins).
  DisappearTimer timer = DisappearTimer.off;
  int timerSetAt = 0;

  /// Pinned messages, on and off (PROTOCOL.md §3.6.3), by msg_id.
  final Map<int, MessagePin> pins = {};
  static const maxPins = 3;

  /// The pins to show, newest first.
  List<MessagePin> get activePins =>
      (pins.values.where((p) => p.on).toList()
            ..sort((a, b) => b.at.compareTo(a.at)))
          .take(maxPins)
          .toList();

  /// Marks on the map for this group, by place id: the ones there, and the
  /// ones removed lately (PROTOCOL.md §3.6.5).
  final Map<int, Place> places = {};

  /// A picture for a room, picked on this phone (an avatar code), or null.
  int? avatar;

  /// This chat's own look, or null to use the main one (DECISIONS #90).
  ChatStyle? style;

  /// A group that stays off the internet, for what this phone sends and reads
  /// (DECISIONS #135).
  bool radioOnly = false;

  /// Everything newer than the first schema, as JSON (null = nothing set).
  String? encodeExtra() => encodeExtraJson({
    if (style != null) 'st': style!.toJson(),
    if (timerSetAt != 0) 'ti': [timer.index, timerSetAt],
    if (pins.isNotEmpty)
      'pm': [
        for (final p in pins.values) [p.msgId, p.at, p.on ? 1 : 0, p.by],
      ],
    if (places.isNotEmpty) 'pl': [for (final p in places.values) p.toJson()],
    if (avatar != null) 'av': avatar,
    if (radioOnly) 'ro': true,
    if (pinOrder != null) 'pin': pinOrder,
    if (mutedUntil != null) 'mu': mutedUntil!.millisecondsSinceEpoch,
  });

  void applyExtra(String? s) {
    final j = decodeExtraJson(s);
    pinOrder = j['pin'] as int?;
    style = ChatStyle.fromJson(j['st']);
    avatar = j['av'] as int?;
    radioOnly = j['ro'] == true;
    final ti = (j['ti'] as List?)?.cast<int>();
    if (ti != null) {
      timer = DisappearTimer.of(ti[0]);
      timerSetAt = ti[1];
    }
    pins.clear();
    for (final p in (j['pm'] as List? ?? const []).cast<List<Object?>>()) {
      final v = p.cast<int>();
      pins[v[0]] = MessagePin(msgId: v[0], at: v[1], on: v[2] == 1, by: v[3]);
    }
    places.clear();
    for (final e in (j['pl'] as List? ?? const []).cast<List<Object?>>()) {
      final p = placeFromJson(e);
      places[p.id] = p;
    }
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

/// One message pinned (or unpinned) in a chat; the newest change wins.
class MessagePin {
  const MessagePin({
    required this.msgId,
    required this.at,
    required this.on,
    required this.by,
  });
  final int msgId;

  /// `sent_at` of the change (Unix seconds).
  final int at;
  final bool on;

  /// Who did it (user id).
  final int by;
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
