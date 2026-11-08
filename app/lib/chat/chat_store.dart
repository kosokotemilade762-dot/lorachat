import 'dart:async';

import 'package:flutter/foundation.dart';

import 'models.dart';

/// Events that drive haptics and notifications (one place, not per-widget).
enum ChatEventKind { incoming, delivered, failed, firstSuccess }

class ChatEvent {
  const ChatEvent(this.kind, this.conversationId);
  final ChatEventKind kind;
  final String conversationId;
}

/// In-memory chat state. Persistence (sqflite, behind this same API) comes in
/// Phase 5; the web preview keeps the in-memory version (DECISIONS #20).
class ChatStore extends ChangeNotifier {
  ChatStore({required this.me});

  final LocalUser me;
  final Map<String, Conversation> _conversations = {};
  final Map<int, Peer> _peers = {};
  final _events = StreamController<ChatEvent>.broadcast();
  bool _hadFirstSuccess = false;

  /// Conversation currently open on screen (its messages count as read).
  String? openConversationId;

  Stream<ChatEvent> get events => _events.stream;

  /// Conversations with at least one message, newest activity first.
  List<Conversation> get activeConversations {
    final list =
        _conversations.values.where((c) => c.messages.isNotEmpty).toList()
          ..sort((a, b) => b.last!.at.compareTo(a.last!.at));
    return list;
  }

  Conversation? conversation(String id) => _conversations[id];
  Iterable<Conversation> get allConversations => _conversations.values;

  List<Peer> get peers =>
      _peers.values.toList()..sort((a, b) => a.nickname.compareTo(b.nickname));
  Peer? peer(int userId) => _peers[userId];

  Conversation ensureRoom(String id, String title, int roomTag) =>
      _conversations.putIfAbsent(
        id,
        () => Conversation.room(id: id, title: title, roomTag: roomTag),
      );

  Conversation ensureDirect(Peer p) => _conversations.putIfAbsent(
    'dm:${p.userId}',
    () => Conversation.direct(
      id: 'dm:${p.userId}',
      title: p.nickname,
      peerUserId: p.userId,
    ),
  );

  void upsertPeer(Peer p) {
    final existing = _peers[p.userId];
    if (existing == null) {
      _peers[p.userId] = p;
    } else {
      existing
        ..nickname = p.nickname
        ..nodeId = p.nodeId
        ..lastSeen = p.lastSeen
        ..rssi = p.rssi ?? existing.rssi;
      _conversations['dm:${p.userId}']?.title = p.nickname;
    }
    notifyListeners();
  }

  void addMessage(String conversationId, ChatMessage m) {
    final c = _conversations[conversationId]!;
    c.messages.add(m);
    if (!m.outgoing) {
      if (openConversationId != conversationId) c.unread++;
      _events.add(ChatEvent(ChatEventKind.incoming, conversationId));
    }
    notifyListeners();
  }

  void markRead(String conversationId) {
    final c = _conversations[conversationId];
    if (c == null || c.unread == 0) return;
    c.unread = 0;
    notifyListeners();
  }

  /// Returns the (conversation, message) for an outgoing msgId, if any.
  (Conversation, ChatMessage)? findOutgoing(int msgId) {
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        if (m.outgoing && m.msgId == msgId) return (c, m);
      }
    }
    return null;
  }

  void setStatus(int msgId, DeliveryStatus status) {
    final found = findOutgoing(msgId);
    if (found == null) return;
    final (c, m) = found;
    if (m.status == status) return;
    // Never move backwards (e.g. a late TX_DONE after the ACK).
    if (m.status == DeliveryStatus.delivered) return;
    m.status = status;
    if (status == DeliveryStatus.delivered) {
      _events.add(ChatEvent(ChatEventKind.delivered, c.id));
    }
    if (status == DeliveryStatus.failed) {
      _events.add(ChatEvent(ChatEventKind.failed, c.id));
    }
    final isFinalSuccess =
        status == DeliveryStatus.delivered ||
        (status == DeliveryStatus.transmitted &&
            c.kind == ConversationKind.room);
    if (isFinalSuccess && !_hadFirstSuccess) {
      _hadFirstSuccess = true;
      _events.add(ChatEvent(ChatEventKind.firstSuccess, c.id));
    }
    notifyListeners();
  }

  void removeMessage(String conversationId, int msgId) {
    _conversations[conversationId]?.messages.removeWhere(
      (m) => m.msgId == msgId,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _events.close();
    super.dispose();
  }
}
