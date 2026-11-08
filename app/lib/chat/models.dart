import 'dart:typed_data';

/// Outgoing message lifecycle (UI_GUIDELINES.md §1, PLAN.md §8).
/// Room messages end at [transmitted]; only DMs reach [delivered] (DECISIONS #18).
enum DeliveryStatus { queued, transmitted, delivered, failed }

enum ConversationKind { room, direct }

class LocalUser {
  const LocalUser({required this.userId, required this.nickname});
  final int userId;
  final String nickname;
}

class Peer {
  Peer({
    required this.userId,
    required this.nickname,
    required this.nodeId,
    required this.publicKey,
    required this.lastSeen,
    this.rssi,
  });
  final int userId;
  String nickname;
  int nodeId;
  final Uint8List publicKey;
  DateTime lastSeen;
  int? rssi;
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
  });
  final int msgId;
  final String text;
  final bool outgoing;
  final DateTime at;
  final int senderUserId;
  final String senderName;
  DeliveryStatus status;
  final int? rssi;
}

class Conversation {
  Conversation.room({
    required this.id,
    required this.title,
    required int this.roomTag,
  }) : kind = ConversationKind.room,
       peerUserId = null;
  Conversation.direct({
    required this.id,
    required this.title,
    required int this.peerUserId,
  }) : kind = ConversationKind.direct,
       roomTag = null;

  final String id;
  final ConversationKind kind;
  String title;
  final int? roomTag;
  final int? peerUserId;
  final List<ChatMessage> messages = [];
  int unread = 0;

  ChatMessage? get last => messages.isEmpty ? null : messages.last;
}
