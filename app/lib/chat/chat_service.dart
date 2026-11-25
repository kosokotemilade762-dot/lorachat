import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/key_ring.dart';
import '../crypto/mesh_crypto.dart';
import '../crypto/verify_code.dart';
import '../link/node_link.dart';
import '../protocol/ble_message.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';
import 'chat_store.dart';
import 'models.dart';
import 'payload_cipher.dart';
import 'user_id.dart';

/// Result of scanning someone's verification QR code.
enum VerifyOutcome {
  verified,

  /// We haven't heard this person yet: the key is saved and they become
  /// verified as soon as their ANNOUNCE arrives (DECISIONS #57).
  savedForLater,
  mismatch,
  yourOwn,
  notACode,
}

class _Pending {
  _Pending({
    required this.conversationId,
    required this.isDm,
    required this.inner,
    this.peerUserId,
  });
  final String conversationId;
  final bool isDm;
  final int? peerUserId;

  /// Inner plaintext, kept in RAM so a retry can re-encrypt it with a fresh nonce.
  final Uint8List inner;

  /// How many times the board has transmitted this DM so far.
  int attempts = 0;

  /// Running while we wait for the DM_ACK (or the next retry).
  Timer? ackTimer;
}

/// Glue between the board link and the chat store: builds and parses frames,
/// tracks delivery state. Knows nothing about widgets.
class ChatService {
  ChatService({
    required this.link,
    required this.store,
    required this.cipher,
    required this.keys,
    this.ackWaits = defaultAckWaits,
    this.ttl = 3,
    this.announceEvery = const Duration(minutes: 10),
    this.announceJitter = const Duration(minutes: 2),
    this.announceRepeat = const Duration(seconds: 20),
    this.announceReplyWindow = const Duration(seconds: 6),
    Random? random,
  }) : _rng = random ?? Random.secure() {
    _sub = link.messages.listen(_onMessage);
    link.addListener(_onLinkChanged);
  }

  static const meshRoomId = 'room:${MeshCrypto.meshRoomName}';
  static String roomId(String normalizedName) => 'room:$normalizedName';

  final NodeLink link;
  final ChatStore store;
  final PayloadCipher cipher;
  final KeyRing keys;

  /// ANNOUNCE period and ± jitter (PROTOCOL.md §5.6).
  final Duration announceEvery;
  final Duration announceJitter;
  Timer? _announceTimer;

  /// A second announce this long after connecting, in case the first one
  /// collided on the air (one lost announce used to mean a 10-minute wait).
  final Duration announceRepeat;
  Timer? _repeatTimer;

  /// When we hear someone new announce live, we announce back within this
  /// window (random delay), so they learn about us too (DECISIONS #57).
  final Duration announceReplyWindow;
  Timer? _replyTimer;
  DateTime? _lastAnnounceAt;

  /// Reply-announces and foreground announces are skipped if we announced
  /// this recently.
  static const announceMinGap = Duration(seconds: 60);

  /// PLAN.md §7.2: after each transmission of a DM, wait this long for the ACK.
  /// Waits 1–3 are followed by a retry (same msg_id, fresh nonce); after the
  /// last wait the DM shows "failed". So 4 transmissions in total (DECISIONS #37).
  static const defaultAckWaits = [
    Duration(seconds: 8),
    Duration(seconds: 20),
    Duration(seconds: 45),
    Duration(seconds: 45),
  ];
  final List<Duration> ackWaits;
  final int ttl;
  final Random _rng;

  late final StreamSubscription<BleMessage> _sub;
  final Map<int, _Pending> _pending = {};
  final Set<int> _seen = {}; // src * 2^32 + msgId of frames already handled
  final Set<String> _seenDmCopies =
      {}; // "src:msgId:nonce" of DMs already ACKed
  LinkState _lastState = LinkState.idle;

  // ---------------------------------------------------------------- rooms

  /// Makes sure the public #mesh room exists and has its key (Argon2 runs once,
  /// then the key is cached in secure storage).
  Future<void> ensureMeshRoom() async {
    const name = MeshCrypto.meshRoomName;
    if (!keys.hasRoom(name)) {
      final missing = await keys.loadRooms([name]);
      if (missing.isNotEmpty) {
        await keys.addRoom(name, await MeshCrypto.roomKey(name, ''));
      }
    }
    store.ensureRoom(meshRoomId, name, MeshCrypto.roomTag(keys.room(name)!));
  }

  /// Joins (or creates — same thing) a room. Returns (conversationId, null) or
  /// (null, user-facing error). Deriving the key takes about a second.
  Future<(String?, String?)> joinRoom(String nameInput, String password) async {
    final name = MeshCrypto.normalizeRoomName(nameInput);
    if (name == null) {
      return (null, 'Use 1–24 letters, numbers, - or _ (like #crew)');
    }
    if (name == MeshCrypto.meshRoomName && password.isNotEmpty) {
      return (null, '#mesh is the public room and has no password');
    }
    final key = await MeshCrypto.roomKey(name, password);
    await keys.addRoom(name, key);
    final id = roomId(name);
    final existing = store.conversation(id);
    if (existing != null && existing.roomTag != MeshCrypto.roomTag(key)) {
      // Same name, different password: a different room. Start it fresh.
      store.removeConversation(id);
    }
    store.ensureRoom(
      id,
      name,
      MeshCrypto.roomTag(key),
      joined: true,
      protectedRoom: password.isNotEmpty,
    );
    return (id, null);
  }

  /// Leaves a room: forgets its key and deletes its history. #mesh can't be left.
  Future<void> leaveRoom(String conversationId) async {
    final c = store.conversation(conversationId);
    if (c == null || c.kind != ConversationKind.room || c.id == meshRoomId) {
      return;
    }
    await keys.removeRoom(c.title);
    store.removeConversation(conversationId);
  }

  // ---------------------------------------------------------------- announce

  /// Broadcasts our nickname + public key (PROTOCOL.md §3.1, §5.6).
  /// Returns false when there's no board connected (or no nickname yet).
  Future<bool> announceNow() async {
    if (link.state != LinkState.connected || store.me.nickname.isEmpty) {
      return false;
    }
    _lastAnnounceAt = link.now();
    final payload = AnnouncePayload(
      publicKey: keys.identity.publicKey,
      nickname: store.me.nickname,
    ).encode();
    await link.send(
      BleSend(
        type: FrameType.announce,
        dst: broadcastId,
        ttl: ttl,
        msgId: _rng.nextInt(0xFFFFFFFF) + 1,
        payload: payload,
      ),
    );
    return true;
  }

  /// Announces unless we did so in the last [announceMinGap]
  /// (app back in the foreground, or someone new just announced).
  Future<void> announceIfStale() async {
    final last = _lastAnnounceAt;
    if (last != null && link.now().difference(last) < announceMinGap) return;
    await announceNow();
  }

  void _scheduleReplyAnnounce() {
    if (_replyTimer?.isActive ?? false) return;
    final windowMs = announceReplyWindow.inMilliseconds;
    final wait = Duration(
      milliseconds: 1000 + (windowMs <= 0 ? 0 : _rng.nextInt(windowMs)),
    );
    _replyTimer = Timer(wait, announceIfStale);
  }

  void _scheduleAnnounce() {
    _announceTimer?.cancel();
    final jitterMs = announceJitter.inMilliseconds;
    final wait =
        announceEvery +
        Duration(
          milliseconds: jitterMs == 0
              ? 0
              : _rng.nextInt(2 * jitterMs + 1) - jitterMs,
        );
    _announceTimer = Timer(wait, () {
      announceNow();
      _scheduleAnnounce();
    });
  }

  /// Sends [text] to a conversation, optionally quoting the message [replyTo]
  /// (its msg_id). Returns null on success or a short, user-facing reason why
  /// it couldn't be sent.
  Future<String?> sendText(
    String conversationId,
    String text, {
    int? replyTo,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 'Nothing to send';
    if (utf8.encode(trimmed).length > maxTextBytes) {
      return 'Message is too long';
    }
    final (conv, peer, nodeId, error) = _ready(conversationId);
    if (error != null) return error;

    final msgId = _rng.nextInt(0xFFFFFFFF) + 1;
    final now = link.now();
    store.addMessage(
      conversationId,
      ChatMessage(
        msgId: msgId,
        text: trimmed,
        outgoing: true,
        at: now,
        senderUserId: store.me.userId,
        senderName: store.me.nickname,
        replyTo: replyTo,
      ),
    );

    final inner = InnerPlaintext(
      sender: store.me.userId,
      sentAt: now.millisecondsSinceEpoch ~/ 1000,
      text: trimmed,
      replyTo: replyTo,
    ).encode();
    await _queue(msgId, conv!, peer, nodeId!, inner);
    return null;
  }

  /// Sets your reaction (1–6) on a message. Picking the reaction you already
  /// have removes it. Returns null on success or a user-facing reason.
  /// Reactions show at once; in DMs they're ACKed and retried like any DM,
  /// but a reaction that never arrives isn't flagged (DECISIONS #47).
  Future<String?> react(String conversationId, int msgId, int reaction) async {
    if (reaction < 1 || reaction > maxReaction) return 'Unknown reaction';
    final (conv, peer, nodeId, error) = _ready(conversationId);
    if (error != null) return error;
    final target = store.findMessage(conversationId, msgId);
    if (target == null) return 'Message not found';
    final me = store.me.userId;
    final value = target.reactions[me] == reaction ? 0 : reaction;
    store.setReaction(conversationId, msgId, me, value);
    final inner = InnerPlaintext.reaction(
      sender: me,
      sentAt: link.now().millisecondsSinceEpoch ~/ 1000,
      reactsTo: msgId,
      reaction: value,
    ).encode();
    await _queue(_rng.nextInt(0xFFFFFFFF) + 1, conv!, peer, nodeId!, inner);
    return null;
  }

  /// Checks that [conversationId] can be sent to right now.
  (Conversation?, Peer?, int?, String?) _ready(String conversationId) {
    final conv = store.conversation(conversationId);
    if (conv == null) return (null, null, null, 'Conversation not found');
    final nodeId = link.nodeInfo?.nodeId;
    if (link.state != LinkState.connected || nodeId == null) {
      return (null, null, null, 'Connect a board to send');
    }
    Peer? peer;
    if (conv.kind == ConversationKind.direct) {
      peer = store.peer(conv.peerUserId!);
      if (peer == null) return (null, null, null, 'Unknown contact');
    }
    return (conv, peer, nodeId, null);
  }

  Future<void> _queue(
    int msgId,
    Conversation conv,
    Peer? peer,
    int nodeId,
    Uint8List inner,
  ) async {
    final pending = _Pending(
      conversationId: conv.id,
      isDm: peer != null,
      peerUserId: peer?.userId,
      inner: inner,
    );
    _pending[msgId] = pending;
    await _transmit(msgId, pending, conv, nodeId);
  }

  /// Encrypts [p] with a fresh nonce and hands it to the board. Used for the
  /// first send and for every DM retry (same msg_id each time, PLAN.md §7.2).
  Future<void> _transmit(
    int msgId,
    _Pending p,
    Conversation conv,
    int nodeId,
  ) async {
    try {
      final Peer? peer = p.isDm ? store.peer(p.peerUserId!) : null;
      if (p.isDm && peer == null) throw StateError('peer gone');
      final nonce = _randomBytes(nonceLength);
      final type = p.isDm ? FrameType.dm : FrameType.roomMsg;
      final dst = p.isDm ? peer!.nodeId : broadcastId;
      final payloadLen =
          (p.isDm ? 4 : 2) + nonceLength + p.inner.length + macTagLength;
      final ad = Frame(
        type: type,
        ttl: 0,
        src: nodeId,
        dst: dst,
        msgId: msgId,
        payload: Uint8List(payloadLen),
      ).associatedData();
      final keyId = p.isDm ? 'dm:${peer!.userId}' : conv.id;
      final ct = await cipher.seal(keyId, p.inner, nonce: nonce, ad: ad);
      final payload = p.isDm
          ? DmPayload(
              toUser: peer!.userId,
              nonce: nonce,
              ciphertext: ct,
            ).encode()
          : RoomMsgPayload(
              roomTag: conv.roomTag!,
              nonce: nonce,
              ciphertext: ct,
            ).encode();
      await link.send(
        BleSend(type: type, dst: dst, ttl: ttl, msgId: msgId, payload: payload),
      );
    } catch (_) {
      _fail(msgId);
    }
  }

  /// No ACK yet: transmit again, or give up after the last wait.
  void _onAckWaitOver(int msgId) {
    final p = _pending[msgId];
    if (p == null) return;
    p.ackTimer = null;
    final conv = store.conversation(p.conversationId);
    final nodeId = link.nodeInfo?.nodeId;
    if (p.attempts >= ackWaits.length ||
        conv == null ||
        link.state != LinkState.connected ||
        nodeId == null) {
      _fail(msgId);
      return;
    }
    _transmit(msgId, p, conv, nodeId);
  }

  /// Number of transmissions so far for an outgoing DM still waiting for its ACK
  /// (null when not pending). Lets the UI say "retrying".
  int? attemptsFor(int msgId) => _pending[msgId]?.attempts;

  /// Re-sends a failed message as a new message.
  Future<String?> retry(String conversationId, int msgId) async {
    final found = store.findOutgoing(msgId);
    if (found == null || found.$2.status != DeliveryStatus.failed) return null;
    final error = await sendText(
      conversationId,
      found.$2.text,
      replyTo: found.$2.replyTo,
    );
    if (error == null) store.removeMessage(conversationId, msgId);
    return error;
  }

  /// Opens (or creates) the DM conversation with [peer].
  String openDirect(Peer peer) => store.ensureDirect(peer).id;

  void _fail(int msgId) {
    final p = _pending.remove(msgId);
    p?.ackTimer?.cancel();
    store.setStatus(msgId, DeliveryStatus.failed);
  }

  void _onLinkChanged() {
    final s = link.state;
    if (s == _lastState) return;
    final wasConnected = _lastState == LinkState.connected;
    _lastState = s;
    if (s == LinkState.connected) {
      link.send(const BleGetPeers());
      announceNow();
      _scheduleAnnounce();
      _repeatTimer?.cancel();
      _repeatTimer = Timer(announceRepeat, announceNow);
    } else if (wasConnected) {
      _announceTimer?.cancel();
      _repeatTimer?.cancel();
      _replyTimer?.cancel();
      // Anything the board hadn't transmitted yet is lost with the link.
      // DMs waiting for an ACK keep waiting; a retry that's due while the link
      // is down fails instead (see _onAckWaitOver).
      final queued = _pending.entries
          .where((e) => e.value.ackTimer == null)
          .map((e) => e.key)
          .toList();
      queued.forEach(_fail);
    }
  }

  Future<void> _onMessage(BleMessage m) async {
    switch (m) {
      case BleTxDone t:
        _onTxDone(t);
      case BleRecv r:
        await _onFrame(r.frame, r.rssi, ageS: 0, isPeerReplay: false);
      case BlePeer p:
        await _onFrame(p.frame, p.rssi, ageS: p.ageS, isPeerReplay: true);
      default:
        break;
    }
  }

  void _onTxDone(BleTxDone t) {
    final p = _pending[t.msgId];
    if (p == null || p.ackTimer != null) return; // e.g. our own DM_ACKs
    p.attempts++;
    if (t.status != TxStatus.sent) {
      // First try rejected by the board: tell the user now.
      // A rejected retry just counts as a lost attempt.
      if (p.attempts == 1) {
        _fail(t.msgId);
        return;
      }
    } else {
      store.setStatus(t.msgId, DeliveryStatus.transmitted);
    }
    if (p.isDm) {
      p.ackTimer = Timer(
        ackWaits[p.attempts - 1],
        () => _onAckWaitOver(t.msgId),
      );
    } else {
      _pending.remove(t.msgId);
    }
  }

  Future<void> _onFrame(
    Uint8List raw,
    int rssi, {
    required int ageS,
    required bool isPeerReplay,
  }) async {
    final Frame f;
    try {
      f = Frame.decode(raw);
    } on FrameFormatException {
      return;
    }
    // DMs skip this check: a retry reuses the msg_id, and we must ACK it
    // again in case our first ACK was lost (_onDm has its own dedupe).
    if (!isPeerReplay && f.type != FrameType.dm) {
      final key =
          f.src * 0x100000000 +
          f.msgId; // not `<< 32`: web ints are 32-bit for shifts
      if (!_seen.add(key)) return;
      if (_seen.length > 2048) _seen.remove(_seen.first);
    }
    try {
      switch (f.type) {
        case FrameType.announce:
          _onAnnounce(f, rssi, ageS, live: !isPeerReplay);
        case FrameType.roomMsg:
          await _onRoomMsg(f, rssi);
        case FrameType.dm:
          await _onDm(f, rssi);
        case FrameType.dmAck:
          await _onDmAck(f);
        default:
          break; // PING and unknown types: nothing to show
      }
    } on PayloadFormatException {
      return; // malformed payload: ignore
    }
  }

  void _onAnnounce(Frame f, int rssi, int ageS, {required bool live}) {
    final a = AnnouncePayload.decode(f.payload);
    final uid = userIdFromPublicKey(a.publicKey);
    if (uid == store.me.userId) return;
    // Someone new is on the air: they may have connected after our last
    // announce, so tell them about us (the bug where only one side could
    // verify the other).
    if (live && store.peer(uid) == null) _scheduleReplyAnnounce();
    // PLAN.md §7.4: a new key using a contact's nickname or board gets a warning.
    final replaced = store.keyChangeCandidate(
      userId: uid,
      nickname: a.nickname,
      nodeId: f.src,
    );
    store.upsertPeer(
      Peer(
        userId: uid,
        nickname: a.nickname,
        nodeId: f.src,
        publicKey: a.publicKey,
        lastSeen: link.now().subtract(Duration(seconds: ageS)),
        rssi: rssi,
        keyChangedFrom: replaced?.userId,
      ),
    );
  }

  // ---------------------------------------------------------------- verify

  /// Our own verification QR code text.
  String get myVerifyCode => VerifyCode.encode(keys.identity.publicKey);

  /// Checks a scanned QR code. With [expectUserId], the code must belong to
  /// that contact; otherwise any known person is accepted.
  VerifyOutcome verifyScanned(String code, {int? expectUserId}) {
    final pub = VerifyCode.decode(code);
    if (pub == null) return VerifyOutcome.notACode;
    final uid = userIdFromPublicKey(pub);
    if (uid == store.me.userId) return VerifyOutcome.yourOwn;
    if (expectUserId != null && uid != expectUserId) {
      return VerifyOutcome.mismatch;
    }
    final peer = store.peer(uid);
    if (peer == null) {
      store.addPreVerified(pub);
      return VerifyOutcome.savedForLater;
    }
    if (!_equal(peer.publicKey, pub)) return VerifyOutcome.mismatch;
    store.setVerified(uid, true);
    return VerifyOutcome.verified;
  }

  Future<void> _onRoomMsg(Frame f, int rssi) async {
    final p = RoomMsgPayload.decode(f.payload);
    for (final conv in store.allConversations.toList()) {
      if (conv.kind != ConversationKind.room || conv.roomTag != p.roomTag) {
        continue;
      }
      final plain = await cipher.open(
        conv.id,
        p.ciphertext,
        nonce: p.nonce,
        ad: f.associatedData(),
      );
      if (plain == null) continue; // tag collision: try the next room
      final inner = InnerPlaintext.decode(plain);
      if (inner.sender == store.me.userId) return;
      if (inner.isReaction) {
        store.setReaction(
          conv.id,
          inner.reactsTo!,
          inner.sender,
          inner.reaction!,
        );
      } else {
        store.addMessage(conv.id, _incoming(f, inner, rssi));
      }
      return;
    }
  }

  Future<void> _onDm(Frame f, int rssi) async {
    final p = DmPayload.decode(f.payload);
    if (p.toUser != store.me.userId) return;
    // The same copy arriving twice (e.g. via two relays) is ACKed once;
    // a retry has a fresh nonce, so it's ACKed again.
    final copy = '${f.src}:${f.msgId}:${base64Encode(p.nonce)}';
    if (!_seenDmCopies.add(copy)) return;
    if (_seenDmCopies.length > 512) _seenDmCopies.remove(_seenDmCopies.first);
    // Try the keys of every peer we know on the sending node.
    for (final peer in store.peers.where((x) => x.nodeId == f.src)) {
      final plain = await cipher.open(
        'dm:${peer.userId}',
        p.ciphertext,
        nonce: p.nonce,
        ad: f.associatedData(),
      );
      if (plain == null) continue;
      final inner = InnerPlaintext.decode(plain);
      if (inner.sender != peer.userId) continue;
      final conv = store.ensureDirect(peer);
      if (inner.isReaction) {
        // Idempotent, so a retried copy is harmless.
        store.setReaction(
          conv.id,
          inner.reactsTo!,
          peer.userId,
          inner.reaction!,
        );
      } else {
        final already = conv.messages.any(
          (m) => !m.outgoing && m.msgId == f.msgId,
        );
        if (!already) store.addMessage(conv.id, _incoming(f, inner, rssi));
      }
      await _sendAck(peer, f);
      return;
    }
  }

  Future<void> _sendAck(Peer peer, Frame dmFrame) async {
    final mac = await cipher.ackMac('dm:${peer.userId}', dmFrame.msgId);
    if (mac == null) return;
    final payload = DmAckPayload(
      toUser: peer.userId,
      ackedMsgId: dmFrame.msgId,
      mac: mac,
    ).encode();
    await link.send(
      BleSend(
        type: FrameType.dmAck,
        dst: dmFrame.src,
        ttl: ttl,
        msgId: _rng.nextInt(0xFFFFFFFF) + 1,
        payload: payload,
      ),
    );
  }

  Future<void> _onDmAck(Frame f) async {
    final a = DmAckPayload.decode(f.payload);
    if (a.toUser != store.me.userId) return;
    final p = _pending[a.ackedMsgId];
    if (p == null || !p.isDm) return;
    final expected = await cipher.ackMac('dm:${p.peerUserId}', a.ackedMsgId);
    if (expected == null || !_equal(expected, a.mac)) return;
    p.ackTimer?.cancel();
    _pending.remove(a.ackedMsgId);
    store.setStatus(a.ackedMsgId, DeliveryStatus.delivered);
  }

  ChatMessage _incoming(Frame f, InnerPlaintext inner, int rssi) {
    final peer = store.peer(inner.sender);
    return ChatMessage(
      msgId: f.msgId,
      text: inner.text,
      outgoing: false,
      at: link.now(),
      senderUserId: inner.sender,
      senderName:
          peer?.nickname ??
          'Unknown ${inner.sender.toRadixString(16).padLeft(8, '0')}',
      status: DeliveryStatus.delivered,
      rssi: rssi,
      replyTo: inner.replyTo,
    );
  }

  Uint8List _randomBytes(int n) =>
      Uint8List.fromList(List<int>.generate(n, (_) => _rng.nextInt(256)));

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  void dispose() {
    _announceTimer?.cancel();
    _repeatTimer?.cancel();
    _replyTimer?.cancel();
    _sub.cancel();
    link.removeListener(_onLinkChanged);
    for (final p in _pending.values) {
      p.ackTimer?.cancel();
    }
  }
}
