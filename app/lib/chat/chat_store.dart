import 'dart:async';
import 'dart:convert';
import 'dart:math' show max, min;

import 'package:flutter/foundation.dart';

import '../storage/chat_repository.dart';
import '../crypto/mesh_crypto.dart';
import '../crypto/user_id.dart';
import '../geo/geo.dart';
import '../protocol/payloads.dart'
    show
        DisappearTimer,
        PayloadFormatException,
        PhotoInfoBody,
        historyFor,
        maxPlaces,
        maxRemovedPlaces;
import 'models.dart';

part 'store/inbox.dart';
part 'store/locations.dart';
part 'store/photos.dart';
part 'store/places.dart';
part 'store/polls_and_pins.dart';
part 'store/recent.dart';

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

  /// Someone set a meet-up on the map; [ChatEvent.message] says so.
  meetUp,

  /// Another phone brought [ChatEvent.count] messages we missed.
  missed,
}

class ChatEvent {
  const ChatEvent(
    this.kind,
    this.conversationId, {
    this.message,
    this.byUserId,
    this.reaction,
    this.count = 0,
  });
  final ChatEventKind kind;
  final String conversationId;

  /// [incoming]: the new message. [reaction]: the message reacted to.
  final ChatMessage? message;

  /// [reaction]: who reacted, and with what (1–6).
  final int? byUserId;
  final int? reaction;

  /// [missed]: how many.
  final int count;
}

/// Chat state for the UI. Every change is written through to [repo]
/// (SQLite on the phone, in-memory in the web preview and tests).
class ChatStore extends _ChatStoreCore
    with
        _InboxTools,
        _StoredLocations,
        _StoredPhotos,
        _StoredPlaces,
        _PollsAndPins,
        _RecentFrames {
  ChatStore({required super.me, super.repo});

  static const maxPinnedChats = 9;

  static String backgroundKey(String? conversationId) =>
      'bg:${conversationId ?? 'main'}';

  /// Late copies of a deleted message (a retry, a relay, the board's inbox,
  /// which keeps frames 1 h) are ignored this long.
  static const rememberDeletedFor = Duration(hours: 24);

  static const _kSosAcked = 'sos_acked';

  /// Distance helper for widgets that have a position for "me".
  static double? distanceTo(GeoPoint? me, PersonLocation p) =>
      me == null || p.location.point == null
      ? null
      : Geo.distanceM(me, p.location.point!);
}

/// Conversations, people and messages, and saving them.
abstract class _ChatStoreCore extends ChangeNotifier {
  _ChatStoreCore({required this._me, ChatRepository? repo})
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

  /// Signing keys from those codes, the same way.
  final Map<int, Uint8List> _preSignKeys = {};

  /// A second signing key announced for somebody whose key we know: one of the
  /// two is a stranger's, and we can't tell which (PROTOCOL.md §5.13).
  final Map<int, Uint8List> _rivalKeys = {};

  /// Contacts you should be warned about because of that, and the ones whose
  /// warning you put away or settled (until the app closes).
  final Set<int> _keyDoubts = {};
  final Set<int> _doubtsSettled = {};

  /// The newest `sent_at` (unix seconds) of each person's live share and SOS
  /// per chat: an older one is late, or a recording (PROTOCOL.md §3.6.2).
  final Map<String, int> _sentMarks = {};
  static const _kSentMarks = 'sent_marks';

  /// Per chat; confirmed ones need a signature, so they get more room.
  static const _maxSentMarks = 400;
  static const _maxSureMarks = 2000;

  final _events = StreamController<ChatEvent>.broadcast();
  bool _hadFirstSuccess = false;
  Future<void> _writes = Future.value();

  /// Room -> msg_id -> its sealed frame.
  final Map<String, Map<int, KeptFrame>> _recent = {};

  void _hydratePhotos(List<SavedPhoto> saved);

  void _addRecent(KeptFrame k) {
    final room = _recent[k.room] ??= {};
    room[k.msgId] = k;
    if (room.length <= KeptFrame.maxPerRoom) return;
    final oldest = room.values.reduce(
      (a, b) => b.heardAt.isBefore(a.heardAt) ? b : a,
    );
    room.remove(oldest.msgId);
    _persist(() => repo.forgetRecent(oldest));
  }

  /// It was deleted here: remember it, but don't pass it on.
  void _dontPassOn(String room, int msgId) {
    final k = _recent[room]?[msgId];
    if (k == null || !k.canPassOn) return;
    final known = _recent[room]![msgId] = k.withoutFrame();
    _persist(() => repo.saveRecent(known));
  }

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

  /// #mesh used to be a public chat. Only its SOS entries stay
  /// (DECISIONS #125).
  void _keepOnlySos(Conversation c) {
    bool isSos(ChatMessage m) => m.location?.kind == LocationKind.sos;
    final gone = c.messages.where((m) => !isSos(m)).toList();
    if (gone.isEmpty && c.pins.isEmpty) return;
    // The last ones to come in are the unread ones.
    final incoming = c.messages.where((m) => !m.outgoing).toList();
    final unread = incoming.skip(max(0, incoming.length - c.unread));
    c.unread = unread.where(isSos).length;
    c.pins.clear(); // nothing can be unpinned there any more
    for (final m in gone) {
      c.messages.remove(m);
      _persist(() => repo.deleteMessage(c.id, m));
    }
    _persist(() => repo.upsertConversation(c));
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
        final [key, ...sign] = k.split('.');
        final pub = Uint8List.fromList(base64Url.decode(key));
        if (pub.length != 32) continue;
        final id = userIdFromPublicKey(pub);
        _preVerified[id] = pub;
        if (sign.isNotEmpty) _preSignKeys[id] = base64Url.decode(sign.first);
      } on FormatException {
        continue;
      }
    }
    for (final e in (data.settings[_kSentMarks] ?? '').split('\n')) {
      final i = e.lastIndexOf('=');
      final at = i < 0 ? null : int.tryParse(e.substring(i + 1));
      if (at != null) _sentMarks[e.substring(0, i)] = at;
    }
    for (final c in data.conversations) {
      if (c.id == 'room:${MeshCrypto.meshRoomName}') _keepOnlySos(c);
      for (final m in c.messages) {
        if (m.outgoing &&
            (m.carriedBy > 0 || m.onNet) &&
            (m.status == DeliveryStatus.queued ||
                m.status == DeliveryStatus.handed)) {
          // Sent once more, but others were carrying it anyway.
          m.status = DeliveryStatus.transmitted;
        }
        final stuck =
            m.outgoing &&
            (m.status == DeliveryStatus.queued ||
                // Handed to the board, but nobody waits for its answer now.
                m.status == DeliveryStatus.handed ||
                // Unless other phones carry it on (PROTOCOL.md §7.7), or it
                // waits on the internet (§8).
                (m.status == DeliveryStatus.transmitted &&
                    m.carriedBy == 0 &&
                    !m.onNet &&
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
    data.recent.forEach(_addRecent);
    _hydratePhotos(data.photos);
    final heard = int.tryParse(data.settings[_kHeardAt] ?? '');
    _heardAt = heard == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(heard);
    _mainStyle = ChatStyle.parse(data.settings[ChatStyle.settingKey]);
    for (final v in (data.settings[ChatStore._kSosAcked] ?? '').split(',')) {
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

  void _saveConversation(Conversation c) {
    _persist(() => repo.upsertConversation(c));
    notifyListeners();
  }

  List<ChatFolder> _folders = [];

  // --------------------------------------------- pictures and chat style

  final Map<String, Uint8List> _blobs = {};

  ChatStyle _mainStyle = const ChatStyle();

  // ------------------------------------------------------ delete for me only

  final Map<String, DateTime> _deleted = {};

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
    _recent.remove(id);
    _persist(() => repo.deleteConversation(id));
    var inFolder = false;
    for (final f in _folders) {
      inFolder = f.chats.remove(id) || inFolder;
    }
    if (inFolder) _saveFolders();
    setBlob(ChatStore.backgroundKey(id), null);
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
    if (existing != null && !listEquals(existing.publicKey, p.publicKey)) {
      return; // somebody else whose key gives the same short id
    }
    final Peer saved;
    var worthSaving = true;
    if (existing == null) {
      p.profileCode ??= _preCodes.remove(p.userId);
      final pre = _preVerified.remove(p.userId);
      final sign = _preSignKeys.remove(p.userId);
      if (pre != null) {
        if (listEquals(pre, p.publicKey)) {
          p.signKey = sign ?? p.signKey;
          p.verified = true;
          p.keyChangedFrom = null; // verified in person: no warning
        }
        _savePreVerified();
      }
      _peers[p.userId] = p;
      saved = p;
      _dropStrangers(p.userId);
      _applyName(p); // on what they wrote before we knew them
      if (p.keyChangedFrom != null) {
        _events.add(ChatEvent(ChatEventKind.keyChanged, 'dm:${p.userId}'));
      }
    } else {
      final sign = p.signKey;
      final last = _peerSavedAt[p.userId];
      worthSaving =
          existing.nickname != p.nickname ||
          existing.nodeId != p.nodeId ||
          sign != null && !listEquals(existing.signKey, sign) ||
          p.provenAt > 0 && p.provenAt != existing.provenAt ||
          last == null ||
          p.lastSeen.difference(last).abs() >= heardAgainAfter;
      existing
        ..nickname = p.nickname
        ..nodeId = p.nodeId
        ..lastSeen = p.lastSeen
        ..rssi = p.rssi ?? existing.rssi
        ..signKey = p.signKey ?? existing.signKey
        ..provenAt = p.provenAt > 0 ? p.provenAt : existing.provenAt;
      saved = existing;
      final dm = _conversations['dm:${p.userId}'];
      if (dm != null && dm.title != existing.displayName) {
        dm.title = existing.displayName;
        _persist(() => repo.upsertConversation(dm));
      }
    }
    if (!worthSaving) return;
    _peerSavedAt[p.userId] = p.lastSeen;
    _persist(() => repo.upsertPeer(saved));
    notifyListeners();
  }

  /// Someone heard again within this time, with nothing new, isn't saved or
  /// redrawn: a flood of announces must not keep the phone busy.
  static const heardAgainAfter = Duration(seconds: 10);
  final Map<int, DateTime> _peerSavedAt = {};

  /// A contact = someone you've messaged directly or verified.
  /// Only contacts trigger the key-change warning (nicknames aren't unique).
  bool isContact(Peer p) {
    if (p.verified) return true;
    final dm = _conversations['dm:${p.userId}'];
    return dm != null && dm.messages.isNotEmpty;
  }

  /// People you have nothing to do with, so far.
  static const maxStrangers = 200;

  /// Announces cost nothing to make up, so strangers can't fill the phone:
  /// the ones not heard for longest go (never [keep], who just came).
  void _dropStrangers(int keep) {
    final strangers = _peers.values
        .where(
          (p) =>
              p.userId != keep &&
              !p.blocked &&
              !p.scannedMe &&
              p.alias == null &&
              p.profileCode == null &&
              !isContact(p),
        )
        .toList();
    if (strangers.length < maxStrangers) return;
    strangers.sort((a, b) => a.lastSeen.compareTo(b.lastSeen));
    for (final p in strangers.take(strangers.length - maxStrangers + 1)) {
      _peers.remove(p.userId);
      _peerSavedAt.remove(p.userId);
      _rivalKeys.remove(p.userId);
      _persist(() => repo.deletePeer(p.userId));
    }
  }

  Uint8List? rivalSignKey(int userId) => _rivalKeys[userId];

  /// Two people claim to be this contact.
  bool hasKeyDoubt(int userId) => _keyDoubts.contains(userId);

  /// Whether [p] needs a warning in the list.
  bool needsKeyCheck(Peer p) =>
      p.keyChangedFrom != null || hasKeyDoubt(p.userId);

  /// [key] signed an ANNOUNCE for someone whose key we know to be another one.
  void addRivalKey(int userId, Uint8List key) {
    final p = _peers[userId];
    if (p == null) return;
    _rivalKeys[userId] = key;
    if (!isContact(p) ||
        _doubtsSettled.contains(userId) ||
        !_keyDoubts.add(userId)) {
      return;
    }
    _events.add(ChatEvent(ChatEventKind.keyChanged, 'dm:$userId'));
    notifyListeners();
  }

  void dismissKeyDoubt(int userId) {
    _doubtsSettled.add(userId);
    if (_keyDoubts.remove(userId)) notifyListeners();
  }

  /// [key] is really theirs: you scanned it. What another one signed no longer
  /// counts as theirs.
  void settleSignKey(Peer p, Uint8List key) {
    _rivalKeys.remove(p.userId);
    if (!listEquals(p.signKey, key)) {
      for (final c in _conversations.values) {
        for (final m in c.messages) {
          final l = m.location;
          if (m.outgoing || m.senderUserId != p.userId || l == null) continue;
          if (l.kind != LocationKind.sos || l.ended) continue;
          if (l.proof == SosProof.confirmed) {
            l.proof = SosProof.none;
          } else if (l.proof == SosProof.disputed &&
              listEquals(l.signedBy, key)) {
            l.proof = SosProof.confirmed;
          } else {
            continue;
          }
          _persist(() => repo.upsertMessage(c.id, m));
        }
      }
      p
        ..signKey = key
        ..provenAt = 0;
      _persist(() => repo.upsertPeer(p));
    }
    dismissKeyDoubt(p.userId);
    notifyListeners();
  }

  /// The signing key from a QR code scanned before we heard them.
  Uint8List? preSignKey(int userId) => _preSignKeys[userId];

  /// The contact that a newly heard key might be replacing (PLAN.md §7.4):
  /// same nickname (ignoring case) or same board, but a different key.
  Peer? keyChangeCandidate({
    required int userId,
    required String nickname,
    required int? nodeId,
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
  void addPreVerified(Uint8List publicKey, {Uint8List? signKey}) {
    final id = userIdFromPublicKey(publicKey);
    _preVerified[id] = Uint8List.fromList(publicKey);
    if (signKey != null) _preSignKeys[id] = signKey;
    _savePreVerified();
    notifyListeners();
  }

  /// True while a scanned key is waiting for its owner's ANNOUNCE.
  bool isPreVerified(int userId) => _preVerified.containsKey(userId);
  Iterable<int> get preVerified => _preVerified.keys;

  /// Somebody's key, also if all we have is their code.
  Uint8List? publicKeyOf(int userId) =>
      _peers[userId]?.publicKey ?? _preVerified[userId];

  void _savePreVerified() {
    final v = _preVerified.entries
        .map((e) {
          final sign = _preSignKeys[e.key];
          return [e.value, ?sign].map(base64Url.encode).join('.');
        })
        .join(',');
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
    final missed = m.missedFrom != null;
    // One we missed goes where it would have been.
    final after = missed
        ? c.messages.lastIndexWhere((x) => !x.at.isAfter(m.at)) + 1
        : c.messages.length;
    c.messages.insert(after, m);
    _persist(() => repo.upsertMessage(c.id, m));
    if (!m.outgoing) {
      if (!isReading(conversationId)) {
        c.unread++;
        _persist(() => repo.upsertConversation(c));
      } else if (m.timer != DisappearTimer.off) {
        m.readAt = m.at;
        _persist(() => repo.upsertMessage(c.id, m));
      }
      if (!missed) {
        _events.add(ChatEvent(event, conversationId, message: m));
      }
    }
    notifyListeners();
  }

  /// [m] is the original of a copy we have: same place, reactions kept.
  void replaceCopy(String conversationId, ChatMessage m) {
    final list = _conversations[conversationId]?.messages;
    final i =
        list?.indexWhere(
          (x) =>
              x.copied &&
              x.msgId == m.msgId &&
              x.senderUserId == m.senderUserId,
        ) ??
        -1;
    if (i < 0) return;
    m.reactions.addAll(list![i].reactions);
    list[i] = m;
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
  }

  /// When anybody was last heard, also before a restart.
  DateTime? get heardAt => _heardAt;
  DateTime? _heardAt;
  static const _kHeardAt = 'heard_at';
  void saveHeardAt(DateTime at) {
    _heardAt = at;
    saveSetting(_kHeardAt, '${at.millisecondsSinceEpoch}');
  }

  /// All that another phone had for us is in: one event, not one each.
  void notifyMissed(String conversationId, int count) => _events.add(
    ChatEvent(ChatEventKind.missed, conversationId, count: count),
  );

  // ------------------------------------------------------------- locations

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

  /// SOS bubbles (msg ids) you tapped "I see it" on. Until then the SOS
  /// takes over the screen and buzzes (DECISIONS #88). Kept across restarts
  /// so a repeat of an SOS you already saw doesn't alarm again.
  final Set<int> _ackedSos = {};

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
  /// [count] phones carry this DM, because nobody confirmed it.
  void setCarriedBy(int msgId, int count) {
    final found = findOutgoing(msgId);
    if (found == null || found.$2.carriedBy == count) return;
    final (c, m) = found;
    m.carriedBy = count;
    _persist(() => repo.upsertMessage(c.id, m));
    notifyListeners();
  }

  /// A relay on the internet took it.
  void setOnNet(int msgId) {
    final found = findOutgoing(msgId);
    if (found == null || found.$2.onNet) return;
    final (c, m) = found;
    m.onNet = true;
    _persist(() => repo.upsertMessage(c.id, m));
    notifyListeners();
  }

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

  void removeMessage(String conversationId, int msgId) {
    final c = _conversations[conversationId];
    if (c == null) return;
    final gone = c.messages.where((m) => m.msgId == msgId).toList();
    c.messages.removeWhere((m) => m.msgId == msgId);
    for (final m in gone) {
      _persist(() => repo.deleteMessage(c.id, m));
    }
    _dontPassOn(c.id, msgId);
    notifyListeners();
  }

  @override
  void dispose() {
    _events.close();
    super.dispose();
  }

  // ------------------------------------------- what the core uses of its parts

  void _saveFolders();
  void _applyName(Peer p);
  bool isBlocked(int? userId);
  bool isVisible(ChatMessage m);
  ChatMessage? lastVisible(Conversation c);
  void setBlob(String key, Uint8List? data);
}
