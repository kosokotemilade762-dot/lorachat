import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ChangeNotifier, debugPrint, listEquals;

import '../storage/chat_repository.dart';
import '../geo/geo.dart';
import 'models.dart';
import 'user_id.dart';

/// Events that drive haptics and notifications (one place, not per-widget).
enum ChatEventKind {
  incoming,
  delivered,
  failed,
  firstSuccess,
  keyChanged,

  /// Someone else reacted to one of your messages.
  reaction,

  /// Someone in range sent an SOS (PROTOCOL.md §3.6.2). Always alerts.
  sos,
}

class ChatEvent {
  const ChatEvent(
    this.kind,
    this.conversationId, {
    this.message,
    this.byUserId,
    this.reaction,
  });
  final ChatEventKind kind;
  final String conversationId;

  /// [incoming]: the new message. [reaction]: the message reacted to.
  final ChatMessage? message;

  /// [reaction]: who reacted, and with what (1–6).
  final int? byUserId;
  final int? reaction;
}

/// Chat state for the UI. Every change is written through to [repo]
/// (SQLite on the phone, in-memory in the web preview and tests).
class ChatStore extends ChangeNotifier {
  ChatStore({required this._me, ChatRepository? repo})
    : repo = repo ?? MemoryChatRepository();

  final ChatRepository repo;
  LocalUser _me;
  final Map<String, Conversation> _conversations = {};
  final Map<int, Peer> _peers = {};

  /// Keys from QR codes scanned before we heard that person on the mesh
  /// (user id -> public key). They become verified when their ANNOUNCE arrives.
  final Map<int, Uint8List> _preVerified = {};
  static const _kPreVerified = 'pre_verified';
  final _events = StreamController<ChatEvent>.broadcast();
  bool _hadFirstSuccess = false;
  Future<void> _writes = Future.value();

  LocalUser get me => _me;

  /// Conversation currently open on screen (its messages count as read).
  String? openConversationId;

  Stream<ChatEvent> get events => _events.stream;

  /// Resolves when all pending database writes are done (used by tests).
  Future<void> flush() => _writes;

  /// Writes run one after another, in order; a failed write doesn't block later ones.
  void _persist(Future<void> Function() write) {
    _writes = _writes.then((_) => write()).catchError((Object e) {
      debugPrint('ChatStore: write failed: $e');
    });
  }

  /// Loads saved state at startup. Messages that were still in flight when the
  /// app closed can't complete any more, so they become [DeliveryStatus.failed].
  void hydrate(StoredData data) {
    for (final p in data.peers) {
      _peers[p.userId] = p;
    }
    for (final k in (data.settings[_kPreVerified] ?? '').split(',')) {
      if (k.isEmpty) continue;
      try {
        final pub = Uint8List.fromList(base64Url.decode(k));
        if (pub.length == 32) _preVerified[userIdFromPublicKey(pub)] = pub;
      } on FormatException {
        continue;
      }
    }
    for (final c in data.conversations) {
      for (final m in c.messages) {
        final stuck =
            m.outgoing &&
            (m.status == DeliveryStatus.queued ||
                (m.status == DeliveryStatus.transmitted &&
                    c.kind == ConversationKind.direct));
        if (stuck) {
          m.status = DeliveryStatus.failed;
          _persist(() => repo.upsertMessage(c.id, m));
        }
        if (m.outgoing && m.status != DeliveryStatus.failed) {
          _hadFirstSuccess = true;
        }
        // A live share can't survive a restart (its timer is gone): show it
        // as ended. An SOS is resumed instead (LocationService.resumeSos).
        final l = m.location;
        if (m.outgoing && l?.kind == LocationKind.live && !l!.ended) {
          l.ended = true;
          _persist(() => repo.upsertMessage(c.id, m));
        }
      }
      _conversations[c.id] = c;
    }
    for (final v in (data.settings[_kSosAcked] ?? '').split(',')) {
      final id = int.tryParse(v);
      if (id != null) _ackedSos.add(id);
    }
    notifyListeners();
  }

  void setNickname(String nickname) {
    _me = _me.withNickname(nickname);
    notifyListeners();
  }

  /// Conversations shown in the Chats list, newest activity first:
  /// any with messages, plus rooms the user joined explicitly.
  List<Conversation> get activeConversations {
    final list =
        _conversations.values
            .where((c) => c.messages.isNotEmpty || c.joined)
            .toList()
          ..sort((a, b) => _lastActivity(b).compareTo(_lastActivity(a)));
    return list;
  }

  static DateTime _lastActivity(Conversation c) =>
      c.last?.at ?? DateTime.fromMillisecondsSinceEpoch(0);

  Conversation? conversation(String id) => _conversations[id];
  Iterable<Conversation> get allConversations => _conversations.values;

  List<Peer> get peers =>
      _peers.values.toList()..sort((a, b) => a.nickname.compareTo(b.nickname));
  Peer? peer(int userId) => _peers[userId];

  Conversation ensureRoom(
    String id,
    String title,
    int roomTag, {
    bool joined = false,
    bool protectedRoom = false,
  }) {
    final existing = _conversations[id];
    if (existing != null) {
      if (joined && !existing.joined) {
        existing.joined = true;
        _persist(() => repo.upsertConversation(existing));
        notifyListeners();
      }
      return existing;
    }
    final c = Conversation.room(
      id: id,
      title: title,
      roomTag: roomTag,
      joined: joined,
      protectedRoom: protectedRoom,
    );
    _conversations[id] = c;
    _persist(() => repo.upsertConversation(c));
    notifyListeners();
    return c;
  }

  void removeConversation(String id) {
    if (_conversations.remove(id) == null) return;
    _persist(() => repo.deleteConversation(id));
    notifyListeners();
  }

  Conversation ensureDirect(Peer p) {
    final id = 'dm:${p.userId}';
    final existing = _conversations[id];
    if (existing != null) return existing;
    final c = Conversation.direct(
      id: id,
      title: p.nickname,
      peerUserId: p.userId,
    );
    _conversations[id] = c;
    _persist(() => repo.upsertConversation(c));
    return c;
  }

  void upsertPeer(Peer p) {
    final existing = _peers[p.userId];
    final Peer saved;
    if (existing == null) {
      final pre = _preVerified.remove(p.userId);
      if (pre != null) {
        if (listEquals(pre, p.publicKey)) {
          p.verified = true;
          p.keyChangedFrom = null; // verified in person: no warning
        }
        _savePreVerified();
      }
      _peers[p.userId] = p;
      saved = p;
      if (p.keyChangedFrom != null) {
        _events.add(ChatEvent(ChatEventKind.keyChanged, 'dm:${p.userId}'));
      }
    } else {
      existing
        ..nickname = p.nickname
        ..nodeId = p.nodeId
        ..lastSeen = p.lastSeen
        ..rssi = p.rssi ?? existing.rssi;
      saved = existing;
      final dm = _conversations['dm:${p.userId}'];
      if (dm != null && dm.title != p.nickname) {
        dm.title = p.nickname;
        _persist(() => repo.upsertConversation(dm));
      }
    }
    _persist(() => repo.upsertPeer(saved));
    notifyListeners();
  }

  /// A contact = someone you've messaged directly or verified.
  /// Only contacts trigger the key-change warning (nicknames aren't unique).
  bool isContact(Peer p) {
    if (p.verified) return true;
    final dm = _conversations['dm:${p.userId}'];
    return dm != null && dm.messages.isNotEmpty;
  }

  /// The contact that a newly heard key might be replacing (PLAN.md §7.4):
  /// same nickname (ignoring case) or same board, but a different key.
  Peer? keyChangeCandidate({
    required int userId,
    required String nickname,
    required int nodeId,
  }) {
    if (_peers.containsKey(userId)) return null;
    final name = nickname.toLowerCase();
    Peer? match;
    for (final p in _peers.values) {
      if (!isContact(p)) continue;
      if (p.nickname.toLowerCase() == name) return p; // strongest signal
      if (p.nodeId == nodeId) match ??= p;
    }
    return match;
  }

  /// Contacts whose key may have been replaced by [p] (for the old thread's banner).
  Peer? replacementFor(int userId) {
    for (final p in _peers.values) {
      if (p.keyChangedFrom == userId) return p;
    }
    return null;
  }

  /// Remembers a scanned key whose owner we haven't heard yet (see [upsertPeer]).
  void addPreVerified(Uint8List publicKey) {
    _preVerified[userIdFromPublicKey(publicKey)] = Uint8List.fromList(publicKey);
    _savePreVerified();
    notifyListeners();
  }

  /// True while a scanned key is waiting for its owner's ANNOUNCE.
  bool isPreVerified(int userId) => _preVerified.containsKey(userId);

  void _savePreVerified() {
    final v = _preVerified.values
        .map((k) => base64Url.encode(k))
        .join(',');
    _persist(() => repo.setSetting(_kPreVerified, v));
  }

  /// Deletes these people, their DM threads, and their messages in rooms
  /// (used to clear out data left over from the old demo mode).
  void removeUsers(Set<int> userIds) {
    if (userIds.isEmpty) return;
    var changed = false;
    for (final id in userIds) {
      if (_peers.remove(id) != null) {
        changed = true;
        _persist(() => repo.deletePeer(id));
      }
      final dmId = 'dm:$id';
      if (_conversations.remove(dmId) != null) {
        changed = true;
        _persist(() => repo.deleteConversation(dmId));
      }
    }
    for (final c in _conversations.values) {
      final gone = c.messages
          .where((m) => userIds.contains(m.senderUserId))
          .toList();
      if (gone.isEmpty) continue;
      changed = true;
      c.messages.removeWhere((m) => userIds.contains(m.senderUserId));
      for (final m in gone) {
        _persist(() => repo.deleteMessage(c.id, m));
      }
      if (c.unread > 0) {
        c.unread = 0;
        _persist(() => repo.upsertConversation(c));
      }
    }
    for (final p in _peers.values) {
      if (p.keyChangedFrom != null && userIds.contains(p.keyChangedFrom)) {
        p.keyChangedFrom = null;
        _persist(() => repo.upsertPeer(p));
      }
    }
    if (changed) notifyListeners();
  }

  void setVerified(int userId, bool verified) {
    final p = _peers[userId];
    if (p == null) return;
    p.verified = verified;
    if (verified) p.keyChangedFrom = null;
    _persist(() => repo.upsertPeer(p));
    notifyListeners();
  }

  /// "I know about this, stop warning me" without verifying.
  void dismissKeyWarning(int userId) {
    final p = _peers[userId];
    if (p == null || p.keyChangedFrom == null) return;
    p.keyChangedFrom = null;
    _persist(() => repo.upsertPeer(p));
    notifyListeners();
  }

  void addMessage(
    String conversationId,
    ChatMessage m, {
    ChatEventKind event = ChatEventKind.incoming,
  }) {
    final c = _conversations[conversationId]!;
    c.messages.add(m);
    _persist(() => repo.upsertMessage(c.id, m));
    if (!m.outgoing) {
      if (openConversationId != conversationId) {
        c.unread++;
        _persist(() => repo.upsertConversation(c));
      }
      _events.add(ChatEvent(event, conversationId, message: m));
    }
    notifyListeners();
  }

  // ------------------------------------------------------------- locations

  /// The newest message in [conversationId] from [senderUserId] carrying a
  /// location of [kind].
  ChatMessage? _latestLocation(
    String conversationId,
    int senderUserId,
    LocationKind kind,
  ) {
    final c = _conversations[conversationId];
    if (c == null) return null;
    for (final m in c.messages.reversed) {
      if (m.senderUserId == senderUserId && m.location?.kind == kind) return m;
    }
    return null;
  }

  /// An incoming location or SOS (PROTOCOL.md §3.6.2). Pins add a bubble.
  /// Live updates and SOS repeats update the sender's running bubble in place;
  /// one that starts something new adds a bubble. An end/cancel without a
  /// running bubble is ignored. [m.location] must be set.
  void applyIncomingLocation(String conversationId, ChatMessage m) {
    final loc = m.location!;
    if (loc.kind == LocationKind.pin) {
      addMessage(conversationId, m);
      return;
    }
    final running = _latestLocation(conversationId, m.senderUserId, loc.kind);
    if (running != null && !running.location!.ended) {
      final r = running.location!;
      if (loc.kind == LocationKind.live &&
          !(r.liveUntil?.isAfter(loc.updatedAt) ?? false) &&
          !loc.ended) {
        // That share ran out without an end message: this is a new one.
      } else {
        r
          ..point = loc.point ?? r.point
          ..accuracyM = loc.point != null ? loc.accuracyM : r.accuracyM
          ..ended = loc.ended
          ..liveUntil = loc.liveUntil ?? r.liveUntil
          ..updatedAt = loc.updatedAt
          ..note = loc.kind == LocationKind.sos ? loc.note : r.note
          ..rssi = loc.rssi ?? r.rssi;
        _persist(() => repo.upsertMessage(conversationId, running));
        notifyListeners();
        return;
      }
    }
    if (loc.ended) return;
    addMessage(
      conversationId,
      m,
      event: loc.kind == LocationKind.sos
          ? ChatEventKind.sos
          : ChatEventKind.incoming,
    );
  }

  /// Updates one of your own location bubbles (live share / SOS) in place.
  void updateLocation(
    String conversationId,
    int msgId,
    void Function(SharedLocation l) change,
  ) {
    final m = findMessage(conversationId, msgId);
    final l = m?.location;
    if (m == null || l == null) return;
    change(l);
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
  }

  /// Everyone's latest known position (newest update per person, from any
  /// conversation), excluding you. Positionless SOS are left out.
  List<PersonLocation> get peopleLocations {
    final best = <int, PersonLocation>{};
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        final l = m.location;
        if (m.outgoing || l == null || l.point == null) continue;
        final prev = best[m.senderUserId];
        if (prev != null && !l.updatedAt.isAfter(prev.location.updatedAt)) {
          continue;
        }
        best[m.senderUserId] = PersonLocation(
          userId: m.senderUserId,
          name: _peers[m.senderUserId]?.nickname ?? m.senderName,
          conversationId: c.id,
          message: m,
        );
      }
    }
    return best.values.toList()
      ..sort((a, b) => b.location.updatedAt.compareTo(a.location.updatedAt));
  }

  /// SOS from other people that haven't been cancelled, newest first.
  List<PersonLocation> get activeSos {
    final out = <PersonLocation>[];
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        final l = m.location;
        if (m.outgoing || l?.kind != LocationKind.sos || l!.ended) continue;
        if (_dismissedSos.contains(m.msgId)) continue;
        out.add(
          PersonLocation(
            userId: m.senderUserId,
            name: _peers[m.senderUserId]?.nickname ?? m.senderName,
            conversationId: c.id,
            message: m,
          ),
        );
      }
    }
    return out
      ..sort((a, b) => b.location.updatedAt.compareTo(a.location.updatedAt));
  }

  /// Latest position for one person (map / Find screen), if any.
  PersonLocation? locationOf(int userId) {
    for (final p in peopleLocations) {
      if (p.userId == userId) return p;
    }
    return null;
  }

  /// Your newest SOS bubble in #mesh if it was never cancelled (the app was
  /// closed while it was on).
  (String, ChatMessage)? get unfinishedOwnSos {
    for (final c in _conversations.values) {
      for (final m in c.messages.reversed) {
        if (!m.outgoing || m.location?.kind != LocationKind.sos) continue;
        return m.location!.ended ? null : (c.id, m);
      }
    }
    return null;
  }

  /// SOS bubbles (msg ids) whose banner you closed. Repeats of the same SOS
  /// update the same bubble, so they stay hidden; the bubble stays in #mesh.
  final Set<int> _dismissedSos = {};

  /// Hides an SOS banner without waiting for the sender to cancel.
  /// Hiding it also counts as having seen it (stops the alarm).
  void dismissSos(int msgId) {
    final hid = _dismissedSos.add(msgId);
    final acked = _ack(msgId);
    if (hid || acked) notifyListeners();
  }

  /// SOS bubbles (msg ids) you tapped "I see it" on. Until then the SOS
  /// takes over the screen and buzzes (DECISIONS #67). Kept across restarts
  /// so a repeat of an SOS you already saw doesn't alarm again.
  final Set<int> _ackedSos = {};
  static const _kSosAcked = 'sos_acked';
  static const _maxAckedSos = 50;

  /// Stops the alarm for this SOS; its banner stays so you can find them.
  void acknowledgeSos(int msgId) {
    if (_ack(msgId)) notifyListeners();
  }

  bool isSosAcknowledged(int msgId) => _ackedSos.contains(msgId);

  bool _ack(int msgId) {
    if (!_ackedSos.add(msgId)) return false;
    while (_ackedSos.length > _maxAckedSos) {
      _ackedSos.remove(_ackedSos.first);
    }
    final v = _ackedSos.join(',');
    _persist(() => repo.setSetting(_kSosAcked, v));
    return true;
  }

  /// Active SOS from other people that you haven't acknowledged yet:
  /// these keep the alarm going. Newest first.
  List<PersonLocation> get unacknowledgedSos => activeSos
      .where((p) => !_ackedSos.contains(p.message.msgId))
      .toList();

  /// Distance helper for widgets that have a position for "me".
  static double? distanceTo(GeoPoint? me, PersonLocation p) =>
      me == null || p.location.point == null
      ? null
      : Geo.distanceM(me, p.location.point!);

  /// The newest message in [conversationId] carrying [msgId], if any.
  ChatMessage? findMessage(String conversationId, int msgId) {
    final c = _conversations[conversationId];
    if (c == null) return null;
    for (final m in c.messages.reversed) {
      if (m.msgId == msgId) return m;
    }
    return null;
  }

  /// Sets [userId]'s reaction on a message (0 removes it). Unknown messages
  /// are ignored: a reaction can't be shown without the message it's on.
  void setReaction(String conversationId, int msgId, int userId, int reaction) {
    final m = findMessage(conversationId, msgId);
    if (m == null) return;
    final old = m.reactions[userId];
    if (reaction == 0) {
      if (old == null) return;
      m.reactions.remove(userId);
    } else {
      if (old == reaction) return;
      m.reactions[userId] = reaction;
    }
    _persist(() => repo.upsertMessage(conversationId, m));
    if (reaction != 0 && m.outgoing && userId != _me.userId) {
      _events.add(
        ChatEvent(
          ChatEventKind.reaction,
          conversationId,
          message: m,
          byUserId: userId,
          reaction: reaction,
        ),
      );
    }
    notifyListeners();
  }

  void markRead(String conversationId) {
    final c = _conversations[conversationId];
    if (c == null || c.unread == 0) return;
    c.unread = 0;
    _persist(() => repo.upsertConversation(c));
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
    _persist(() => repo.upsertMessage(c.id, m));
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
    // Confetti is for your first chat message, never for an SOS or a pin.
    if (isFinalSuccess && !_hadFirstSuccess && m.location == null) {
      _hadFirstSuccess = true;
      _events.add(ChatEvent(ChatEventKind.firstSuccess, c.id));
    }
    notifyListeners();
  }

  /// Deletes the positions in location messages last updated before
  /// [cutoff] (Settings → Location history, DECISIONS #66). The bubbles stay
  /// ("Location deleted"); running live shares and SOS are kept. Returns how
  /// many were deleted.
  int forgetLocationsBefore(DateTime cutoff, DateTime now) {
    var n = 0;
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        final l = m.location;
        if (l == null || l.removed || l.isActive(now)) continue;
        if (!l.updatedAt.isBefore(cutoff)) continue;
        l
          ..point = null
          ..accuracyM = 0
          ..removed = true;
        n++;
        _persist(() => repo.upsertMessage(c.id, m));
      }
    }
    if (n > 0) notifyListeners();
    return n;
  }

  void removeMessage(String conversationId, int msgId) {
    final c = _conversations[conversationId];
    if (c == null) return;
    final gone = c.messages.where((m) => m.msgId == msgId).toList();
    c.messages.removeWhere((m) => m.msgId == msgId);
    for (final m in gone) {
      _persist(() => repo.deleteMessage(c.id, m));
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _events.close();
    super.dispose();
  }
}
