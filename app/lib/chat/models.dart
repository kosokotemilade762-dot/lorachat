import 'dart:typed_data';

/// Outgoing message lifecycle (UI_GUIDELINES.md §1, PLAN.md §8).
/// Room messages end at [transmitted]; only DMs reach [delivered] (DECISIONS #18).
enum DeliveryStatus { queued, transmitted, delivered, failed }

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
  });
  final int userId;
  String nickname;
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
  );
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
  }) : reactions = reactions ?? {};
  final int msgId;
  final String text;
  final bool outgoing;
  final DateTime at;
  final int senderUserId;
  final String senderName;
  DeliveryStatus status;
  final int? rssi;

  /// msg_id of the message this one quotes (PROTOCOL.md §3.6.1), if any.
  final int? replyTo;

  /// Reactions on this message: user id -> reaction 1–6 (one per person).
  final Map<int, int> reactions;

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
  );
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
    return c;
  }

  ChatMessage? get last => messages.isEmpty ? null : messages.last;
}
