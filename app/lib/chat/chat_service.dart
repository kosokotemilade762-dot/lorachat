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

import '../link/history_exchange.dart';
import '../link/mesh_bridge.dart';
import '../link/node_link.dart';
import '../link/phone_mesh_link.dart';
import '../link/photo_exchange.dart';
import '../link/switchable_node_link.dart';
import '../media/image_shrink.dart';
import '../media/image_transfer.dart';
import '../protocol/ble_message.dart';
import '../protocol/bridge_payload.dart';
import '../protocol/crc16.dart';
import '../protocol/frame.dart';
import '../protocol/image_payloads.dart';
import '../net/internet_link.dart';
import '../protocol/location_list.dart';
import '../protocol/net_payload.dart';
import '../protocol/payloads.dart';
import '../protocol/phone_message.dart';
import 'chat_store.dart';
import 'room_invite.dart';
import 'models.dart';

part 'service/announcing.dart';
part 'service/history.dart';
part 'service/history_lora.dart';
part 'service/images.dart';
part 'service/internet.dart';
part 'service/location_lists.dart';
part 'service/locations.dart';
part 'service/photos.dart';
part 'service/place_sync.dart';
part 'service/places.dart';
part 'service/polls_and_pins.dart';
part 'service/receiving.dart';
part 'service/room_confirmations.dart';
part 'service/rooms.dart';

/// Result of scanning someone's verification QR code.
enum VerifyOutcome {
  verified,

  /// You had already verified this person; the scan only refreshes their code.
  alreadyContact,

  /// We haven't heard this person yet: the key is saved and they become
  /// verified as soon as their ANNOUNCE arrives (DECISIONS #88).
  savedForLater,

  /// Scanned before, and still not heard.
  alreadySaved,
  mismatch,

  /// Their key, but with another signing key than the one we know. Nothing
  /// changed: ask, because anybody can make such a code.
  otherSignKey,
  yourOwn,
  notACode,
}

/// Where a message goes out, and our own address there.
class _Route {
  const _Route(
    this.link,
    this.nodeId, {
    this.toGuest = false,
    this.net = false,
  });
  final NodeLink link;
  final int nodeId;

  /// Over LoRa to someone behind a bridge (PROTOCOL.md §7.7).
  final bool toGuest;

  /// Over the internet and nothing else (PROTOCOL.md §8).
  final bool net;

  /// Over Bluetooth, straight to phones nearby.
  bool get phones => link.isPhones;

  /// Addresses are phone IDs instead of boards'.
  bool get phoneIds => phones || toGuest || net;
}

/// How far a message got: the board (or a phone) took it, it went out, or it
/// couldn't.
enum SendStep { handed, sent, failed }

/// [phones]: over Bluetooth, and whose phones took it. Null: over LoRa.
typedef SendResult = void Function(SendStep step, {Set<int>? phones});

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
    this.phones = false,
    this.net = false,
    this.onResult,
  }) : viaPhones = phones;
  final String conversationId;

  /// Sent through the demo board: a retry must never cross over to the real
  /// radio, or the other way round.
  final bool demo;

  /// First sent to phones nearby. Room messages are only repeated on the
  /// network they started on: the other one has other people. A DM may switch.
  final bool phones;

  /// Where the last try went.
  bool viaPhones;

  /// There is no other way than the internet.
  final bool net;

  /// A relay has it.
  bool onNet = false;

  /// The board didn't take it, but a relay did: nothing went out over LoRa.
  bool boardRefused = false;
  int netTries = 0;

  /// Running while a relay is being asked to take it.
  Future<bool>? netBusy;

  /// Sent over LoRa, and a phone nearby took a copy.
  bool copied = false;

  /// Phones that took a DM meant for somebody else. They carry it on.
  final Set<int> carriers = {};

  /// This many had it before the app sent it once more.
  int carriedBefore = 0;

  /// Told how the first try went.
  SendResult? onResult;

  /// Given up, although the first try may still get somewhere.
  bool lost = false;

  void report(bool sent, {Set<int> took = const {}}) {
    lost = !sent;
    onResult?.call(
      sent ? SendStep.sent : SendStep.failed,
      phones: viaPhones || net || boardRefused ? took : null,
    );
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
class ChatService extends _ChatServiceCore
    with
        _Rooms,
        _Announcing,
        _History,
        _HistoryLora,
        _Images,
        _Internet,
        _LocationLists,
        _Locations,
        _Photos,
        _PlaceSync,
        _Places,
        _PollsAndPins,
        _RoomConfirmations,
        _Receiving {
  ChatService({
    required super.link,
    required super.store,
    required super.cipher,
    required super.keys,
    super.ackWaits,
    super.ttl,
    super.roomRepeatAfter,
    super.announceEvery,
    super.announceJitter,
    super.announceRepeat,
    super.announceReplyWindow,
    super.random,
  });

  static const meshRoomId = 'room:${MeshCrypto.meshRoomName}';

  static String roomId(String normalizedName) => 'room:$normalizedName';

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

  /// One in this many regular announces is signed. The ones on connecting, for
  /// a new name, to someone new and with an SOS always are.
  static const signedAnnounceEvery = 3;

  /// A failed DM is sent again when its recipient announces within this time.
  static const resendFailedWithin = Duration(hours: 1);

  /// The same copy of a DM again within this time came over another relay. Later
  /// it is from a courier, so our ACK was lost: send it again.
  static const sameCopyFor = Duration(minutes: 2);

  static const weakLinkDbm = -110;

  static const weakLinkWaitFactor = 1.5;

  /// SOS goes as far as the mesh allows (PROTOCOL.md §3.6.2).
  // Boards cap every frame at 4 hops (crowd safety, DECISIONS #72).
  static const sosTtl = ttlCap;

  /// The ANNOUNCE interval for [peers] people heard lately (DECISIONS #72):
  /// [base] with up to 10 peers, then longer in proportion, at most 3 × base.
  /// In a crowd, announces would otherwise use a big share of the airtime.
  static Duration adaptiveAnnounceInterval(Duration base, int peers) {
    final factor = (peers / 10).clamp(1.0, 3.0);
    return base * factor;
  }

  /// One new poll per 5 minutes.
  static const pollEvery = Duration(minutes: 5);

  /// Someone heard through a bridge is written to that way for this long.
  /// They announce themselves at least every 36 minutes.
  static const guestFor = Duration(minutes: 40);

  /// How often a position goes out over LoRa at most, also without having
  /// moved [farMovedM] (a share without news for 10 minutes counts as ended).
  /// A little less, so that a timer running at that pace doesn't just miss it.
  static const farAnyway = Duration(minutes: 4, seconds: 50);
  static const farMovedM = 25.0;

  /// Location lists (PROTOCOL.md §3.11): one per room at most this often,
  /// about people heard nearby this lately.
  static const listEvery = Duration(minutes: 2);
  static const listNearFor = Duration(minutes: 2);
  static const hopsWindow = Duration(minutes: 15);

  /// The longest plaintext that fits a DM's envelope (PROTOCOL.md §3.10).
  static const maxInner =
      maxBridgedPayload - 4 - nonceLength - macTagLength; // 150

  /// The same for a room message.
  static const maxRoomInner =
      maxBridgedPayload - 2 - nonceLength - macTagLength; // 152

  /// Couriers give up on a DM after this long (PROTOCOL.md §7.7).
  static const carriedFor = Duration(hours: 24);

  static const notHanded = 'Your board did not take the message';
  static const notHandedToPhone = 'No phone nearby took the message';
  static const notOnNet = 'The internet did not take the message';
  static const needsRadio = 'This needs a board, or phones nearby';

  /// The board answers every message with TX_DONE. If none comes (a lost
  /// notification, a restarted board), stop waiting: its queue is never this
  /// long.
  static const txDoneTimeout = Duration(seconds: 60);

  /// `sent_at` as a time, or null when 0 (unknown).
  static DateTime? _sentAt(int unixSeconds) => unixSeconds == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

/// Rooms, sending with retries, and the link to the board.
abstract class _ChatServiceCore {
  _ChatServiceCore({
    required this.link,
    required this.store,
    required this.cipher,
    required this.keys,
    this.ackWaits = ChatService.defaultAckWaits,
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
            // Pictures stay on LoRa: a transfer that was running must not go
            // on through phones.
            send: (m) async {
              if (!link.isPhones) await link.send(m);
            },
            myUserId: () => store.me.userId,
            now: link.now,
            random: _rng,
            ttl: ttl,
          )
          ..sendNear = (m) async {
            await link.on(phones: true)?.submit(m);
          }
          ..onIncomingChanged = _onIncomingImage
          ..onOutgoingChanged = _onOutgoingImage;
    _sub = link.heard.listen(_onMessage);
    _storeSub = store.events.listen((e) {
      if (e.kind == ChatEventKind.sosSeen) _tellSosSeen(e);
    });
    if (store.hasTimedMessages) _watchExpiry();
    _watchCarried();
    link.addListener(_onLinkChanged);
  }

  /// Thumbnail transfers (PROTOCOL.md §3.8).
  late final ImageTransfers images;

  /// The board's last STATUS (air rate, airtime, queue); null until one
  /// arrives, and with firmware that doesn't send STATUS.
  final ValueNotifier<BleStatus?> boardStatus = ValueNotifier(null);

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

  final Random _rng;

  late final StreamSubscription<LinkMessage> _sub;
  late final StreamSubscription<ChatEvent> _storeSub;

  // Hooks for ProfileService (PROTOCOL.md §3.6.3).
  void Function(Peer peer, ProfileReqBody req)? onProfileRequest;
  void Function(Peer peer, ProfileBody profile)? onProfile;
  void Function(Peer peer)? onPeerHeard;

  /// Someone is looking for you, in a chat where you may be sharing live.
  void Function(String conversationId, int userId)? onFindRequest;

  /// A profile picture finished loading.
  void Function(int userId, Uint8List bytes)? onProfilePicture;

  /// Whether to accept a profile picture from someone (you scanned them, and
  /// asked for it). [written]: when they offered it, by their clock.
  bool Function(Peer peer, DateTime? written)? wantsProfileFrom;
  final Map<int, _Pending> _pending = {};

  /// Our pending ROOM_ACKs (random delay running), by "src:msgId".
  final Map<String, Timer> _roomAckTimers = {};

  /// Boards (and phones) heard with no relay (frame TTL not spent), by
  /// network and node id -> when.
  final Map<(bool, int), DateTime> _directHeard = {};

  /// Failed DMs already re-sent once when their recipient announced.
  final Set<int> _autoResent = {};
  /// Signed announces being checked right now.
  Future<void>? _proving;
  /// "src:msgId:nonce" of DMs already ACKed -> when.
  final Map<String, DateTime> _seenDmCopies = {};

  /// Whether this copy of a DM was here a moment ago.
  bool _sameCopy(String copy) {
    final now = link.now();
    final before = _seenDmCopies[copy];
    if (before != null && now.difference(before) < ChatService.sameCopyFor) {
      return true;
    }
    _seenDmCopies
      ..remove(copy)
      ..[copy] = now;
    if (_seenDmCopies.length > 512) {
      _seenDmCopies.remove(_seenDmCopies.keys.first);
    }
    return false;
  }
  LinkState _lastState = LinkState.idle;

  // ---------------------------------------------------------------- announce

  /// Sends [text] to a conversation, optionally quoting the message [replyTo]
  /// (its msg_id). Returns null on success or a short, user-facing reason why
  /// it couldn't be sent.
  ///
  /// [urgent] (fix 10): the receiver's phone alerts loudly until they open
  /// it. It can't also be a reply.
  Future<String?> sendText(
    String conversationId,
    String text, {
    int? replyTo,
    bool urgent = false,
    MessageEffect effect = MessageEffect.none,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 'Nothing to send';
    if (urgent) replyTo = null;
    final most = replyTo == null ? maxTextBytes : maxReplyBytes;
    if (utf8.encode(trimmed).length > most) return 'Message is too long';
    final (conv, peer, route, error) = _ready(conversationId);
    // The board is gone for a moment: the message waits for it, and goes over
    // the internet meanwhile.
    final hold = error != null && link.boardGone && conv != null;
    if (error != null && !hold) return error;

    final msgId = _rng.nextInt(0xFFFFFFFF) + 1;
    final now = link.now();
    final inner = InnerPlaintext(
      sender: store.me.userId,
      sentAt: now.millisecondsSinceEpoch ~/ 1000,
      text: trimmed,
      replyTo: replyTo,
      urgent: urgent,
      effect: effect.code,
      timer: conv!.timer.index,
    ).encode();
    final fits = peer == null ? ChatService.maxRoomInner : ChatService.maxInner;
    if (inner.length > fits && (route?.phoneIds ?? false)) {
      return 'Message is too long';
    }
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
        timer: conv.timer,
        readAt: now, // you wrote it: your copy counts down from now
      ),
    );
    if (conv.timer != DisappearTimer.off) _watchExpiry();

    if (hold) {
      _held[msgId] = (conv: conv, inner: inner);
      unawaited(_heldToNet(msgId, conv, inner));
      return null;
    }
    await _queue(msgId, conv, peer, route!, inner, roomAck: peer == null);
    return null;
  }

  /// Texts written while the board was gone, by msg_id. They go out as soon
  /// as there is a way: the board again, or Bluetooth mode.
  final Map<int, ({Conversation conv, Uint8List inner})> _held = {};

  void _sendHeld() {
    for (final MapEntry(key: msgId, value: h) in _held.entries.toList()) {
      // Left meanwhile; a room joined again by that name may not be the same.
      final m = store.findOutgoing(msgId)?.$2;
      if (!identical(store.conversation(h.conv.id), h.conv) ||
          m == null || // sent again by hand, or deleted
          m.status == DeliveryStatus.delivered) {
        _held.remove(msgId);
        continue;
      }
      final (conv, peer, route, error) = _ready(h.conv.id);
      if (error != null) continue;
      // In Bluetooth mode it waits until that person is near.
      if (peer != null && route!.phones && !route.link.reaches(peer.userId)) {
        continue;
      }
      _held.remove(msgId);
      _queue(msgId, conv!, peer, route!, h.inner, roomAck: peer == null);
    }
  }

  /// Sets your reaction (1–6) on a message. Picking the reaction you already
  /// have removes it. Returns null on success or a user-facing reason.
  /// Reactions show at once; in DMs they're ACKed and retried like any DM,
  /// but a reaction that never arrives isn't flagged (DECISIONS #47).
  Future<String?> react(String conversationId, int msgId, int reaction) async {
    if (reaction < 1 || reaction > maxReaction) return 'Unknown reaction';
    final (conv, peer, route, error) = _ready(conversationId);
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
    await _queue(_rng.nextInt(0xFFFFFFFF) + 1, conv!, peer, route!, inner);
    return null;
  }

  // ---------------------------------------------------------------- images

  /// Changes the board's air rate (PROTOCOL.md §6.1). The board answers with
  /// STATUS ([boardStatus]).
  Future<void> setAirRate(int code) => link.send(BleSetRadio(code));

  /// Sets the board's TX power (fix 8); the answer arrives as STATUS.
  Future<void> setTxPower(int dbm) => link.send(BleSetPower(dbm));

  // ---------------------------------------------------------------- location

  int randomId() => _rng.nextInt(0xFFFFFFFF) + 1;

  // ---------------------------------------------------- extended messages

  int _nowS() => link.now().millisecondsSinceEpoch ~/ 1000;

  final Map<int, void Function()> _onDelivered = {};

  // ------------------------------------------------- disappearing messages

  Timer? _expiryTimer;

  // ------------------------------------------------------------- SOS seen

  final Set<Timer> _seenTimers = {};

  /// "I see it" answers that found no board; sent when one connects.
  final List<(String, SosSeenBody)> _seenLater = [];

  /// The way out over boards or [phones], if there is one right now.
  _Route? _route({required bool phones}) {
    final out = link.on(phones: phones);
    final nodeId = out?.nodeInfo?.nodeId;
    return out == null ||
            nodeId == null ||
            out.state != LinkState.connected
        ? null
        : _Route(out, nodeId);
  }

  /// Straight from the sender: no board or phone in between spent any TTL.
  bool _isDirect(Frame f, {required bool viaPhones}) =>
      f.ttl >= (viaPhones ? maxTtl : ttl);

  /// The way to [peer] (null: a room): the link in use. Someone whose board
  /// was never heard is reached phone to phone if they are near.
  _Route? _routeTo(Peer? peer) {
    final r = _route(phones: link.isPhones);
    if (r == null || peer == null || r.phones) return r;
    final guest = _isGuest(peer.userId);
    if (peer.nodeId != noBoardId && !guest) return r;
    final near = _route(phones: true);
    if (near != null && near.link.reaches(peer.userId)) return near;
    final out = guest ? link.toGuests : null;
    return out == null
        ? r
        : _Route(out, phoneIdOf(store.me.userId), toGuest: true);
  }

  /// People heard over LoRa through somebody's bridge: user id -> when.
  final Map<int, DateTime> _guests = {};

  bool _isGuest(int userId) {
    final at = _guests[userId];
    return at != null && link.now().difference(at) < ChatService.guestFor;
  }

  /// Somebody proved who they are: over LoRa, on their own board or as a guest.
  void _heardOnLora(int userId, {required bool guest}) {
    if (guest) {
      _guests[userId] = link.now();
    } else {
      _guests.remove(userId);
    }
  }

  int _addressOf(Peer p, _Route r) =>
      r.phoneIds ? phoneIdOf(p.userId) : p.nodeId;

  /// Checks that [conversationId] can be sent to right now. The conversation
  /// also comes back when only the way out is missing. An [sos] takes any way
  /// there is, without asking for Bluetooth mode first.
  (Conversation?, Peer?, _Route?, String?) _ready(
    String conversationId, {
    bool sos = false,
  }) {
    if (conversationId == ChatService.meshRoomId && !sos) {
      return (null, null, null, 'Only an SOS goes to everyone');
    }
    final conv = store.conversation(conversationId);
    if (conv == null) return (null, null, null, 'Conversation not found');
    Peer? peer;
    if (conv.kind == ConversationKind.direct) {
      peer = store.peer(conv.peerUserId!);
      if (peer == null) return (null, null, null, 'Unknown contact');
    }
    final route =
        _routeTo(peer) ??
        (sos ? _route(phones: !link.isPhones) : null) ??
        _netRoute(conv);
    if (route == null) {
      return (
        conv,
        peer,
        null,
        sos ? 'No board and no phones nearby yet' : link.notReadyText,
      );
    }
    if (peer != null && _addressOf(peer, route) == noBoardId) {
      final net = _netRoute(conv);
      if (net != null) return (conv, peer, net, null);
      return (
        null,
        null,
        null,
        "${peer.displayName}'s board hasn't been heard yet",
      );
    }
    return (conv, peer, route, null);
  }

  /// Returns why the board didn't get it, or null. The bubble shows it too.
  Future<String?> _queue(
    int msgId,
    Conversation conv,
    Peer? peer,
    _Route route,
    Uint8List inner, {
    int? bubbleId,
    int? ttl,
    bool repeat = false,
    bool imageOffer = false,
    bool roomAck = false,
    SendResult? onResult,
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
      roomAck: roomAck && peer == null && !route.net,
      demo: route.link.isDemo,
      phones: route.phones,
      net: route.net,
      onResult: onResult,
    );
    final m = store.findOutgoing(pending.bubbleId)?.$2;
    if (pending.isDm) pending.carriedBefore = m?.carriedBy ?? 0;
    pending.onNet = msgId == pending.bubbleId && (m?.onNet ?? false);
    _pending[msgId] = pending;
    if (pending.repeat) _repeatFrame[pending.bubbleId] = msgId;
    return await _transmit(msgId, pending, conv, route)
        ? null
        : (route.phones
              ? ChatService.notHandedToPhone
              : route.net
              ? ChatService.notOnNet
              : ChatService.notHanded);
  }

  /// Encrypts [p] with a fresh nonce and hands it to the board. Used for the
  /// first send and for every DM retry (same msg_id each time, PLAN.md §7.2).
  /// False if it never reached the board.
  Future<bool> _transmit(
    int msgId,
    _Pending p,
    Conversation conv,
    _Route route,
  ) async {
    if (p.imageOffer && (route.toGuest || route.net)) {
      _fail(msgId); // neither a bridge nor the internet carries pictures
      return false;
    }
    p.viaPhones = route.phones;
    try {
      final Peer? peer = p.isDm ? store.peer(p.peerUserId!) : null;
      if (p.isDm && peer == null) throw StateError('peer gone');
      unawaited(_copyToPhones(msgId, p, conv, peer));
      final net = _toNet(msgId, p, conv, peer);
      if (route.net) {
        if (!await net) throw StateError('no relay took it');
        if (_pending[msgId] == p) {
          _onTxDone(BleTxDone(msgId: msgId, status: TxStatus.sent));
        }
        return true;
      }
      final send = await _seal(
        route,
        conv,
        peer,
        msgId,
        p.inner,
        ttl: p.ttl,
        imageOffer: p.imageOffer,
      );
      p.sent = send;
      // Deleted or replaced while it was being encrypted.
      if (_pending[msgId] != p) return true;
      p.txTimer?.cancel();
      p.txTimer = Timer(ChatService.txDoneTimeout, () => _lostTry(msgId, p));
      final told = p.onResult;
      if (!await route.link.submit(send)) throw StateError('write failed');
      _keepOwn(route, conv, send, p.inner);
      if (route.phones && peer != null && !p.imageOffer) {
        final took = route.link.carriersOf(msgId);
        if (!took.contains(peer.userId)) p.carriers.addAll(took);
      }
      if (route.phones && p.lost) {
        // The link went down meanwhile, but somebody did get it.
        told?.call(SendStep.sent, phones: route.link.tookIt(msgId));
      }
      p.onResult?.call(SendStep.handed, phones: route.phones ? const {} : null);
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

  /// [inner] encrypted for [peer] or the room [conv], in a frame for [r].
  Future<BleSend> _seal(
    _Route r,
    Conversation conv,
    Peer? peer,
    int msgId,
    Uint8List inner, {
    required int ttl,
    bool imageOffer = false,
  }) async {
    final nonce = _randomBytes(nonceLength);
    final type = peer == null
        ? FrameType.roomMsg
        : (imageOffer ? FrameType.imgOffer : FrameType.dm);
    final dst = peer == null ? broadcastId : _addressOf(peer, r);
    if (dst == noBoardId) throw StateError('board not heard yet');
    final payloadLen =
        (peer == null ? 2 : 4) + nonceLength + inner.length + macTagLength;
    final ad = Frame(
      type: type,
      ttl: 0,
      src: r.nodeId,
      dst: dst,
      msgId: msgId,
      payload: Uint8List(payloadLen),
    ).associatedData();
    final keyId = peer == null ? conv.id : 'dm:${peer.userId}';
    final ct = await cipher.seal(keyId, inner, nonce: nonce, ad: ad);
    final payload = peer == null
        ? RoomMsgPayload(
            roomTag: conv.roomTag!,
            nonce: nonce,
            ciphertext: ct,
          ).encode()
        : imageOffer
        ? ImgOfferPayload(
            toUser: peer.userId,
            nonce: nonce,
            ciphertext: ct,
          ).encode()
        : DmPayload(
            toUser: peer.userId,
            nonce: nonce,
            ciphertext: ct,
          ).encode();
    return BleSend(
      type: type,
      dst: dst,
      ttl: ttl,
      msgId: msgId,
      payload: payload,
    );
  }

  /// Our own message, sent over LoRa, also goes straight to phones nearby:
  /// their board may be dead (DECISIONS #105). The same msg_id, so whoever
  /// gets both shows one. LoRa keeps trying unless the person confirms it.
  Future<void> _copyToPhones(
    int msgId,
    _Pending p,
    Conversation conv,
    Peer? peer,
  ) async {
    if (p.viaPhones || p.imageOffer || (p.copied && !p.isDm)) return;
    final near = _route(phones: true);
    if (near == null || (peer != null && !near.link.reaches(peer.userId))) {
      return;
    }
    final onResult = p.onResult;
    if (await _sendOnce(near, conv, peer, msgId, p.inner, p.ttl)) {
      p.copied = true;
      onResult?.call(SendStep.sent, phones: near.link.tookIt(msgId));
      // It did go out, whatever LoRa says. A DM waits for its ACK.
      if (!p.isDm) store.setStatus(p.bubbleId, DeliveryStatus.transmitted);
    }
  }

  /// One try, with nobody waiting for the answer.
  Future<bool> _sendOnce(
    _Route r,
    Conversation conv,
    Peer? peer,
    int msgId,
    Uint8List inner,
    int ttl,
  ) async {
    try {
      final send = await _seal(r, conv, peer, msgId, inner, ttl: ttl);
      if (!await r.link.submit(send)) return false;
      _keepOwn(r, conv, send, inner);
      return true;
    } catch (_) {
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
    if (p.roomAck) {
      final route = _route(phones: p.phones);
      // No ROOM_ACK: try again, or stop and leave it "on air".
      if (p.attempts > ChatService.roomAckWaits.length ||
          conv == null ||
          route == null ||
          route.link.isDemo != p.demo) {
        _pending.remove(msgId);
        return;
      }
      _transmit(msgId, p, conv, route);
      return;
    }
    // A picture stays on the network it was offered on.
    final route = p.imageOffer
        ? _route(phones: p.phones)
        : _routeTo(store.peer(p.peerUserId!)) ??
              (conv == null ? null : _netRoute(conv));
    if (p.attempts >= ackWaits.length ||
        conv == null ||
        route == null ||
        route.link.isDemo != p.demo) {
      if (!_leaveToCouriers(msgId, p)) _fail(msgId); // or it waits online
      return;
    }
    _transmit(msgId, p, conv, route);
  }

  /// Nobody confirmed the text [msgId], but phones nearby took it: they carry
  /// it until they meet someone who can pass it on.
  bool _leaveToCouriers(int msgId, _Pending p) {
    final m = store.findOutgoing(p.bubbleId)?.$2;
    final count = max(p.carriedBefore, p.carriers.length);
    if (count == 0 || m == null || m.location != null) return false;
    if (msgId != p.bubbleId || p.imageOffer) return false;
    p.cancelTimers();
    _pending.remove(msgId);
    p.report(false);
    store
      ..setCarriedBy(msgId, count)
      ..setStatus(msgId, DeliveryStatus.transmitted);
    _watchCarried();
    return true;
  }

  Timer? _carriedTimer;

  /// Texts that couriers, or relays on the internet, have had for a day
  /// without an answer have failed.
  void _watchCarried() {
    _carriedTimer?.cancel();
    final now = link.now();
    DateTime? next;
    for (final conv in store.allConversations) {
      for (final m in conv.messages) {
        if (!m.outgoing ||
            m.carriedBy == 0 &&
                !(m.onNet && conv.kind == ConversationKind.direct) ||
            m.status != DeliveryStatus.transmitted) {
          continue;
        }
        final end = m.at.add(ChatService.carriedFor);
        if (!end.isAfter(now)) {
          scheduleMicrotask(
            () => store.setStatus(m.msgId, DeliveryStatus.failed),
          );
        } else if (next == null || end.isBefore(next)) {
          next = end;
        }
      }
    }
    if (next != null) _carriedTimer = Timer(next.difference(now), _watchCarried);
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
      final p = img.photo;
      final full = p == null
          ? null
          : await store.loadPhoto(conversationId, found.$2);
      final error = await sendImage(
        conversationId,
        Thumbnail(bytes: bytes, width: img.width, height: img.height),
        photo: full == null
            ? null
            : (bytes: full, width: p!.info.width, height: p.info.height),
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
      _held.remove(m.msgId);
      _pending.removeWhere((_, p) {
        if (p.bubbleId != m.msgId) return false;
        p.cancelTimers();
        return true;
      });
      _repeatTimers.remove(m.msgId)?.cancel();
      _repeatFrame.remove(m.msgId);
    }
    _forgetPhotos(conversationId, gone);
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
    final waiting = _pending[msgId];
    // Those who already carry it still do.
    if (waiting != null &&
        waiting.carriedBefore > 0 &&
        _leaveToCouriers(msgId, waiting)) {
      return;
    }
    if (waiting != null && _leaveOnNet(msgId, waiting)) return;
    final p = _pending.remove(msgId);
    p?.cancelTimers();
    p?.report(false);
    _onDelivered.remove(msgId);
    store.setStatus(p?.bubbleId ?? msgId, DeliveryStatus.failed);
  }

  /// Somebody is linked phone to phone.
  bool _phonesUp = false;

  void _onLinkChanged() {
    final s = link.state;
    // Sending needs the board's node id, which comes just after connecting.
    if (_route(phones: false) != null || _route(phones: true) != null) {
      if (_seenLater.isNotEmpty) _sendSeenLater();
      if (_held.isNotEmpty) _sendHeld();
      _sendUnsentPlaces();
    }
    final near = link.on(phones: true);
    final up = near?.state == LinkState.connected;
    if (up != _phonesUp) {
      _phonesUp = up;
      if (up && !link.isPhones) _announceOn(near!);
      if (up) catchUpOnPlaces();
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
      catchUpOnPlaces();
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
          .where(
            (e) =>
                e.value.ackTimer == null &&
                e.value.viaPhones == link.isPhones &&
                !e.value.copied &&
                !e.value.net,
          )
          .map((e) => e.key)
          .toList();
      queued.forEach(_fail);
    }
  }

  Future<void> _onMessage(LinkMessage heard) async {
    final (message: m, :viaPhones) = heard;
    switch (m) {
      case final BleTxDone t:
        // The answer to a copy says nothing about the message itself.
        if (_pending[t.msgId]?.viaPhones == !viaPhones) break;
        if (!images.onTxDone(t)) _onTxDone(t);
      case final BleStatus s:
        boardStatus.value = s;
        images.onStatus(s);
      case final BleRecv r:
        await _onFrame(
          r.frame,
          viaPhones && r.rssi == 0 ? null : r.rssi, // 0: not measured
          ageS: 0,
          isPeerReplay: false,
          viaPhones: viaPhones,
        );
      case final BlePeer p:
        await _onFrame(
          p.frame,
          p.rssi,
          ageS: p.ageS,
          isPeerReplay: true,
          viaPhones: viaPhones,
        );
      case final BleStored s:
        // From the board inbox: heard while we were away (PROTOCOL.md §4.2).
        await _onFrame(
          s.frame,
          s.rssi,
          ageS: s.ageS,
          isPeerReplay: false,
          viaPhones: viaPhones,
        );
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
      if (p.attempts == 1 && !p.copied && !p.onNet) {
        final asking = p.netBusy;
        if (asking == null) return _fail(t.msgId);
        // A relay may still take it.
        p.attempts = 0;
        asking.then((ok) {
          if (_pending[t.msgId] != p) return;
          if (!ok && !p.onNet) return _fail(t.msgId);
          p.boardRefused = true;
          _onTxDone(BleTxDone(msgId: t.msgId, status: TxStatus.sent));
        });
        return;
      }
      p.report(false);
    } else {
      p.report(
        true,
        took: _route(phones: true)?.link.tookIt(t.msgId) ?? const {},
      );
      store.setStatus(p.bubbleId, DeliveryStatus.transmitted);
    }
    if (p.isDm) {
      var wait = ackWaits[p.attempts - 1];
      if (_weakLink(p.peerUserId)) wait *= ChatService.weakLinkWaitFactor;
      p.ackTimer = Timer(wait, () => _onAckWaitOver(t.msgId));
    } else if (p.roomAck && p.attempts <= ChatService.roomAckWaits.length) {
      p.ackTimer = Timer(
        ChatService.roomAckWaits[p.attempts - 1],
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
    return rssi != null && rssi < ChatService.weakLinkDbm;
  }

  /// [userId] just announced: DMs waiting for their ACK go again now, and a
  /// DM that failed in the last hour is sent once more (PROTOCOL.md §5.11).
  /// Heard [viaPhones], they get it phone to phone and LoRa stays as it was.
  void _onPeerHeard(int userId, {required bool viaPhones}) {
    if (_held.isNotEmpty) _sendHeld();
    final conv = store.conversation('dm:$userId');
    final peer = store.peer(userId);
    var route = _routeTo(peer);
    if (conv == null || route == null) return;
    final justCopy = viaPhones && !route.phones;
    if (justCopy) {
      final near = _route(phones: true);
      if (near == null || !near.link.reaches(userId)) return;
      route = near;
    }
    for (final e in _pending.entries.toList()) {
      final p = e.value;
      if (!p.isDm || p.peerUserId != userId || p.ackTimer == null) continue;
      if (p.imageOffer && p.phones != route.phones) continue;
      if (justCopy && !p.viaPhones) {
        _copyToPhones(e.key, p, conv, peer);
        continue;
      }
      if (p.attempts >= ackWaits.length) continue; // the last wait runs out
      p.ackTimer!.cancel();
      p.ackTimer = null;
      _transmit(e.key, p, conv, route);
    }
    final since = link.now().subtract(ChatService.resendFailedWithin);
    for (final m in conv.messages.toList()) {
      final carried =
          m.status == DeliveryStatus.transmitted &&
          (m.carriedBy > 0 || m.onNet);
      if (!m.outgoing ||
          (m.status != DeliveryStatus.failed && !carried) ||
          _pending.containsKey(m.msgId) ||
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
      _queue(m.msgId, conv, peer, route, inner);
    }
  }

  // ---------------------------------------------------------------- verify

  /// Our own verification QR code text.
  String get myVerifyCode => VerifyCode.encode(
    keys.identity.publicKey,
    signKey: keys.identity.loadedSignKey,
    profileCode: profileCode,
  );

  /// Your random profile code (ProfileService sets it), shown in your QR.
  Uint8List? profileCode;

  /// Checks a scanned QR code. With [expectUserId], the code must belong to
  /// that contact; otherwise any known person is accepted. A code isn't signed
  /// (PROTOCOL.md §5.7), so it only replaces a signing key we have with
  /// [replaceSignKey]: when you said it came from their own phone.
  VerifyOutcome verifyScanned(
    String code, {
    int? expectUserId,
    bool replaceSignKey = false,
  }) {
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
    if (peer != null && !ChatService._equal(peer.publicKey, pub)) {
      return VerifyOutcome.mismatch;
    }
    final signKey = scanned.signKey;
    final known = peer == null ? store.preSignKey(uid) : peer.signKey;
    if (signKey != null &&
        known != null &&
        !replaceSignKey &&
        !ChatService._equal(known, signKey)) {
      return VerifyOutcome.otherSignKey;
    }
    if (peer == null) {
      final again = store.isPreVerified(uid);
      store.addPreVerified(pub, signKey: signKey);
      if (profile != null) store.addPreCode(uid, base64Url.encode(profile));
      return again ? VerifyOutcome.alreadySaved : VerifyOutcome.savedForLater;
    }
    final already = peer.verified;
    if (profile != null) {
      final code = base64Url.encode(profile);
      // A new code can come with counts that start over.
      if (peer.profileCode != code) peer.profileVersion = 0;
      peer.profileCode = code;
    }
    if (signKey != null) store.settleSignKey(peer, signKey);
    store.setVerified(uid, true);
    onPeerHeard?.call(peer); // asks for their profile
    return already ? VerifyOutcome.alreadyContact : VerifyOutcome.verified;
  }

  Uint8List _randomBytes(int n) =>
      Uint8List.fromList(List<int>.generate(n, (_) => _rng.nextInt(256)));

  void dispose() {
    _announceTimer?.cancel();
    _repeatTimer?.cancel();
    _replyTimer?.cancel();
    images.dispose();
    boardStatus.dispose();
    _sub.cancel();
    _storeSub.cancel();
    _expiryTimer?.cancel();
    _carriedTimer?.cancel();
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
    _disposeLists();
    _disposePlaces();
    _disposeHistory();
    _disposeHistoryLora();
    _disposePhotos();
    _disposeNet();
  }

  // ------------------------------------------- what the core uses of its parts

  Future<bool> announceNow({bool signed});
  Future<AnnounceProof> _announceProof({int? node});
  _Route? _netRoute(Conversation conv, {bool timed});
  Future<bool> _toNet(int msgId, _Pending p, Conversation conv, Peer? peer);
  bool _mayGo(Conversation c, InnerPlaintext inner);
  Future<void> _heldToNet(int msgId, Conversation conv, Uint8List inner);
  bool _leaveOnNet(int msgId, _Pending p);
  Future<void> _announceOnNet();
  void _metOnNet(
    int userId,
    NetNote note, {
    required int signedAt,
    required bool isNew,
  });
  void _ackOnNet(Peer peer, Frame dmFrame, Uint8List payload, NetNote note);
  void _disposeNet();
  void _heardOnBoard(int userId, DateTime at, {Frame? hello});
  void _groupFromNet(
    Conversation group,
    Frame f,
    InnerPlaintext inner,
    int ageS, {
    required bool fromBoard,
  });
  void _groupFromAir(
    Conversation group,
    Frame f,
    InnerPlaintext inner, {
    required bool fromBoard,
    required bool overLora,
  });
  void _scheduleAnnounce();
  Future<String?> sendImage(
    String conversationId,
    Thumbnail thumb, {
    FullPhoto? photo,
  });
  void _onIncomingImage(IncomingImage img);
  void _onOutgoingImage(OutgoingImage o);
  void _keepRecent(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    DateTime heardAt, {
    required bool fromBoard,
    bool passOn = true,
  });
  void _keepOwn(_Route r, Conversation conv, BleSend s, Uint8List inner);
  void _historyJoined(String room);
  void _disposeHistory();
  void _countMissed(Conversation conv, {Duration quiet});
  void _heardSomebody();
  void _onHistReq(Conversation conv, HistReqBody req, int sender, int sentAt);
  void _onHistMsg(Conversation conv, HistMsgBody b, int sender);
  void _disposeHistoryLora();
  void _syncPhotos(PhoneMeshLink phones);
  void _offerPhoto(Peer peer, int msgId, FullPhoto f);
  void _onPhotoInfo(Conversation conv, PhotoInfoBody info, int sender);
  void _photoFor(Conversation conv, ChatMessage m);
  void _forgetPhotos(String conversationId, Iterable<ChatMessage> gone);
  void _disposePhotos();
  Future<String?> sendExtTo(
    Peer peer,
    ExtBody ext, {
    void Function()? onDelivered,
  });
  bool _haveRoom(Conversation conv, int userId, int msgId);
  void _replaceCopy(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at,
    bool otherBoard,
    String? missedFrom,
  );
  void _addIncoming(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at, {
    bool otherBoard,
    String? missedFrom,
  });
  Future<String?> sendPin(
    String conversationId,
    GeoFix fix, {
    bool approximate = false,
  });
  Future<String?> _sendExt(
    String conversationId,
    ExtBody ext, {
    int? sentAt,
    bool sos,
    bool repeat,
    bool sayIfRefused,
    void Function()? onLost,
  });
  List<Conversation> get placeGroups;
  void catchUpOnPlaces();
  Future<bool> _sendPlace(String conversationId, PlaceBody p);
  void _askLater(String room);
  void _onPlacesReq(Conversation conv, PlacesReqBody req, int sentAt);
  void _placeHeard(Conversation conv, PlaceBody p, int sender);
  void _placeUnsent(String room, int id);
  void _sendUnsentPlaces();
  void _placesJoined(String room);
  void _disposePlaces();
  void _onPlace(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    PlaceBody p,
    DateTime at,
  );
  Future<String?> sendPoll(
    String conversationId,
    String question,
    List<String> choices, {
    bool again = false,
  });
  void _onExt(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at, {
    bool otherBoard,
    String? missedFrom,
  });
  void _watchExpiry();
  void _tellSosSeen(ChatEvent e);
  void _sendSeenLater();
  void _scheduleRepeat(int msgId, _Pending p);
  Future<void> _onFrame(
    Uint8List raw,
    int? rssi, {
    required int ageS,
    required bool isPeerReplay,
    required bool viaPhones,
    NetNote? net,
  });
  void _onAnnounce(
    Frame f,
    int? rssi,
    int ageS, {
    required bool live,
    required bool viaPhones,
    required bool bridged,
    NetNote? net,
  });
  Future<void> _announceOn(NodeLink out);
  Future<void> _proveSos(int userId);
  List<Peer> _maybeFrom(Frame f, {required bool viaPhones});
  void _scheduleRoomAck(Conversation conv, Frame f, {required bool viaPhones});
  Future<void> _onRoomAck(Frame f, {required bool viaPhones});
  Future<void> _onImgOffer(
    Frame f,
    int? rssi,
    DateTime at, {
    required bool viaPhones,
  });
  bool _listsOthers(String room);
  void _planList(String room);
  bool _fromOtherBoard(
    Frame f,
    int sender, {
    required bool viaPhones,
    required bool bridged,
  });
  void _disposeLists();
  bool _haveDm(Conversation conv, int userId, int msgId);
  Future<void> _sendAck(
    Peer peer,
    Frame dmFrame, {
    required bool viaPhones,
    required bool bridged,
  });
  ChatMessage _incoming(Frame f, InnerPlaintext inner, int? rssi, DateTime at);
  ChatMessage _incomingLocation(
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at,
  );
  ChatMessage _incomingGroupSos(
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at,
  );
}
