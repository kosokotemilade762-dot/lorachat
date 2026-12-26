import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../storage/chat_repository.dart';
import '../crypto/user_id.dart';
import '../geo/geo.dart';
import '../protocol/payloads.dart' show DisappearTimer;
import 'models.dart';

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

  /// You tapped "I see it" on a private SOS: its sender is told.
  sosSeen,

  /// Disappearing messages went away: their notification goes too.
  expired,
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

  /// Profile codes from those QR codes (kept until the app closes; scanning
  /// again brings it back).
  final Map<int, String> _preCodes = {};
  void addPreCode(int userId, String code) => _preCodes[userId] = code;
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

  /// Saved after everything changed before it.
  void saveSetting(String key, String value) =>
      _persist(() => repo.setSetting(key, value));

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
                // Handed to the board, but nobody waits for its answer now.
                m.status == DeliveryStatus.handed ||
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
    for (final p in _peers.values) {
      if (p.alias != null) _applyName(p);
    }
    _folders = ChatFolder.decodeAll(data.settings[ChatFolder.settingKey]);
    _deleted.addAll(data.deleted);
    _blobs.addAll(data.blobs);
    _mainStyle = ChatStyle.parse(data.settings[ChatStyle.settingKey]);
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
            .where((c) => c.messages.isNotEmpty || c.joined || c.pinned)
            .where((c) => !isBlocked(c.peerUserId))
            .toList()
          ..sort((a, b) => _lastActivity(b).compareTo(_lastActivity(a)));
    return list;
  }

  DateTime _lastActivity(Conversation c) =>
      lastVisible(c)?.at ?? DateTime.fromMillisecondsSinceEpoch(0);

  // ------------------------------------------- inbox tools (DECISIONS #89)

  /// Chats pinned to the top of the inbox, in your order.
  List<Conversation> get pinnedConversations =>
      activeConversations.where((c) => c.pinned).toList()
        ..sort((a, b) => a.pinOrder!.compareTo(b.pinOrder!));

  static const maxPinnedChats = 9;

  /// Pins or unpins a chat. False when all [maxPinnedChats] places are taken.
  bool setPinned(String conversationId, bool pinned) {
    final c = _conversations[conversationId];
    if (c == null || c.pinned == pinned) return true;
    if (pinned) {
      final all = _conversations.values.where((x) => x.pinned);
      if (all.length >= maxPinnedChats) return false;
      c.pinOrder = all.fold<int>(-1, (m, x) => x.pinOrder! > m ? x.pinOrder! : m) + 1;
    } else {
      c.pinOrder = null;
    }
    _saveConversation(c);
    return true;
  }

  /// Puts [conversationId] where [beforeId] is now (dragging in the grid).
  void movePin(String conversationId, String beforeId) {
    final list = pinnedConversations;
    final from = list.indexWhere((c) => c.id == conversationId);
    final to = list.indexWhere((c) => c.id == beforeId);
    if (from < 0 || to < 0 || from == to) return;
    list.insert(to, list.removeAt(from));
    for (var i = 0; i < list.length; i++) {
      if (list[i].pinOrder == i) continue;
      list[i].pinOrder = i;
      _persist(() => repo.upsertConversation(list[i]));
    }
    notifyListeners();
  }

  /// Mutes a chat until [until] ([Conversation.mutedForever] = until you turn
  /// it back on); null unmutes.
  void setMuted(String conversationId, DateTime? until) {
    final c = _conversations[conversationId];
    if (c == null) return;
    c.mutedUntil = until;
    _saveConversation(c);
  }

  void _saveConversation(Conversation c) {
    _persist(() => repo.upsertConversation(c));
    notifyListeners();
  }

  List<ChatFolder> _folders = [];
  List<ChatFolder> get folders => List.unmodifiable(_folders);

  ChatFolder? folder(String? id) {
    for (final f in _folders) {
      if (f.id == id) return f;
    }
    return null;
  }

  ChatFolder addFolder(String name) {
    final f = ChatFolder(
      id: '${DateTime.now().microsecondsSinceEpoch}-${_folders.length}',
      name: name.trim(),
    );
    _folders.add(f);
    _saveFolders();
    return f;
  }

  void renameFolder(String id, String name) {
    folder(id)?.name = name.trim();
    _saveFolders();
  }

  /// Deletes the folder only; its chats stay.
  void deleteFolder(String id) {
    _folders.removeWhere((f) => f.id == id);
    _saveFolders();
  }

  /// Moves a folder one place to the left (its tab, and up in the list).
  void moveFolderUp(String id) {
    final i = _folders.indexWhere((f) => f.id == id);
    if (i <= 0) return;
    _folders.insert(i - 1, _folders.removeAt(i));
    _saveFolders();
  }

  void setInFolder(String folderId, String conversationId, bool inFolder) {
    final f = folder(folderId);
    if (f == null) return;
    if (inFolder) {
      f.chats.add(conversationId);
    } else {
      f.chats.remove(conversationId);
    }
    _saveFolders();
  }

  void _saveFolders() {
    final v = ChatFolder.encodeAll(_folders);
    _persist(() => repo.setSetting(ChatFolder.settingKey, v));
    notifyListeners();
  }

  /// Your own name for someone, only on this phone; null or empty removes it.
  void setAlias(int userId, String? alias) {
    final p = _peers[userId];
    if (p == null) return;
    final a = alias?.trim() ?? '';
    p.alias = a.isEmpty || a == p.nickname ? null : a;
    _applyName(p);
    _persist(() => repo.upsertPeer(p));
    notifyListeners();
  }

  /// Shows [Peer.displayName] on their DM and on messages already here.
  void _applyName(Peer p) {
    final dm = _conversations['dm:${p.userId}'];
    if (dm != null && dm.title != p.displayName) {
      dm.title = p.displayName;
      _persist(() => repo.upsertConversation(dm));
    }
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        if (!m.outgoing &&
            m.senderUserId == p.userId &&
            m.senderName != p.displayName) {
          m.senderName = p.displayName;
          _persist(() => repo.upsertMessage(c.id, m));
        }
      }
    }
  }

  bool isBlocked(int? userId) => _peers[userId]?.blocked ?? false;
  List<Peer> get blockedPeers => peers.where((p) => p.blocked).toList();

  void setBlocked(int userId, bool blocked) {
    final p = _peers[userId];
    if (p == null) return;
    p.blocked = blocked;
    if (blocked) markRead('dm:$userId');
    _persist(() => repo.upsertPeer(p));
    notifyListeners();
  }

  /// False for messages from people you blocked. An SOS always shows: it
  /// could be real.
  bool isVisible(ChatMessage m) =>
      m.outgoing ||
      m.location?.kind == LocationKind.sos ||
      !isBlocked(m.senderUserId);

  /// What a chat shows (all of [Conversation.messages] except blocked people).
  List<ChatMessage> visibleMessages(Conversation c) =>
      c.messages.where(isVisible).toList();

  ChatMessage? lastVisible(Conversation c) {
    for (final m in c.messages.reversed) {
      if (isVisible(m) && !m.notice) return m;
    }
    return null;
  }

  // --------------------------------------------- pictures and chat style

  final Map<String, Uint8List> _blobs = {};

  /// A small saved picture: `bg:<conversation>` or `bg:main` (backgrounds).
  Uint8List? blob(String key) => _blobs[key];

  void setBlob(String key, Uint8List? data) {
    if (data == null) {
      if (_blobs.remove(key) == null) return;
    } else {
      _blobs[key] = data;
    }
    _persist(() => repo.setBlob(key, data));
    notifyListeners();
  }

  ChatStyle _mainStyle = const ChatStyle();

  /// The look of every chat without its own (DECISIONS #90).
  ChatStyle get mainStyle => _mainStyle;

  ChatStyle styleOf(Conversation c) => c.style ?? _mainStyle;

  static String backgroundKey(String? conversationId) =>
      'bg:${conversationId ?? 'main'}';

  /// The photo behind [c], if its style uses one.
  Uint8List? backgroundPhoto(Conversation c) => styleOf(c).photo
      ? blob(backgroundKey(c.style == null ? null : c.id))
      : null;

  /// Saves a look: for one chat, or for all of them ([conversationId] null).
  /// A null [style] makes that chat follow the main look again.
  void setStyle(
    String? conversationId,
    ChatStyle? style, {
    Uint8List? photo,
  }) {
    final usesPhoto = style?.photo ?? false;
    setBlob(
      backgroundKey(conversationId),
      usesPhoto ? photo ?? blob(backgroundKey(conversationId)) : null,
    );
    if (conversationId == null) {
      _mainStyle = style ?? const ChatStyle();
      final v = jsonEncode(_mainStyle.toJson());
      _persist(() => repo.setSetting(ChatStyle.settingKey, v));
      notifyListeners();
      return;
    }
    final c = _conversations[conversationId];
    if (c == null) return;
    c.style = style;
    _saveConversation(c);
  }

  // ------------------------------------------------------ delete for me only

  /// Late copies of a deleted message (a retry, a relay, the board's inbox,
  /// which keeps frames 1 h) are ignored this long.
  static const rememberDeletedFor = Duration(hours: 24);
  final Map<String, DateTime> _deleted = {};

  static String _deletedKey(String conv, int sender, int msgId) =>
      '$conv|$sender|$msgId';

  bool isDeleted(String conversationId, int senderUserId, int msgId) =>
      _deleted.containsKey(_deletedKey(conversationId, senderUserId, msgId));

  /// Deletes messages from this phone only. [now] stamps the reminder that
  /// keeps late copies away.
  void deleteForMe(
    String conversationId,
    Iterable<ChatMessage> gone,
    DateTime now,
  ) {
    final c = _conversations[conversationId];
    if (c == null) return;
    for (final m in gone.toList()) {
      if (!c.messages.remove(m)) continue;
      _persist(() => repo.deleteMessage(c.id, m));
      if (m.outgoing) continue;
      final key = _deletedKey(c.id, m.senderUserId, m.msgId);
      _deleted[key] = now;
      _persist(() => repo.addDeleted(key, now));
    }
    final incoming = c.messages.where((m) => !m.outgoing).length;
    if (c.unread > incoming) {
      c.unread = incoming;
      _persist(() => repo.upsertConversation(c));
    }
    notifyListeners();
  }

  void forgetOldDeletions(DateTime now) {
    final cutoff = now.subtract(rememberDeletedFor);
    _deleted.removeWhere((_, at) => at.isBefore(cutoff));
    _persist(() => repo.forgetDeletedBefore(cutoff));
  }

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
    var inFolder = false;
    for (final f in _folders) {
      inFolder = f.chats.remove(id) || inFolder;
    }
    if (inFolder) _saveFolders();
    setBlob(backgroundKey(id), null);
    notifyListeners();
  }

  Conversation ensureDirect(Peer p) {
    final id = 'dm:${p.userId}';
    final existing = _conversations[id];
    if (existing != null) return existing;
    final c = Conversation.direct(
      id: id,
      title: p.displayName,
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
      p.profileCode ??= _preCodes.remove(p.userId);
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
      if (dm != null && dm.title != existing.displayName) {
        dm.title = existing.displayName;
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
    _preVerified[userIdFromPublicKey(publicKey)] = Uint8List.fromList(
      publicKey,
    );
    _savePreVerified();
    notifyListeners();
  }

  /// True while a scanned key is waiting for its owner's ANNOUNCE.
  bool isPreVerified(int userId) => _preVerified.containsKey(userId);

  void _savePreVerified() {
    final v = _preVerified.values.map((k) => base64Url.encode(k)).join(',');
    _persist(() => repo.setSetting(_kPreVerified, v));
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

  /// A small line in the chat: no badge, no notification.
  void addNotice(String conversationId, ChatMessage m) {
    final c = _conversations[conversationId];
    if (c == null) return;
    c.messages.add(m);
    _persist(() => repo.upsertMessage(c.id, m));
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
      if (!isReading(conversationId)) {
        c.unread++;
        _persist(() => repo.upsertConversation(c));
      } else if (m.timer != DisappearTimer.off) {
        m.readAt = m.at;
        _persist(() => repo.upsertMessage(c.id, m));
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
    final id = loc.sosId;
    if (id != null && loc.ended && running?.location!.sosId != id) {
      return; // a late cancel of an older SOS: the running one stays on
    }
    if (id != null && running?.location!.sosId == id) {
      if (running!.location!.ended) return; // a late copy of one that's over
    } else if (id != null && running != null && !running.location!.ended) {
      // Its cancel never arrived; this is a new private SOS.
      running.location!.ended = true;
      _persist(() => repo.upsertMessage(conversationId, running));
    }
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
          ..untilStopped = loc.kind == LocationKind.live
              ? loc.untilStopped
              : r.untilStopped
          ..updatedAt = loc.updatedAt
          ..note = loc.kind == LocationKind.sos ? loc.note : r.note
          ..sosId = loc.sosId ?? r.sosId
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

  /// Updates a thumbnail bubble in place (loading progress, finished image).
  /// Only changes worth keeping (the finished image, the end state) are
  /// written to the database; progress is shown but not saved.
  void updateImage(
    String conversationId,
    int msgId,
    void Function(SharedImage i) change, {
    bool save = false,
  }) {
    final m = findMessage(conversationId, msgId);
    final i = m?.image;
    if (m == null || i == null) return;
    change(i);
    if (save) _persist(() => repo.upsertMessage(conversationId, m));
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
        if (!isVisible(m)) continue;
        final prev = best[m.senderUserId];
        if (prev != null && !l.updatedAt.isAfter(prev.location.updatedAt)) {
          continue;
        }
        best[m.senderUserId] = PersonLocation(
          userId: m.senderUserId,
          name: _peers[m.senderUserId]?.displayName ?? m.senderName,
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
            name: _peers[m.senderUserId]?.displayName ?? m.senderName,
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
  (String, ChatMessage)? get unfinishedOwnSos => _unfinishedSos(group: false);

  /// The same for a private SOS in a group chat.
  (String, ChatMessage)? get unfinishedGroupSos => _unfinishedSos(group: true);

  /// Your SOS bubbles whose "I'm safe" still has to go out.
  List<(String, ChatMessage)> get owedAllClears => [
    for (final c in _conversations.values)
      for (final m in c.messages)
        if (m.outgoing && (m.location?.safeOwed ?? false)) (c.id, m),
  ];

  (String, ChatMessage)? _unfinishedSos({required bool group}) {
    for (final c in _conversations.values) {
      for (final m in c.messages.reversed) {
        final l = m.location;
        if (!m.outgoing || l?.kind != LocationKind.sos) continue;
        if ((l!.sosId != null) != group) continue;
        if (l.ended) break; // the newest one here is over
        return (c.id, m);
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
  /// takes over the screen and buzzes (DECISIONS #88). Kept across restarts
  /// so a repeat of an SOS you already saw doesn't alarm again.
  final Set<int> _ackedSos = {};
  static const _kSosAcked = 'sos_acked';
  static const _maxAckedSos = 50;

  /// Stops the alarm for this SOS; its banner stays so you can find them.
  void acknowledgeSos(int msgId) {
    if (_ack(msgId)) notifyListeners();
  }

  /// Tells [ChatEventKind.sosSeen] listeners about a private SOS you saw.
  void _announceSeen(int msgId) {
    for (final c in _conversations.values) {
      for (final m in c.messages.reversed) {
        if (m.msgId != msgId || m.outgoing || m.location?.sosId == null) {
          continue;
        }
        _events.add(ChatEvent(ChatEventKind.sosSeen, c.id, message: m));
        return;
      }
    }
  }

  bool isSosAcknowledged(int msgId) => _ackedSos.contains(msgId);

  bool _ack(int msgId) {
    if (!_ackedSos.add(msgId)) return false;
    _announceSeen(msgId);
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

  /// False while the app is in the background: nothing counts as read then.
  bool foreground = true;

  /// The user is looking at this chat right now.
  bool isReading(String conversationId) =>
      foreground && openConversationId == conversationId;

  /// The chat was opened: clears the badge, and disappearing messages start
  /// counting down ([now]).
  void markRead(String conversationId, [DateTime? now]) {
    final c = _conversations[conversationId];
    if (c == null) return;
    var changed = false;
    for (final m in c.messages) {
      if (m.timer == DisappearTimer.off || m.readAt != null) continue;
      m.readAt = now ?? DateTime.now();
      changed = true;
      _persist(() => repo.upsertMessage(c.id, m));
    }
    if (c.unread != 0) {
      c.unread = 0;
      changed = true;
      _persist(() => repo.upsertConversation(c));
    }
    if (changed) notifyListeners();
  }

  // ------------------------------------------- effects, timers, pins, polls

  /// The effect played, or a hidden message was tapped open.
  void setEffectSeen(String conversationId, ChatMessage m) {
    if (m.effectSeen) return;
    m.effectSeen = true;
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
  }

  /// True while any message here has a disappearing timer.
  bool get hasTimedMessages => _conversations.values.any(
    (c) => c.messages.any((m) => m.timer != DisappearTimer.off),
  );

  /// Messages whose time is up, by conversation.
  Map<String, List<ChatMessage>> expiredMessages(DateTime now) => {
    for (final c in _conversations.values)
      if (c.messages.where((m) => _expired(m, now)).toList() case final gone
          when gone.isNotEmpty)
        c.id: gone,
  };

  static bool _expired(ChatMessage m, DateTime now) {
    final e = m.expiresAt;
    return e != null && !e.isAfter(now);
  }

  void notifyExpired(String conversationId) =>
      _events.add(ChatEvent(ChatEventKind.expired, conversationId));

  /// The chat's disappearing setting. False if a newer change is known.
  bool setTimer(String conversationId, DisappearTimer t, int sentAt) {
    final c = _conversations[conversationId];
    if (c == null || sentAt < c.timerSetAt) return false;
    if (sentAt == c.timerSetAt && t == c.timer) return false; // a repeat
    final changed = t != c.timer;
    c
      ..timer = t
      ..timerSetAt = sentAt;
    _saveConversation(c);
    return changed;
  }

  void setPin(String conversationId, MessagePin p) {
    final c = _conversations[conversationId];
    if (c == null) return;
    final old = c.pins[p.msgId];
    if (old != null && (p.at < old.at || (p.at == old.at && p.on == old.on))) {
      return;
    }
    c.pins[p.msgId] = p;
    // Unpinned ones are only kept to outvote late "pin" frames.
    if (c.pins.length > 40) {
      final oldest = c.pins.values.where((x) => !x.on).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      if (oldest.isNotEmpty) c.pins.remove(oldest.first.msgId);
    }
    _saveConversation(c);
  }

  /// Counts a vote. False when the poll isn't on this phone (yet).
  bool addVote(
    String conversationId,
    int pollId,
    int userId,
    int choice,
    int sentAt,
  ) {
    final m = findMessage(conversationId, pollId);
    final p = m?.poll;
    if (m == null || p == null) return false;
    if (p.closed || choice >= p.choices.length) return true;
    final old = p.votes[userId];
    if (old != null && (sentAt < old.$2 || (sentAt == old.$2 && choice == old.$1))) {
      return true;
    }
    p.votes[userId] = (choice, sentAt);
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
    return true;
  }

  /// Only the poll's sender can close it. False when it isn't here (yet).
  bool closePoll(String conversationId, int pollId, int by, List<int> counts) {
    final m = findMessage(conversationId, pollId);
    final p = m?.poll;
    if (m == null || p == null) return false;
    if (p.closed || m.senderUserId != by) return true;
    p.finalCounts = counts.take(p.choices.length).toList();
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
    return true;
  }

  /// [userId] tapped "I see it" on your private SOS [sosId].
  void addSosSeen(String conversationId, int sosId, int userId) {
    final c = _conversations[conversationId];
    if (c == null) return;
    for (final m in c.messages.reversed) {
      final l = m.location;
      if (!m.outgoing || l?.sosId != sosId) continue;
      if (!l!.seenBy.add(userId)) return;
      _persist(() => repo.upsertMessage(conversationId, m));
      notifyListeners();
      return;
    }
  }

  /// Saves changes someone made to [p] (profile fields).
  void savePeer(Peer p) {
    _persist(() => repo.upsertPeer(p));
    notifyListeners();
  }

  void setRoomAvatar(String conversationId, int? avatar) {
    final c = _conversations[conversationId];
    if (c == null) return;
    c.avatar = avatar;
    _saveConversation(c);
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

  /// A room message of yours was ACKed by [count] members (ROOM_ACK).
  void setHeardBy(int msgId, int count) {
    final found = findOutgoing(msgId);
    if (found == null) return;
    final (c, m) = found;
    if (m.heardBy >= count) return;
    m.heardBy = count;
    _persist(() => repo.upsertMessage(c.id, m));
    notifyListeners();
  }

  void setStatus(int msgId, DeliveryStatus status) {
    final found = findOutgoing(msgId);
    if (found == null) return;
    final (c, m) = found;
    if (m.status == status) return;
    // Never move backwards (e.g. a late TX_DONE after the ACK, or "handed"
    // again for a retry that's already on air). Failing is always allowed
    // until delivered.
    if (m.status == DeliveryStatus.delivered) return;
    if (m.status != DeliveryStatus.failed &&
        status != DeliveryStatus.failed &&
        status.index < m.status.index) {
      return;
    }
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
