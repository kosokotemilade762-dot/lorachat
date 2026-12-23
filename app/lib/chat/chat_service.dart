import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../crypto/key_ring.dart';
import '../crypto/mesh_crypto.dart';
import '../crypto/payload_cipher.dart';
import '../crypto/user_id.dart';
import '../crypto/verify_code.dart';
import '../geo/geo.dart';

import 'package:flutter/foundation.dart';

import '../link/node_link.dart';
import '../media/image_shrink.dart';
import '../media/image_transfer.dart';
import '../protocol/ble_message.dart';
import '../protocol/frame.dart';
import '../protocol/image_payloads.dart';
import '../protocol/payloads.dart';
import 'chat_store.dart';
import 'room_invite.dart';
import 'models.dart';

/// Result of scanning someone's verification QR code.
enum VerifyOutcome {
  verified,

  /// We haven't heard this person yet: the key is saved and they become
  /// verified as soon as their ANNOUNCE arrives (DECISIONS #88).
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
    required this.bubbleId,
    required this.ttl,
    this.peerUserId,
    this.repeat = false,
    this.imageOffer = false,
    this.roomAck = false,
    this.demo = false,
    this.onResult,
  });
  final String conversationId;

  /// Sent through the demo board: a retry must never cross over to the real
  /// radio, or the other way round.
  final bool demo;

  /// Told once whether the first try really went out over the radio.
  void Function(bool sent)? onResult;

  void report(bool sent) {
    onResult?.call(sent);
    onResult = null;
  }

  /// A room text: wait for a ROOM_ACK and retry (PROTOCOL.md §5.11).
  final bool roomAck;
  final bool isDm;

  /// An IMG_OFFER: sent, ACKed and retried exactly like a DM (PROTOCOL §3.8.2).
  final bool imageOffer;
  final int? peerUserId;

  /// msg_id of the bubble this frame belongs to. Usually the frame's own
  /// msg_id; for live-location updates and SOS repeats, the first frame's.
  final int bubbleId;
  final int ttl;

  /// Inner plaintext, kept in RAM so a retry can re-encrypt it with a fresh nonce.
  final Uint8List inner;

  /// Room location frames: send the identical frame once more after
  /// [ChatService.roomRepeatAfter] (DECISIONS #66).
  final bool repeat;

  /// The exact message handed to the board (for [repeat]).
  BleSend? sent;

  /// How many times the board has transmitted this DM so far.
  int attempts = 0;

  /// Running while we wait for the DM_ACK (or the next retry).
  Timer? ackTimer;

  /// Running while we wait for the board's TX_DONE.
  Timer? txTimer;

  void cancelTimers() {
    ackTimer?.cancel();
    txTimer?.cancel();
  }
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
    this.roomRepeatAfter = const Duration(seconds: 20),
    this.announceEvery = const Duration(minutes: 10),
    this.announceJitter = const Duration(minutes: 2),
    this.announceRepeat = const Duration(seconds: 20),
    this.announceReplyWindow = const Duration(seconds: 6),
    Random? random,
  }) : _rng = random ?? Random.secure() {
    images =
        ImageTransfers(
            cipher: cipher,
            send: link.send,
            myUserId: () => store.me.userId,
            now: link.now,
            random: _rng,
            ttl: ttl,
          )
          ..onIncomingChanged = _onIncomingImage
          ..onOutgoingChanged = _onOutgoingImage;
    _sub = link.messages.listen(_onMessage);
    _storeSub = store.events.listen((e) {
      if (e.kind == ChatEventKind.sosSeen) _tellSosSeen(e);
    });
    if (store.hasTimedMessages) _watchExpiry();
    link.addListener(_onLinkChanged);
  }

  /// Thumbnail transfers (PROTOCOL.md §3.8).
  late final ImageTransfers images;

  /// The board's last STATUS (air rate, airtime, queue); null until one
  /// arrives, and with firmware that doesn't send STATUS.
  final ValueNotifier<BleStatus?> boardStatus = ValueNotifier(null);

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
  /// window (random delay), so they learn about us too (DECISIONS #88).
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

  /// Room location frames (pins, live updates) aren't ACKed, so each one is
  /// sent a second time, byte for byte, this long after the first
  /// (DECISIONS #66). Relays that heard the first copy drop the second; ones
  /// that missed it pass it on.
  final Duration roomRepeatAfter;

  /// bubble msg_id -> msg_id of the room frame whose repeat is due.
  final Map<int, int> _repeatFrame = {};
  final Map<int, Timer> _repeatTimers = {};

  /// A peer heard below this (dBm) is on a weak link: DM retries wait
  /// [weakLinkWaitFactor] times longer, so a slow ACK coming back over
  /// relays isn't crowded out by our own retry (DECISIONS #66).
  /// Room texts without a ROOM_ACK are sent again after these waits, then
  /// left "on air" (PROTOCOL.md §5.11).
  static const roomAckWaits = [Duration(seconds: 15), Duration(seconds: 30)];

  /// Only phones that heard a room text straight from the sender's board (no
  /// relay) ACK it, with TTL 0, after a random wait in this window ...
  static const roomAckMinDelay = Duration(seconds: 1);
  static const roomAckMaxDelay = Duration(seconds: 3);

  /// ... unless they already heard this many ROOM_ACKs for it ...
  static const roomAckEnough = 2;

  /// ... and in a crowd only some of them: each ACKs with probability
  /// min(1, this / boards heard directly in the last 10 min). Simulator
  /// sweep: DECISIONS #76.
  static const roomAckTarget = 6;
  static const directWindow = Duration(minutes: 10);

  /// A failed DM is sent again when its recipient announces within this time.
  static const resendFailedWithin = Duration(hours: 1);

  static const weakLinkDbm = -110;
  static const weakLinkWaitFactor = 1.5;

  /// SOS goes as far as the mesh allows (PROTOCOL.md §3.6.2).
  // Boards cap every frame at 4 hops (crowd safety, DECISIONS #72).
  static const sosTtl = ttlCap;

  /// bubble msg_id -> msg_id of its newest frame (live shares and SOS).
  final Map<int, int> _latestFrame = {};
  final Random _rng;

  late final StreamSubscription<BleMessage> _sub;
  late final StreamSubscription<ChatEvent> _storeSub;

  // Hooks for ProfileService (PROTOCOL.md §3.6.3).
  void Function(Peer peer, ProfileReqBody req)? onProfileRequest;
  void Function(Peer peer, ProfileBody profile)? onProfile;
  void Function(Peer peer)? onPeerHeard;

  /// A profile picture finished loading.
  void Function(int userId, Uint8List bytes)? onProfilePicture;

  /// Whether to accept a profile picture from someone (you scanned them).
  bool Function(Peer peer)? wantsProfileFrom;
  final Map<int, _Pending> _pending = {};
  final Set<int> _seen = {}; // src * 2^32 + msgId of frames already handled

  /// ROOM_ACKers heard per acked room message, "src:msgId" -> node ids.
  final Map<String, Set<int>> _roomAckers = {};

  /// Our pending ROOM_ACKs (random delay running), by "src:msgId".
  final Map<String, Timer> _roomAckTimers = {};

  /// Boards heard with no relay (frame TTL not spent), node id -> when.
  final Map<int, DateTime> _directHeard = {};

  /// Failed DMs already re-sent once when their recipient announced.
  final Set<int> _autoResent = {};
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
    return (await _joinWithKey(name, key, password.isNotEmpty), null);
  }

  /// Joins the room in a scanned invite QR code (PROTOCOL.md §5.12, fix 1).
  /// Returns the conversation id. #mesh just opens.
  Future<String> joinInvite(RoomInvite invite) async {
    if (invite.name == MeshCrypto.meshRoomName) return meshRoomId;
    return _joinWithKey(invite.name, invite.key, invite.protectedRoom);
  }

  /// An invite QR code for a room you're in, or null (#mesh, or no key).
  RoomInvite? inviteFor(String conversationId) {
    final c = store.conversation(conversationId);
    if (c == null || c.kind != ConversationKind.room || c.id == meshRoomId) {
      return null;
    }
    final key = keys.room(c.title);
    if (key == null) return null;
    return RoomInvite(name: c.title, key: key, protectedRoom: c.protectedRoom);
  }

  Future<String> _joinWithKey(
    String name,
    Uint8List key,
    bool protected,
  ) async {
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
      protectedRoom: protected,
    );
    return id;
  }

  /// Leaves a room: forgets its key and deletes its history. #mesh can't be left.
  /// While your SOS or live location runs there, leaving would also stop
  /// "I'm safe" from reaching the group: returns why you can't, or null.
  String? cantLeave(String conversationId) {
    final messages =
        store.conversation(conversationId)?.messages ?? const <ChatMessage>[];
    for (final m in messages) {
      if (!m.outgoing || m.location == null) continue;
      final why = cantDelete(m);
      if (why != null) return why;
      if (m.location!.safeOwed) {
        return 'Your "I\'m safe" still has to go out to this group';
      }
    }
    return null;
  }

  Future<void> leaveRoom(String conversationId) async {
    if (cantLeave(conversationId) != null) return;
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

  /// The ANNOUNCE interval for [peers] people heard lately (DECISIONS #72):
  /// [base] with up to 10 peers, then longer in proportion, at most 3 × base.
  /// In a crowd, announces would otherwise use a big share of the airtime.
  static Duration adaptiveAnnounceInterval(Duration base, int peers) {
    final factor = (peers / 10).clamp(1.0, 3.0);
    return base * factor;
  }

  /// Peers heard within the last 30 minutes.
  int get recentPeerCount {
    final since = link.now().subtract(const Duration(minutes: 30));
    return store.peers.where((p) => p.lastSeen.isAfter(since)).length;
  }

  void _scheduleAnnounce() {
    _announceTimer?.cancel();
    final peers = recentPeerCount;
    final every = adaptiveAnnounceInterval(announceEvery, peers);
    final jitterMs = adaptiveAnnounceInterval(
      announceJitter,
      peers,
    ).inMilliseconds;
    final wait =
        every +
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
  ///
  /// [urgent] (fix 10): the receiver's phone alerts loudly until they open
  /// it. DMs and private rooms only (not #mesh); it can't also be a reply.
  Future<String?> sendText(
    String conversationId,
    String text, {
    int? replyTo,
    bool urgent = false,
    MessageEffect effect = MessageEffect.none,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 'Nothing to send';
    if (urgent && conversationId == meshRoomId) {
      return 'Urgent works in direct messages and private rooms';
    }
    if (effect.fullScreen && conversationId == meshRoomId) {
      return "Full-screen effects don't work in #mesh";
    }
    if (urgent) replyTo = null;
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
        urgent: urgent,
        effect: effect,
        timer: conv!.timer,
        readAt: now, // you wrote it: your copy counts down from now
      ),
    );
    if (conv.timer != DisappearTimer.off) _watchExpiry();

    final inner = InnerPlaintext(
      sender: store.me.userId,
      sentAt: now.millisecondsSinceEpoch ~/ 1000,
      text: trimmed,
      replyTo: replyTo,
      urgent: urgent,
      effect: effect.code,
      timer: conv.timer.index,
    ).encode();
    await _queue(msgId, conv, peer, nodeId!, inner, roomAck: peer == null);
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

  // ---------------------------------------------------------------- images

  /// Sends a thumbnail in a DM (PROTOCOL.md §3.8): the offer goes now, like a
  /// DM; the rest is sent when the other phone asks for it. Returns null on
  /// success or a user-facing reason.
  Future<String?> sendImage(String conversationId, Thumbnail thumb) async {
    if (thumb.size < 1 || thumb.size > maxImageBytes) {
      return 'Thumbnail is too big';
    }
    final (conv, peer, nodeId, error) = _ready(conversationId);
    if (error != null) return error;
    if (peer == null) return 'Thumbnails can only be sent in direct messages';
    final msgId = _rng.nextInt(0xFFFFFFFF) + 1;
    final now = link.now();
    final offer = await images.newOffer(
      thumb: thumb,
      peerUserId: peer.userId,
      peerNodeId: peer.nodeId,
      offerMsgId: msgId,
      sentAt: now.millisecondsSinceEpoch ~/ 1000,
    );
    if (offer == null) return 'No key for this contact yet';
    final inner = offer.encode();
    store.addMessage(
      conversationId,
      ChatMessage(
        msgId: msgId,
        text: SharedImage.previewText,
        outgoing: true,
        at: now,
        senderUserId: store.me.userId,
        senderName: store.me.nickname,
        image: SharedImage(
          offer: inner,
          width: thumb.width,
          height: thumb.height,
          size: thumb.size,
          chunks: offer.chunks,
          bytes: thumb.bytes,
        ),
        timer: conv!.timer,
        readAt: now,
      ),
    );
    if (conv.timer != DisappearTimer.off) _watchExpiry();
    await _queue(msgId, conv, peer, nodeId!, inner, imageOffer: true);
    return null;
  }

  /// The user tapped a thumbnail placeholder (or "try again"). Returns null
  /// or a user-facing reason.
  Future<String?> loadImage(String conversationId, int msgId) async {
    final conv = store.conversation(conversationId);
    final m = store.findMessage(conversationId, msgId);
    final img = m?.image;
    if (conv == null || m == null || img == null || m.outgoing) {
      return 'Thumbnail not found';
    }
    if (img.state == ImageState.complete) return null;
    if (link.state != LinkState.connected) return 'Connect a board to load';
    final peer = store.peer(conv.peerUserId ?? -1);
    if (peer == null) return 'Unknown contact';
    if (images.incoming(peer.userId, msgId) == null) {
      // After a restart: the offer comes back from the database.
      final ImageOfferInner offer;
      try {
        offer = ImageOfferInner.decode(img.offer);
      } on PayloadFormatException {
        return "Thumbnail can't be loaded";
      }
      await images.restoreIncoming(
        peerUserId: peer.userId,
        peerNodeId: peer.nodeId,
        offerMsgId: msgId,
        offer: offer,
      );
    }
    await images.load(peer.userId, msgId);
    return null;
  }

  /// Changes the board's air rate (PROTOCOL.md §6.1). The board answers with
  /// STATUS ([boardStatus]).
  Future<void> setAirRate(int code) => link.send(BleSetRadio(code));

  /// Sets the board's TX power (fix 8); the answer arrives as STATUS.
  Future<void> setTxPower(int dbm) => link.send(BleSetPower(dbm));

  void _onIncomingImage(IncomingImage img) {
    if (img.offer.mime == imageMimeProfile) {
      final bytes = img.bytes;
      if (bytes != null) onProfilePicture?.call(img.peerUserId, bytes);
      return;
    }
    final state = switch (img.state) {
      IncomingImageState.offered => ImageState.offered,
      IncomingImageState.loading => ImageState.loading,
      IncomingImageState.complete => ImageState.complete,
      IncomingImageState.incomplete => ImageState.incomplete,
      IncomingImageState.failed => ImageState.failed,
    };
    final done = img.isDone || state == ImageState.incomplete;
    store.updateImage('dm:${img.peerUserId}', img.offerMsgId, (i) {
      i
        ..state = state
        ..received = img.received
        ..bytes = img.bytes ?? i.bytes;
    }, save: done);
  }

  void _onOutgoingImage(OutgoingImage o) {
    store.updateImage('dm:${o.peerUserId}', o.offerMsgId, (i) {
      i.chunksSent = o.chunksSent;
    });
  }

  // ---------------------------------------------------------------- location

  /// Shares a one-off pin of [fix] (PROTOCOL.md §3.6.2). Returns null on
  /// success or a user-facing reason.
  Future<String?> sendPin(
    String conversationId,
    GeoFix fix, {
    bool approximate = false,
  }) async {
    final (conv, peer, nodeId, error) = _ready(conversationId);
    if (error != null) return error;
    final now = link.now();
    final msgId = _rng.nextInt(0xFFFFFFFF) + 1;
    store.addMessage(
      conversationId,
      _ownLocationMessage(
        msgId,
        now,
        SharedLocation(
          kind: LocationKind.pin,
          updatedAt: now,
          point: fix.point,
          accuracyM: fix.accuracyByte,
          approximate: approximate,
        ),
      ),
    );
    await _queue(
      msgId,
      conv!,
      peer,
      nodeId!,
      _locationInner(now, fix, LocationMode.pin, 0),
      repeat: true,
    );
    return null;
  }

  /// Starts a live share ([bubbleId] null: adds a bubble) or sends the next
  /// update of one. Returns the bubble's msg_id, or a user-facing error.
  Future<(int?, String?)> sendLive(
    String conversationId,
    GeoFix fix, {
    required DateTime until,
    int? bubbleId,
    bool approximate = false,
    bool untilStopped = false,
  }) async {
    final (conv, peer, nodeId, error) = _ready(conversationId);
    if (error != null) return (null, error);
    final now = link.now();
    // 255 = until stopped; timed shares use 1-254 (DECISIONS #83).
    final minutes = untilStopped
        ? LocationBody.untilStoppedMinutes
        : ((until.difference(now).inSeconds + 59) ~/ 60).clamp(1, 254);
    final inner = _locationInner(now, fix, LocationMode.live, minutes);
    if (bubbleId == null) {
      final id = _rng.nextInt(0xFFFFFFFF) + 1;
      store.addMessage(
        conversationId,
        _ownLocationMessage(
          id,
          now,
          SharedLocation(
            kind: LocationKind.live,
            updatedAt: now,
            point: fix.point,
            accuracyM: fix.accuracyByte,
            liveUntil: until,
            approximate: approximate,
            untilStopped: untilStopped,
          ),
        ),
      );
      _latestFrame[id] = id;
      await _queue(id, conv!, peer, nodeId!, inner, repeat: true);
      return (id, null);
    }
    store.updateLocation(conversationId, bubbleId, (l) {
      l
        ..point = fix.point
        ..accuracyM = fix.accuracyByte
        ..liveUntil = until
        ..untilStopped = untilStopped
        ..updatedAt = now;
    });
    await _queueUpdate(bubbleId, conv!, peer, nodeId!, inner, repeat: true);
    return (bubbleId, null);
  }

  /// Ends a live share: one LIVE_END with the last position.
  Future<String?> endLive(String conversationId, int bubbleId) async {
    final bubble = store.findMessage(conversationId, bubbleId);
    final last = bubble?.location;
    if (last == null || last.point == null) return 'Share not found';
    final now = link.now();
    store.updateLocation(conversationId, bubbleId, (l) {
      l
        ..ended = true
        ..liveUntil = now
        ..updatedAt = now;
    });
    final (conv, peer, nodeId, error) = _ready(conversationId);
    if (error != null) return error;
    final fix = GeoFix(
      last.point!,
      accuracyM: last.accuracyM.toDouble(),
      at: now,
    );
    await _queueUpdate(
      bubbleId,
      conv!,
      peer,
      nodeId!,
      _locationInner(now, fix, LocationMode.liveEnd, 0),
      repeat: true,
    );
    _latestFrame.remove(bubbleId);
    return null;
  }

  /// Sends (or repeats, with [bubbleId]) an SOS in #mesh with TTL 7, or a
  /// cancel when [active] is false. [fix] may be null before the first GPS
  /// fix. Returns the bubble's msg_id, or a user-facing error. The bubble is
  /// created even when the board isn't connected, so the screen shows it.
  ///
  /// [onResult] says whether it really got on air (the board's TX_DONE).
  ///
  /// With [groupId] and [sosId] it's a private SOS: only that room can read
  /// it (PROTOCOL.md §3.6.3). [note] may start with an SosType tag.
  Future<(int?, String?)> sendSos({
    required bool active,
    GeoFix? fix,
    String note = '',
    int? bubbleId,
    String? groupId,
    int? sosId,
    void Function(bool sent)? onResult,
  }) async {
    final room = groupId ?? meshRoomId;
    if (store.conversation(room) == null) return (null, 'Room not found');
    final now = link.now();
    var id = bubbleId;
    if (id == null) {
      id = _rng.nextInt(0xFFFFFFFF) + 1;
      store.addMessage(
        room,
        _ownLocationMessage(
          id,
          now,
          SharedLocation(
            kind: LocationKind.sos,
            updatedAt: now,
            point: fix?.point,
            accuracyM: fix?.accuracyByte ?? 0,
            ended: !active,
            note: note,
            sosId: sosId,
          ),
        ),
      );
    } else {
      store.updateLocation(room, id, (l) {
        l
          ..point = fix?.point ?? l.point
          ..accuracyM = fix?.accuracyByte ?? l.accuracyM
          ..ended = !active
          ..note = note
          ..updatedAt = now;
      });
    }
    final (conv, _, nodeId, error) = _ready(room);
    if (error != null) return (id, error);
    final body = SosBody(
      latE7: fix?.point.latE7,
      lonE7: fix?.point.lonE7,
      accuracy: fix?.accuracyByte ?? 0,
      active: active,
    );
    final sentAt = now.millisecondsSinceEpoch ~/ 1000;
    final (type, plain) = SosType.parse(note);
    final inner = groupId == null
        ? InnerPlaintext.sos(
            sender: store.me.userId,
            sentAt: sentAt,
            sos: body,
            note: note,
          ).encode()
        : InnerPlaintext.extended(
            sender: store.me.userId,
            sentAt: sentAt,
            ext: GroupSosBody(
              sosId: sosId!,
              sos: body,
              type: type.index,
              note: plain,
            ),
          ).encode();
    if (bubbleId == null) {
      _latestFrame[id] = id;
      return (
        id,
        await _queue(
          id,
          conv!,
          null,
          nodeId!,
          inner,
          ttl: sosTtl,
          onResult: onResult,
        ),
      );
    } else {
      // Repeats (and an SOS resumed after a restart) get a fresh msg_id, so
      // nobody drops them as duplicates.
      return (
        id,
        await _queueUpdate(
          id,
          conv!,
          null,
          nodeId!,
          inner,
          ttl: sosTtl,
          onResult: onResult,
        ),
      );
    }
  }

  /// Sends a new frame for an existing bubble. A DM update makes the
  /// previous frame obsolete, so its retries stop (PROTOCOL.md §3.6.2).
  Future<String?> _queueUpdate(
    int bubbleId,
    Conversation conv,
    Peer? peer,
    int nodeId,
    Uint8List inner, {
    int? ttl,
    bool repeat = false,
    void Function(bool sent)? onResult,
  }) async {
    final prev = _latestFrame[bubbleId];
    if (prev != null) _pending.remove(prev)?.cancelTimers();
    // The previous frame's second copy is out of date now.
    _repeatTimers.remove(bubbleId)?.cancel();
    final frameId = _rng.nextInt(0xFFFFFFFF) + 1;
    _latestFrame[bubbleId] = frameId;
    return _queue(
      frameId,
      conv,
      peer,
      nodeId,
      inner,
      bubbleId: bubbleId,
      ttl: ttl,
      repeat: repeat,
      onResult: onResult,
    );
  }

  Uint8List _locationInner(
    DateTime now,
    GeoFix fix,
    LocationMode mode,
    int minutes,
  ) => InnerPlaintext.location(
    sender: store.me.userId,
    sentAt: now.millisecondsSinceEpoch ~/ 1000,
    location: LocationBody(
      latE7: fix.point.latE7,
      lonE7: fix.point.lonE7,
      accuracy: fix.accuracyByte,
      mode: mode,
      minutesLeft: minutes,
    ),
  ).encode();

  ChatMessage _ownLocationMessage(
    int msgId,
    DateTime now,
    SharedLocation loc,
  ) => ChatMessage(
    msgId: msgId,
    text: SharedLocation.previewText(loc.kind),
    outgoing: true,
    at: now,
    senderUserId: store.me.userId,
    senderName: store.me.nickname,
    location: loc,
  );

  int randomId() => _rng.nextInt(0xFFFFFFFF) + 1;

  // ---------------------------------------------------- extended messages

  int _nowS() => link.now().millisecondsSinceEpoch ~/ 1000;

  /// Sends an EXTENDED body to a chat. In rooms it goes out twice, 20 s
  /// apart; in DMs it's ACKed and retried.
  Future<String?> _sendExt(
    String conversationId,
    ExtBody ext, {
    int? sentAt,
    int? msgId,
  }) async {
    final (conv, peer, nodeId, error) = _ready(conversationId);
    if (error != null) return error;
    await _queue(
      msgId ?? randomId(),
      conv!,
      peer,
      nodeId!,
      InnerPlaintext.extended(
        sender: store.me.userId,
        sentAt: sentAt ?? _nowS(),
        ext: ext,
      ).encode(),
      repeat: true,
    );
    return null;
  }

  /// For ProfileService: an EXTENDED body straight to one person.
  /// [onDelivered] runs once their phone confirmed it.
  Future<String?> sendExtTo(
    Peer peer,
    ExtBody ext, {
    void Function()? onDelivered,
  }) async {
    final id = randomId();
    if (onDelivered != null) _onDelivered[id] = onDelivered;
    final error = await _sendExt(store.ensureDirect(peer).id, ext, msgId: id);
    if (error != null) _onDelivered.remove(id);
    return error;
  }

  final Map<int, void Function()> _onDelivered = {};

  /// For ProfileService: your profile picture, outside the chat.
  Future<String?> sendProfilePicture(Peer peer, Thumbnail thumb) async {
    final (conv, p, nodeId, error) = _ready(store.ensureDirect(peer).id);
    if (error != null) return error;
    final msgId = randomId();
    final offer = await images.newOffer(
      thumb: thumb,
      peerUserId: peer.userId,
      peerNodeId: peer.nodeId,
      offerMsgId: msgId,
      sentAt: _nowS(),
      mime: imageMimeProfile,
    );
    if (offer == null) return 'No key for this contact yet';
    await _queue(msgId, conv!, p, nodeId!, offer.encode(), imageOffer: true);
    return null;
  }

  /// Sets the chat's disappearing timer for everyone in it.
  Future<String?> setTimer(String conversationId, DisappearTimer t) async {
    if (conversationId == meshRoomId) {
      return "Disappearing messages don't work in #mesh";
    }
    final at = _nowS();
    final id = randomId();
    final error = await _sendExt(
      conversationId,
      TimerBody(t.index),
      sentAt: at,
      msgId: id,
    );
    if (error != null) return error;
    if (store.setTimer(conversationId, t, at)) {
      _timerNotice(conversationId, t, store.me.userId, 'You', id, link.now());
    }
    return null;
  }

  void _timerNotice(
    String conversationId,
    DisappearTimer t,
    int userId,
    String who,
    int msgId,
    DateTime at,
  ) => store.addNotice(
    conversationId,
    ChatMessage(
      msgId: msgId,
      text: t == DisappearTimer.off
          ? '$who turned off disappearing messages'
          : '$who set messages to disappear ${t.label} after they\'re read',
      outgoing: userId == store.me.userId,
      at: at,
      senderUserId: userId,
      senderName: who,
      status: DeliveryStatus.delivered,
      notice: true,
    ),
  );

  /// Pins or unpins a message for everyone in the chat. In #mesh, where
  /// anyone can post, only for you.
  Future<String?> pinMessage(String conversationId, int msgId, bool on) async {
    final c = store.conversation(conversationId);
    if (c == null || store.findMessage(conversationId, msgId) == null) {
      return 'Message not found';
    }
    if (on && c.activePins.length >= Conversation.maxPins) {
      return 'A chat can have ${Conversation.maxPins} pins. Unpin one first.';
    }
    final at = _nowS();
    if (conversationId != meshRoomId) {
      final error = await _sendExt(
        conversationId,
        PinBody(ref: msgId, on: on),
        sentAt: at,
      );
      if (error != null) return error;
    }
    store.setPin(
      conversationId,
      MessagePin(msgId: msgId, at: at, on: on, by: store.me.userId),
    );
    return null;
  }

  /// One new poll per 5 minutes.
  static const pollEvery = Duration(minutes: 5);
  DateTime? _lastPollAt;

  Future<String?> sendPoll(
    String conversationId,
    String question,
    List<String> choices, {
    bool again = false,
  }) async {
    final c = store.conversation(conversationId);
    if (c?.kind != ConversationKind.room || conversationId == meshRoomId) {
      return 'Polls work in group chats';
    }
    final now = link.now();
    final last = _lastPollAt;
    if (!again && last != null && now.difference(last) < pollEvery) {
      final wait = pollEvery - now.difference(last);
      return 'You can send another poll in ${wait.inMinutes + 1} min';
    }
    final Uint8List inner;
    try {
      inner = InnerPlaintext.extended(
        sender: store.me.userId,
        sentAt: _nowS(),
        ext: PollBody(question: question, choices: choices),
      ).encode();
    } on PayloadFormatException {
      return 'Fill in the question and at least two choices';
    }
    final (conv, _, nodeId, error) = _ready(conversationId);
    if (error != null) return error;
    _lastPollAt = now;
    final msgId = randomId();
    store.addMessage(
      conversationId,
      ChatMessage(
        msgId: msgId,
        text: '${PollState.previewPrefix} $question',
        outgoing: true,
        at: now,
        senderUserId: store.me.userId,
        senderName: store.me.nickname,
        poll: PollState(question: question, choices: choices),
        timer: conv!.timer,
        readAt: now,
      ),
    );
    if (conv.timer != DisappearTimer.off) _watchExpiry();
    await _queue(msgId, conv, null, nodeId!, inner, repeat: true);
    return null;
  }

  Future<String?> vote(String conversationId, int pollId, int choice) async {
    final p = store.findMessage(conversationId, pollId)?.poll;
    if (p == null) return 'Poll not found';
    if (p.closed) return 'This poll is closed';
    final at = _nowS();
    final error = await _sendExt(
      conversationId,
      VoteBody(poll: pollId, choice: choice),
      sentAt: at,
    );
    if (error != null) return error;
    store.addVote(conversationId, pollId, store.me.userId, choice, at);
    return null;
  }

  Future<String?> closePoll(String conversationId, int pollId) async {
    final m = store.findMessage(conversationId, pollId);
    final p = m?.poll;
    if (m == null || p == null || !m.outgoing) return 'Poll not found';
    final counts = p.counts;
    final error = await _sendExt(
      conversationId,
      PollCloseBody(poll: pollId, counts: counts),
    );
    if (error != null) return error;
    store.closePoll(conversationId, pollId, store.me.userId, counts);
    return null;
  }

  /// Votes and closes heard before their poll, by "conversation|poll".
  final Map<String, List<(int, int, ExtBody)>> _early = {};

  void _keepEarly(String conv, int poll, int sender, int sentAt, ExtBody e) {
    final list = _early.putIfAbsent('$conv|$poll', () => []);
    if (list.length < 64) list.add((sender, sentAt, e));
    if (_early.length > 32) _early.remove(_early.keys.first);
  }

  /// An EXTENDED body someone sent to [conv] (already decrypted, and not from
  /// a blocked person unless it's an SOS).
  void _onExt(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int rssi,
    DateTime at,
  ) {
    final ext = inner.ext!;
    final isRoom = conv.kind == ConversationKind.room;
    if (conv.id == meshRoomId) return; // none of these belong in #mesh
    final peer = store.peer(inner.sender);
    switch (ext) {
      case PinBody():
        store.setPin(
          conv.id,
          MessagePin(
            msgId: ext.ref,
            at: inner.sentAt,
            on: ext.on,
            by: inner.sender,
          ),
        );
      case TimerBody():
        final t = DisappearTimer.of(ext.timer);
        if (store.setTimer(conv.id, t, inner.sentAt)) {
          _timerNotice(
            conv.id,
            t,
            inner.sender,
            peer?.displayName ?? 'Someone',
            f.msgId,
            at,
          );
        }
      case PollBody() when isRoom:
        final already =
            store.isDeleted(conv.id, inner.sender, f.msgId) ||
            conv.messages.any(
              (m) => m.msgId == f.msgId && m.senderUserId == inner.sender,
            );
        if (already) return;
        final base = _incoming(f, inner, rssi, at);
        store.addMessage(
          conv.id,
          ChatMessage(
            msgId: f.msgId,
            text: '${PollState.previewPrefix} ${ext.question}',
            outgoing: false,
            at: at,
            senderUserId: inner.sender,
            senderName: base.senderName,
            status: DeliveryStatus.delivered,
            rssi: rssi,
            sentAt: base.sentAt,
            poll: PollState(question: ext.question, choices: ext.choices),
            timer: conv.timer,
          ),
        );
        if (conv.timer != DisappearTimer.off) _watchExpiry();
        final early = _early.remove('${conv.id}|${f.msgId}');
        for (final (who, votedAt, e) in early ?? const <(int, int, ExtBody)>[]) {
          _onPollUpdate(conv.id, who, votedAt, e);
        }
      case VoteBody() || PollCloseBody() when isRoom:
        _onPollUpdate(conv.id, inner.sender, inner.sentAt, ext);
      case GroupSosBody() when isRoom:
        final loc = SharedLocation(
          kind: LocationKind.sos,
          updatedAt: at,
          point: ext.sos.hasPosition
              ? GeoPoint.fromE7(ext.sos.latE7!, ext.sos.lonE7!)
              : null,
          accuracyM: ext.sos.accuracy,
          rssi: rssi,
          ended: !ext.sos.active,
          note: SosType.tag(SosType.of(ext.type), ext.note),
          sosId: ext.sosId,
        );
        final base = _incoming(f, inner, rssi, at);
        store.applyIncomingLocation(
          conv.id,
          ChatMessage(
            msgId: f.msgId,
            text: SharedLocation.previewText(LocationKind.sos),
            outgoing: false,
            at: at,
            senderUserId: inner.sender,
            senderName: base.senderName,
            status: DeliveryStatus.delivered,
            rssi: rssi,
            sentAt: base.sentAt,
            location: loc,
          ),
        );
      case SosSeenBody() when isRoom:
        if (ext.toUser == store.me.userId) {
          store.addSosSeen(conv.id, ext.sosId, inner.sender);
        }
      case ProfileReqBody() when !isRoom && peer != null:
        onProfileRequest?.call(peer, ext);
      case ProfileBody() when !isRoom && peer != null:
        onProfile?.call(peer, ext);
      default:
        break; // right body, wrong kind of chat
    }
  }

  void _onPollUpdate(String conv, int sender, int sentAt, ExtBody e) {
    final (poll, known) = switch (e) {
      VoteBody() => (
        e.poll,
        store.addVote(conv, e.poll, sender, e.choice, sentAt),
      ),
      PollCloseBody() => (
        e.poll,
        store.closePoll(conv, e.poll, sender, e.counts),
      ),
      _ => (0, true),
    };
    if (!known) _keepEarly(conv, poll, sender, sentAt, e);
  }

  // ------------------------------------------------- disappearing messages

  Timer? _expiryTimer;
  static const _expiryEvery = Duration(seconds: 5);

  /// Runs only while some message has a timer.
  void _watchExpiry() {
    _expiryTimer ??= Timer.periodic(_expiryEvery, (_) => removeExpired());
    removeExpired();
  }

  /// Deletes messages whose time is up (also right after a restart).
  void removeExpired() {
    store.expiredMessages(link.now()).forEach((conv, gone) {
      deleteForMe(conv, gone);
      store.notifyExpired(conv);
    });
    if (!store.hasTimedMessages) {
      _expiryTimer?.cancel();
      _expiryTimer = null;
    }
  }

  // ------------------------------------------------------------- SOS seen

  final Set<Timer> _seenTimers = {};

  /// "I see it" on a private SOS: tell its sender after a random 1–8 s, so
  /// a whole group doesn't answer at once.
  void _tellSosSeen(ChatEvent e) {
    final m = e.message;
    final id = m?.location?.sosId;
    if (m == null || id == null) return;
    late final Timer t;
    t = Timer(Duration(milliseconds: 1000 + _rng.nextInt(7000)), () {
      _seenTimers.remove(t);
      _sendSeen(e.conversationId, SosSeenBody(toUser: m.senderUserId, sosId: id));
    });
    _seenTimers.add(t);
  }

  /// "I see it" answers that found no board; sent when one connects.
  final List<(String, SosSeenBody)> _seenLater = [];

  Future<void> _sendSeen(String conversationId, SosSeenBody body) async {
    if (store.conversation(conversationId) == null) return;
    if (await _sendExt(conversationId, body) != null) {
      _seenLater.add((conversationId, body));
    }
  }

  void _sendSeenLater() {
    final later = _seenLater.toList();
    _seenLater.clear();
    for (final (room, body) in later) {
      _sendSeen(room, body);
    }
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

  /// Returns why the board didn't get it, or null. The bubble shows it too.
  Future<String?> _queue(
    int msgId,
    Conversation conv,
    Peer? peer,
    int nodeId,
    Uint8List inner, {
    int? bubbleId,
    int? ttl,
    bool repeat = false,
    bool imageOffer = false,
    bool roomAck = false,
    void Function(bool sent)? onResult,
  }) async {
    final pending = _Pending(
      conversationId: conv.id,
      isDm: peer != null,
      peerUserId: peer?.userId,
      inner: inner,
      bubbleId: bubbleId ?? msgId,
      ttl: ttl ?? this.ttl,
      repeat: repeat && peer == null,
      imageOffer: imageOffer && peer != null,
      roomAck: roomAck && peer == null,
      demo: link.isDemo,
      onResult: onResult,
    );
    _pending[msgId] = pending;
    if (pending.repeat) _repeatFrame[pending.bubbleId] = msgId;
    return await _transmit(msgId, pending, conv, nodeId)
        ? null
        : notHanded;
  }

  static const notHanded = 'Your board did not take the message';

  /// The board answers every message with TX_DONE. If none comes (a lost
  /// notification, a restarted board), stop waiting: its queue is never this
  /// long.
  static const txDoneTimeout = Duration(seconds: 60);

  /// Encrypts [p] with a fresh nonce and hands it to the board. Used for the
  /// first send and for every DM retry (same msg_id each time, PLAN.md §7.2).
  /// False if it never reached the board.
  Future<bool> _transmit(
    int msgId,
    _Pending p,
    Conversation conv,
    int nodeId,
  ) async {
    try {
      final Peer? peer = p.isDm ? store.peer(p.peerUserId!) : null;
      if (p.isDm && peer == null) throw StateError('peer gone');
      final nonce = _randomBytes(nonceLength);
      final type = p.imageOffer
          ? FrameType.imgOffer
          : (p.isDm ? FrameType.dm : FrameType.roomMsg);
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
      final payload = p.imageOffer
          ? ImgOfferPayload(
              toUser: peer!.userId,
              nonce: nonce,
              ciphertext: ct,
            ).encode()
          : p.isDm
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
      final send = BleSend(
        type: type,
        dst: dst,
        ttl: p.ttl,
        msgId: msgId,
        payload: payload,
      );
      p.sent = send;
      // Deleted or replaced while it was being encrypted.
      if (_pending[msgId] != p) return true;
      p.txTimer?.cancel();
      p.txTimer = Timer(txDoneTimeout, () => _lostTry(msgId, p));
      if (!await link.submit(send)) throw StateError('write failed');
      // The board has it ("handed to board"); the store never moves a
      // message backwards, so a retry of one already on air stays on air.
      if (_pending[msgId] == p) {
        store.setStatus(p.bubbleId, DeliveryStatus.handed);
      }
      return true;
    } catch (_) {
      _lostTry(msgId, p);
      return false;
    }
  }

  /// A try that never got on air. The first one fails the message; a retry
  /// just counts as lost, because an earlier one may still be ACKed.
  void _lostTry(int msgId, _Pending p) {
    if (_pending[msgId] != p || p.ackTimer != null) return;
    _onTxDone(BleTxDone(msgId: msgId, status: TxStatus.radioError));
  }

  /// No ACK yet: transmit again, or give up after the last wait.
  void _onAckWaitOver(int msgId) {
    final p = _pending[msgId];
    if (p == null) return;
    p.ackTimer = null;
    final conv = store.conversation(p.conversationId);
    final nodeId = link.nodeInfo?.nodeId;
    if (p.roomAck) {
      // No ROOM_ACK: try again, or stop and leave it "on air".
      if (p.attempts > roomAckWaits.length ||
          conv == null ||
          link.state != LinkState.connected ||
          link.isDemo != p.demo ||
          nodeId == null) {
        _pending.remove(msgId);
        return;
      }
      _transmit(msgId, p, conv, nodeId);
      return;
    }
    if (p.attempts >= ackWaits.length ||
        conv == null ||
        link.state != LinkState.connected ||
        link.isDemo != p.demo ||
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
    final img = found.$2.image;
    if (img != null) {
      final bytes = img.bytes;
      if (bytes == null) return null;
      final error = await sendImage(
        conversationId,
        Thumbnail(bytes: bytes, width: img.width, height: img.height),
      );
      if (error == null) store.removeMessage(conversationId, msgId);
      return error;
    }
    final poll = found.$2.poll;
    if (poll != null) {
      final error = await sendPoll(
        conversationId,
        poll.question,
        poll.choices,
        again: true, // nobody got the first one
      );
      if (error == null) store.removeMessage(conversationId, msgId);
      return error;
    }
    final loc = found.$2.location;
    if (loc != null) {
      // Only pins are retried; live shares and SOS keep sending on their own.
      if (loc.kind != LocationKind.pin || loc.point == null) return null;
      final error = await sendPin(
        conversationId,
        GeoFix(loc.point!, accuracyM: loc.accuracyM.toDouble(), at: link.now()),
        approximate: loc.approximate,
      );
      if (error == null) store.removeMessage(conversationId, msgId);
      return error;
    }
    final error = await sendText(
      conversationId,
      found.$2.text,
      replyTo: found.$2.replyTo,
      urgent: found.$2.urgent,
      effect: found.$2.effect,
    );
    if (error == null) store.removeMessage(conversationId, msgId);
    return error;
  }

  /// Why [m] can't be deleted right now, or null.
  String? cantDelete(ChatMessage m) {
    final l = m.location;
    if (l == null || !l.isActive(link.now())) return null;
    return l.kind == LocationKind.sos
        ? (m.outgoing
              ? 'Cancel your SOS first'
              : "They still need help. You can delete it once they're safe.")
        : (m.outgoing ? 'Stop sharing your location first' : null);
  }

  /// Deletes messages from this phone only (DECISIONS #89): the other people
  /// keep theirs. Messages still being sent stop retrying. Returns how many
  /// were deleted.
  int deleteForMe(String conversationId, Iterable<ChatMessage> messages) {
    final gone = messages.where((m) => cantDelete(m) == null).toList();
    for (final m in gone) {
      if (!m.outgoing) continue;
      _pending.removeWhere((_, p) {
        if (p.bubbleId != m.msgId) return false;
        p.cancelTimers();
        return true;
      });
      _repeatTimers.remove(m.msgId)?.cancel();
      _repeatFrame.remove(m.msgId);
    }
    store.deleteForMe(conversationId, gone, link.now());
    return gone.length;
  }

  /// Deletes everything in a chat from this phone. A DM leaves the list; you
  /// stay in a room. Returns how many messages had to stay (still active).
  int deleteChat(String conversationId) {
    final c = store.conversation(conversationId);
    if (c == null) return 0;
    deleteForMe(conversationId, c.messages);
    final kept = c.messages.length;
    if (c.kind == ConversationKind.direct && c.messages.isEmpty) {
      store.removeConversation(conversationId);
    }
    return kept;
  }

  /// Opens (or creates) the DM conversation with [peer].
  String openDirect(Peer peer) => store.ensureDirect(peer).id;

  void _fail(int msgId) {
    final p = _pending.remove(msgId);
    p?.cancelTimers();
    p?.report(false);
    _onDelivered.remove(msgId);
    store.setStatus(p?.bubbleId ?? msgId, DeliveryStatus.failed);
  }

  void _onLinkChanged() {
    final s = link.state;
    // Sending needs the board's node id, which comes just after connecting.
    if (_seenLater.isNotEmpty &&
        s == LinkState.connected &&
        link.nodeInfo != null) {
      _sendSeenLater();
    }
    if (s == _lastState) return;
    final wasConnected = _lastState == LinkState.connected;
    _lastState = s;
    if (s == LinkState.connected) {
      link.send(const BleGetPeers());
      link.send(const BleGetStatus()); // older firmware just ignores it
      announceNow();
      _scheduleAnnounce();
      _repeatTimer?.cancel();
      _repeatTimer = Timer(announceRepeat, announceNow);
    } else if (wasConnected) {
      _announceTimer?.cancel();
      _repeatTimer?.cancel();
      _replyTimer?.cancel();
      images.onLinkLost();
      boardStatus.value = null;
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
      case final BleTxDone t:
        if (!images.onTxDone(t)) _onTxDone(t);
      case final BleStatus s:
        boardStatus.value = s;
        images.onStatus(s);
      case final BleRecv r:
        await _onFrame(r.frame, r.rssi, ageS: 0, isPeerReplay: false);
      case final BlePeer p:
        await _onFrame(p.frame, p.rssi, ageS: p.ageS, isPeerReplay: true);
      case final BleStored s:
        // From the board inbox: heard while we were away (PROTOCOL.md §4.2).
        await _onFrame(s.frame, s.rssi, ageS: s.ageS, isPeerReplay: false);
      default:
        break;
    }
  }

  void _onTxDone(BleTxDone t) {
    final p = _pending[t.msgId];
    if (p == null || p.ackTimer != null) return; // e.g. our own DM_ACKs
    p.txTimer?.cancel();
    p.attempts++;
    if (t.status != TxStatus.sent) {
      // First try rejected by the board: tell the user now.
      // A rejected retry just counts as a lost attempt.
      if (p.attempts == 1) {
        _fail(t.msgId);
        return;
      }
    } else {
      p.report(true);
      store.setStatus(p.bubbleId, DeliveryStatus.transmitted);
    }
    if (p.isDm) {
      var wait = ackWaits[p.attempts - 1];
      if (_weakLink(p.peerUserId)) wait *= weakLinkWaitFactor;
      p.ackTimer = Timer(wait, () => _onAckWaitOver(t.msgId));
    } else if (p.roomAck && p.attempts <= roomAckWaits.length) {
      p.ackTimer = Timer(
        roomAckWaits[p.attempts - 1],
        () => _onAckWaitOver(t.msgId),
      );
    } else if (p.roomAck) {
      _pending.remove(t.msgId); // last try is on air: no more retries
    } else {
      _pending.remove(t.msgId);
      if (p.repeat && t.status == TxStatus.sent) {
        _scheduleRepeat(t.msgId, p);
      }
    }
  }

  /// True when [userId] was last heard below [weakLinkDbm].
  bool _weakLink(int? userId) {
    final rssi = userId == null ? null : store.peer(userId)?.rssi;
    return rssi != null && rssi < weakLinkDbm;
  }

  /// Second copy of a room location frame (DECISIONS #66): the identical
  /// bytes, so everyone who already has it drops it as a duplicate. Skipped
  /// when a newer update for the same bubble went out meanwhile.
  void _scheduleRepeat(int msgId, _Pending p) {
    final send = p.sent;
    if (send == null || _repeatFrame[p.bubbleId] != msgId) return;
    _repeatTimers.remove(p.bubbleId)?.cancel();
    _repeatTimers[p.bubbleId] = Timer(roomRepeatAfter, () {
      _repeatTimers.remove(p.bubbleId);
      if (_repeatFrame[p.bubbleId] != msgId) return;
      _repeatFrame.remove(p.bubbleId);
      if (link.state != LinkState.connected) return;
      link.send(send);
    });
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
    final stored = !isPeerReplay && ageS > 0;
    final at = link.now().subtract(Duration(seconds: ageS));
    if (!isPeerReplay && !stored && f.ttl >= ttl) _directHeard[f.src] = at;
    // DMs and image offers skip this check: a retry reuses the msg_id, and
    // we must ACK it again in case our first ACK was lost (_onDm has its own
    // dedupe).
    if (!isPeerReplay &&
        f.type != FrameType.dm &&
        f.type != FrameType.imgOffer &&
        f.type != FrameType.roomMsg) {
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
          await _onRoomMsg(f, rssi, at, stored: stored);
        case FrameType.dm:
          await _onDm(f, rssi, at);
        case FrameType.dmAck:
          await _onDmAck(f);
        case FrameType.roomAck:
          if (!isPeerReplay && !stored) await _onRoomAck(f);
        case FrameType.imgOffer:
          if (!isPeerReplay) await _onImgOffer(f, rssi, at);
        case FrameType.imgChunk:
          if (!isPeerReplay && f.dst == link.nodeInfo?.nodeId) {
            await images.onChunk(f);
          }
        case FrameType.imgReq:
          if (!isPeerReplay && f.dst == link.nodeInfo?.nodeId) {
            await images.onRequest(f);
          }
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
    // announce, so tell them about us (otherwise only one side could verify
    // the other).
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
    if (ageS == 0) {
      _onPeerHeard(uid);
      final p = store.peer(uid);
      if (p != null) onPeerHeard?.call(p);
    }
  }

  /// [userId] just announced: DMs waiting for their ACK go again now, and a
  /// DM that failed in the last hour is sent once more (PROTOCOL.md §5.11).
  void _onPeerHeard(int userId) {
    final conv = store.conversation('dm:$userId');
    final nodeId = link.nodeInfo?.nodeId;
    if (conv == null || nodeId == null || link.state != LinkState.connected) {
      return;
    }
    for (final e in _pending.entries.toList()) {
      final p = e.value;
      if (!p.isDm || p.peerUserId != userId || p.ackTimer == null) continue;
      if (p.attempts >= ackWaits.length) continue; // the last wait runs out
      p.ackTimer!.cancel();
      p.ackTimer = null;
      _transmit(e.key, p, conv, nodeId);
    }
    final since = link.now().subtract(resendFailedWithin);
    final peer = store.peer(userId);
    for (final m in conv.messages.toList()) {
      if (!m.outgoing ||
          m.status != DeliveryStatus.failed ||
          m.location != null ||
          m.image != null ||
          m.at.isBefore(since) ||
          !_autoResent.add(m.msgId)) {
        continue;
      }
      final inner = InnerPlaintext(
        sender: store.me.userId,
        sentAt: m.at.millisecondsSinceEpoch ~/ 1000, // the original time
        text: m.text,
        replyTo: m.replyTo,
        urgent: m.urgent,
        effect: m.effect.code,
        timer: m.timer.index,
      ).encode();
      store.setStatus(m.msgId, DeliveryStatus.queued);
      _queue(m.msgId, conv, peer, nodeId, inner);
    }
  }

  // ---------------------------------------------------------------- room ACKs

  static String _ackKey(int src, int msgId) => '$src:$msgId';

  /// Boards heard directly in the last 10 minutes (at least 1).
  int _directNeighbours() {
    final since = link.now().subtract(directWindow);
    _directHeard.removeWhere((_, at) => at.isBefore(since));
    return _directHeard.isEmpty ? 1 : _directHeard.length;
  }

  /// We showed a room text: if it came straight from the sender's board, ACK
  /// it after a random 1–3 s unless two others did first; in a crowd only
  /// some phones try (PROTOCOL.md §5.11).
  void _scheduleRoomAck(Conversation conv, Frame f) {
    final key = _ackKey(f.src, f.msgId);
    if (_roomAckTimers.containsKey(key)) return;
    if (f.ttl < ttl) return; // relayed: our ACK couldn't reach the sender
    if (_rng.nextDouble() * _directNeighbours() >= roomAckTarget) return;
    final spanMs =
        roomAckMaxDelay.inMilliseconds - roomAckMinDelay.inMilliseconds;
    final wait =
        roomAckMinDelay + Duration(milliseconds: _rng.nextInt(spanMs + 1));
    _roomAckTimers[key] = Timer(wait, () async {
      _roomAckTimers.remove(key);
      if ((_roomAckers[key]?.length ?? 0) >= roomAckEnough) return;
      if (link.state != LinkState.connected) return;
      final mac = await cipher.roomAckMac(conv.id, f.src, f.msgId);
      if (mac == null || conv.roomTag == null) return;
      await link.send(
        BleSend(
          type: FrameType.roomAck,
          dst: broadcastId,
          ttl: 0, // one hop back to the sender's board; never relayed
          msgId: _rng.nextInt(0xFFFFFFFF) + 1,
          payload: RoomAckPayload(
            roomTag: conv.roomTag!,
            ackedSrc: f.src,
            ackedMsgId: f.msgId,
            mac: mac,
          ).encode(),
        ),
      );
    });
  }

  Future<void> _onRoomAck(Frame f) async {
    final a = RoomAckPayload.decode(f.payload);
    for (final conv in store.allConversations.toList()) {
      if (conv.kind != ConversationKind.room || conv.roomTag != a.roomTag) {
        continue;
      }
      final expected = await cipher.roomAckMac(
        conv.id,
        a.ackedSrc,
        a.ackedMsgId,
      );
      if (expected == null || !_equal(expected, a.mac)) continue;
      final key = _ackKey(a.ackedSrc, a.ackedMsgId);
      final ackers = _roomAckers.putIfAbsent(key, () => <int>{})..add(f.src);
      if (_roomAckers.length > 512) _roomAckers.remove(_roomAckers.keys.first);
      if (a.ackedSrc == link.nodeInfo?.nodeId) {
        final p = _pending.remove(a.ackedMsgId);
        p?.cancelTimers();
        final bubble = p?.bubbleId ?? a.ackedMsgId;
        store.setStatus(bubble, DeliveryStatus.delivered);
        store.setHeardBy(bubble, ackers.length);
      }
      return;
    }
  }

  // ---------------------------------------------------------------- verify

  /// Our own verification QR code text.
  String get myVerifyCode =>
      VerifyCode.encode(keys.identity.publicKey, profileCode: profileCode);

  /// Your random profile code (ProfileService sets it), shown in your QR.
  Uint8List? profileCode;

  /// Checks a scanned QR code. With [expectUserId], the code must belong to
  /// that contact; otherwise any known person is accepted.
  VerifyOutcome verifyScanned(String code, {int? expectUserId}) {
    final scanned = VerifyCode.read(code);
    if (scanned == null) return VerifyOutcome.notACode;
    final pub = scanned.publicKey;
    final profile = scanned.profileCode;
    final uid = userIdFromPublicKey(pub);
    if (uid == store.me.userId) return VerifyOutcome.yourOwn;
    if (expectUserId != null && uid != expectUserId) {
      return VerifyOutcome.mismatch;
    }
    final peer = store.peer(uid);
    if (peer == null) {
      store.addPreVerified(pub);
      if (profile != null) store.addPreCode(uid, base64Url.encode(profile));
      return VerifyOutcome.savedForLater;
    }
    if (!_equal(peer.publicKey, pub)) return VerifyOutcome.mismatch;
    if (profile != null) peer.profileCode = base64Url.encode(profile);
    store.setVerified(uid, true);
    onPeerHeard?.call(peer); // asks for their profile
    return VerifyOutcome.verified;
  }

  Future<void> _onRoomMsg(
    Frame f,
    int rssi,
    DateTime at, {
    bool stored = false,
  }) async {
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
      // Someone you blocked: nothing shows, except an SOS (it could be real).
      final hidden = store.isBlocked(inner.sender);
      if (hidden && inner.sos == null && inner.ext is! GroupSosBody) {
        if (!inner.isReaction &&
            inner.location == null &&
            inner.ext == null &&
            !stored) {
          _scheduleRoomAck(conv, f); // so they can't tell, and don't retry
        }
        return;
      }
      if (inner.ext != null) {
        _onExt(conv, f, inner, rssi, at);
        return;
      }
      if (inner.location != null || inner.sos != null) {
        // SOS only counts in #mesh, where everyone can read it.
        if (inner.sos != null && conv.id != meshRoomId) return;
        // A pin another board already delivered, or one you deleted. Live
        // shares and SOS update their own bubble.
        if (inner.location?.mode == LocationMode.pin &&
            _haveRoom(conv, inner.sender, f.msgId)) {
          return;
        }
        store.applyIncomingLocation(
          conv.id,
          _incomingLocation(f, inner, rssi, at),
        );
        return;
      }
      if (inner.isReaction) {
        store.setReaction(
          conv.id,
          inner.reactsTo!,
          inner.sender,
          inner.reaction!,
        );
      } else {
        // A retry (same msg_id, fresh nonce) is shown once but ACKed again:
        // our first ACK may have been lost (PROTOCOL.md §5.11). One you
        // deleted stays deleted.
        final already = _haveRoom(conv, inner.sender, f.msgId);
        if (!already) _addIncoming(conv, f, inner, rssi, at);
        if (!stored) _scheduleRoomAck(conv, f); // stale by now: no ACK
      }
      return;
    }
  }

  Future<void> _onDm(Frame f, int rssi, DateTime at) async {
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
      if (peer.blocked) {
        await _sendAck(peer, f); // hidden here; they can't tell
        return;
      }
      final conv = store.ensureDirect(peer);
      if (inner.ext != null) {
        // A retried copy changes nothing: each of these is "newest wins".
        _onExt(conv, f, inner, rssi, at);
      } else if (inner.location != null) {
        // A retried copy re-applies the same position: harmless.
        final already = _haveDm(conv, peer.userId, f.msgId);
        if (!already) {
          store.applyIncomingLocation(
            conv.id,
            _incomingLocation(f, inner, rssi, at),
          );
        }
      } else if (inner.sos != null) {
        // SOS belongs in #mesh only; ACK it so the sender stops retrying.
      } else if (inner.isReaction) {
        // Idempotent, so a retried copy is harmless.
        store.setReaction(
          conv.id,
          inner.reactsTo!,
          peer.userId,
          inner.reaction!,
        );
      } else {
        final already = _haveDm(conv, peer.userId, f.msgId);
        if (!already) _addIncoming(conv, f, inner, rssi, at);
      }
      await _sendAck(peer, f);
      return;
    }
  }

  /// IMG_OFFER: decrypted like a DM, ACKed like a DM (PROTOCOL.md §3.8.2).
  Future<void> _onImgOffer(Frame f, int rssi, DateTime at) async {
    final p = ImgOfferPayload.decode(f.payload);
    if (p.toUser != store.me.userId) return;
    final copy = '${f.src}:${f.msgId}:${base64Encode(p.nonce)}';
    if (!_seenDmCopies.add(copy)) return;
    if (_seenDmCopies.length > 512) _seenDmCopies.remove(_seenDmCopies.first);
    for (final peer in store.peers.where((x) => x.nodeId == f.src)) {
      final plain = await cipher.open(
        'dm:${peer.userId}',
        p.ciphertext,
        nonce: p.nonce,
        ad: f.associatedData(),
      );
      if (plain == null) continue;
      final offer = ImageOfferInner.decode(plain);
      if (offer.sender != peer.userId) continue;
      if (peer.blocked) {
        await _sendAck(peer, f);
        return;
      }
      if (offer.mime == imageMimeProfile) {
        // A profile picture: loads by itself, never shows in the chat. Only
        // from someone whose code you scanned.
        await _sendAck(peer, f);
        if (offer.size > thumbnailBudget) return;
        if (!(wantsProfileFrom?.call(peer) ?? false)) return;
        await images.onOffer(
          peerUserId: peer.userId,
          peerNodeId: f.src,
          offerMsgId: f.msgId,
          offer: offer,
        );
        await images.load(peer.userId, f.msgId);
        return;
      }
      final conv = store.ensureDirect(peer);
      final already = _haveDm(conv, peer.userId, f.msgId);
      if (!already) {
        final img = await images.onOffer(
          peerUserId: peer.userId,
          peerNodeId: f.src,
          offerMsgId: f.msgId,
          offer: offer,
        );
        if (img == null) return;
        // Another copy of the same offer may have got here first.
        if (_haveDm(conv, peer.userId, f.msgId)) {
          await _sendAck(peer, f);
          return;
        }
        store.addMessage(
          conv.id,
          ChatMessage(
            msgId: f.msgId,
            text: SharedImage.previewText,
            outgoing: false,
            at: at,
            senderUserId: peer.userId,
            senderName: peer.displayName,
            status: DeliveryStatus.delivered,
            rssi: rssi,
            sentAt: _sentAt(offer.sentAt),
            image: SharedImage(
              offer: plain,
              width: offer.width,
              height: offer.height,
              size: offer.size,
              chunks: offer.chunks,
              bytes: img.bytes, // tiny images arrive whole in the offer
            ),
            timer: conv.timer,
          ),
        );
        if (conv.timer != DisappearTimer.off) _watchExpiry();
      }
      await _sendAck(peer, f);
      return;
    }
  }

  /// This room message is already here, or you deleted it.
  bool _haveRoom(Conversation conv, int userId, int msgId) =>
      store.isDeleted(conv.id, userId, msgId) ||
      conv.messages.any(
        (m) => !m.outgoing && m.msgId == msgId && m.senderUserId == userId,
      );

  /// This DM is already here, or you deleted it.
  bool _haveDm(Conversation conv, int userId, int msgId) =>
      store.isDeleted(conv.id, userId, msgId) ||
      conv.messages.any((m) => !m.outgoing && m.msgId == msgId);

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
    p.cancelTimers();
    _pending.remove(a.ackedMsgId);
    _onDelivered.remove(a.ackedMsgId)?.call();
    store.setStatus(p.bubbleId, DeliveryStatus.delivered);
  }

  void _addIncoming(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int rssi,
    DateTime at,
  ) {
    final mesh = conv.id == meshRoomId;
    final m = _incoming(f, inner, rssi, at, mesh: mesh);
    store.addMessage(conv.id, m);
    if (m.timer != DisappearTimer.off) _watchExpiry();
  }

  ChatMessage _incoming(
    Frame f,
    InnerPlaintext inner,
    int rssi,
    DateTime at, {
    bool mesh = false,
  }) {
    final effect = MessageEffect.of(inner.effect);
    final peer = store.peer(inner.sender);
    return ChatMessage(
      msgId: f.msgId,
      text: inner.text,
      outgoing: false,
      at: at,
      senderUserId: inner.sender,
      senderName:
          peer?.displayName ??
          'Unknown ${inner.sender.toRadixString(16).padLeft(8, '0')}',
      status: DeliveryStatus.delivered,
      rssi: rssi,
      replyTo: inner.replyTo,
      sentAt: _sentAt(inner.sentAt),
      urgent: inner.urgent,
      // #mesh is public: no full-screen effects or timers from strangers.
      effect: mesh && effect.fullScreen ? MessageEffect.none : effect,
      timer: mesh ? DisappearTimer.off : DisappearTimer.of(inner.timer),
    );
  }

  /// `sent_at` as a time, or null when 0 (unknown).
  static DateTime? _sentAt(int unixSeconds) => unixSeconds == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);

  ChatMessage _incomingLocation(
    Frame f,
    InnerPlaintext inner,
    int rssi,
    DateTime at,
  ) {
    final now =
        at; // when the board heard it (earlier if it waited in the inbox)
    final SharedLocation loc;
    final l = inner.location;
    if (l != null) {
      final kind = l.mode == LocationMode.pin
          ? LocationKind.pin
          : LocationKind.live;
      loc = SharedLocation(
        kind: kind,
        updatedAt: now,
        point: GeoPoint.fromE7(l.latE7, l.lonE7),
        accuracyM: l.accuracy,
        rssi: rssi,
        ended: l.mode == LocationMode.liveEnd,
        liveUntil: switch (l.mode) {
          LocationMode.pin => null,
          LocationMode.live when l.untilStopped => now.add(
            SharedLocation.untilStoppedStale,
          ),
          LocationMode.live => now.add(Duration(minutes: l.minutesLeft)),
          LocationMode.liveEnd => now,
        },
        untilStopped: l.untilStopped,
      );
    } else {
      final sos = inner.sos!;
      loc = SharedLocation(
        kind: LocationKind.sos,
        updatedAt: now,
        point: sos.hasPosition ? GeoPoint.fromE7(sos.latE7!, sos.lonE7!) : null,
        accuracyM: sos.accuracy,
        rssi: rssi,
        ended: !sos.active,
        note: inner.text,
      );
    }
    final base = _incoming(f, inner, rssi, at);
    return ChatMessage(
      msgId: base.msgId,
      text: SharedLocation.previewText(loc.kind),
      outgoing: false,
      at: base.at,
      senderUserId: base.senderUserId,
      senderName: base.senderName,
      status: base.status,
      rssi: rssi,
      location: loc,
      sentAt: base.sentAt,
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
    images.dispose();
    boardStatus.dispose();
    _sub.cancel();
    _storeSub.cancel();
    _expiryTimer?.cancel();
    for (final t in _seenTimers) {
      t.cancel();
    }
    link.removeListener(_onLinkChanged);
    for (final p in _pending.values) {
      p.cancelTimers();
    }
    for (final t in _roomAckTimers.values) {
      t.cancel();
    }
    for (final t in _repeatTimers.values) {
      t.cancel();
    }
  }
}
