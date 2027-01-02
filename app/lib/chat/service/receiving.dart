part of '../chat_service.dart';

/// Reading frames from the mesh into messages.
mixin _Receiving on _ChatServiceCore, _LocationLists {
  final Set<int> _seen = {}; // frames already handled: src * 2^32 + msgId, per network

  @override
  Future<void> _onFrame(
    Uint8List raw,
    int? rssi, {
    required int ageS,
    required bool isPeerReplay,
    required bool viaPhones,
    NetNote? net,
  }) async {
    final Frame f;
    final bool bridged;
    try {
      final outer = Frame.decode(raw);
      bridged = outer.type == FrameType.bridged;
      if (bridged) {
        final p = BridgedPayload.decode(outer.payload);
        if (p.fromBoard != viaPhones) return; // only between two networks
        f = p.unwrap(outer);
        // From here on it's about the network it comes from.
        viaPhones = !viaPhones;
      } else {
        f = outer;
      }
    } on FrameFormatException {
      return;
    } on PayloadFormatException {
      return;
    }
    // What follows an announce may need the key it brings.
    while (f.type != FrameType.announce && _proving != null) {
      final checking = _proving;
      await checking;
      if (identical(checking, _proving)) _proving = null;
    }
    final stored = !isPeerReplay && ageS > 0;
    // What comes over the internet says nothing about who is near.
    final onAir = net == null;
    if (!isPeerReplay && !stored && onAir) _heardSomebody();
    final at = link.now().subtract(Duration(seconds: ageS));
    if (!isPeerReplay &&
        !stored &&
        onAir &&
        !bridged &&
        _isDirect(f, viaPhones: viaPhones)) {
      _directHeard[(viaPhones, f.src)] = at;
    }
    if (!isPeerReplay &&
        !stored &&
        onAir &&
        !bridged &&
        !viaPhones &&
        (f.type == FrameType.announce || f.type == FrameType.roomMsg)) {
      _noteHops(f);
    }
    // DMs and image offers skip this check: a retry reuses the msg_id, and
    // we must ACK it again in case our first ACK was lost (_onDm has its own
    // dedupe).
    if (!isPeerReplay &&
        f.type != FrameType.dm &&
        f.type != FrameType.imgOffer &&
        f.type != FrameType.roomMsg) {
      final key =
          f.src * 0x100000000 +
          f.msgId + // not `<< 32`: web ints are 32-bit for shifts
          // A frame from a phone must never hide one from LoRa.
          (viaPhones ? 0x1000000000000 : 0) +
          // Both ways somebody can be reached have to be noticed.
          (bridged ? 0x2000000000000 : 0);
      if (!_seen.add(key)) return;
      if (_seen.length > 2048) _seen.remove(_seen.first);
    }
    try {
      switch (f.type) {
        case FrameType.announce:
          _onAnnounce(
            f,
            rssi,
            ageS,
            live: !isPeerReplay,
            viaPhones: viaPhones,
            bridged: bridged,
            net: net,
          );
        case FrameType.roomMsg:
          await _onRoomMsg(
            f,
            rssi,
            at,
            // Neither gets a ROOM_ACK: too late, or it couldn't get back.
            confirm: !stored && !bridged && onAir,
            viaPhones: viaPhones,
            bridged: bridged,
            net: net,
            missedFrom: stored && net != null ? ChatMessage.fromNet : null,
          );
        case FrameType.dm:
          await _onDm(
            f,
            rssi,
            at,
            viaPhones: viaPhones,
            bridged: bridged,
            net: net,
          );
        case FrameType.dmAck:
          await _onDmAck(f);
        case FrameType.roomAck:
          if (!isPeerReplay && !stored) {
            await _onRoomAck(f, viaPhones: viaPhones);
          }
        case FrameType.locList:
          if (!viaPhones) await _onLocList(f, at, bridged: bridged);
        case FrameType.imgOffer:
          if (!isPeerReplay) {
            await _onImgOffer(f, rssi, at, viaPhones: viaPhones);
          }
        case FrameType.imgChunk:
          if (!isPeerReplay && _toUs(f, viaPhones: viaPhones)) {
            await images.onChunk(f, near: viaPhones);
          }
        case FrameType.imgReq:
          if (!isPeerReplay && _toUs(f, viaPhones: viaPhones)) {
            await images.onRequest(f, near: viaPhones);
          }
        default:
          break; // PING and unknown types: nothing to show
      }
    } on PayloadFormatException {
      return; // malformed payload: ignore
    }
  }

  bool _toUs(Frame f, {required bool viaPhones}) =>
      f.dst ==
      (viaPhones
          ? phoneIdOf(store.me.userId)
          : link.on(phones: false)?.nodeInfo?.nodeId);

  Future<void> _onRoomMsg(
    Frame f,
    int? rssi,
    DateTime at, {
    required bool confirm,
    required bool viaPhones,
    required bool bridged,
    NetNote? net,
    String? missedFrom,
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
      if (net != null) {
        _groupFromNet(
          conv,
          f,
          inner,
          link.now().difference(at).inSeconds,
          fromBoard: !viaPhones,
        );
      } else if (link.now().difference(at) < _stillNews) {
        if (!viaPhones && !bridged) _heardOnBoard(inner.sender, at);
        _groupFromAir(
          conv,
          f,
          inner,
          fromBoard: !viaPhones,
          overLora: !viaPhones || bridged,
        );
      }
      // Everyone can write here, so only an SOS counts. The rest comes from
      // older apps: not shown, no receipt (DECISIONS #125).
      if (conv.id == ChatService.meshRoomId && inner.sos == null) return;
      // Someone you blocked: nothing shows, except an SOS (it could be real).
      final hidden = store.isBlocked(inner.sender);
      if (hidden && inner.sos == null && inner.ext is! GroupSosBody) {
        _keepRecent(conv, f, inner, at, fromBoard: !viaPhones, passOn: false);
        if (!inner.isReaction &&
            inner.location == null &&
            inner.ext == null &&
            confirm) {
          // So they can't tell, and don't retry.
          _scheduleRoomAck(conv, f, viaPhones: viaPhones);
        }
        return;
      }
      if (inner.sos != null || inner.ext is GroupSosBody) {
        // A running one is repeated: this one is over, or they lost the net.
        if (net != null && link.now().difference(at) > _oldSos) return;
        await _onSos(conv, f, inner, rssi, at);
        return;
      }
      final otherBoard = _fromOtherBoard(
        f,
        inner.sender,
        viaPhones: viaPhones,
        bridged: bridged,
      );
      // Things that quietly change what you see: only from their own board.
      if (otherBoard &&
          (inner.location != null ||
              inner.isReaction ||
              inner.ext != null && inner.ext is! PollBody)) {
        return;
      }
      _keepRecent(conv, f, inner, at, fromBoard: !viaPhones);
      if (inner.ext != null) {
        final before = conv.messages.length;
        _onExt(
          conv,
          f,
          inner,
          rssi,
          at,
          otherBoard: otherBoard,
          missedFrom: missedFrom,
        );
        if (missedFrom != null &&
            inner.ext is PollBody &&
            conv.messages.length > before) {
          _countMissed(conv);
        }
        return;
      }
      if (inner.location != null) {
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
        // Not through a bridge, nor through other phones.
        if (viaPhones &&
            inner.location?.mode == LocationMode.live &&
            _isDirect(f, viaPhones: true)) {
          _heardLiveNearby(conv, inner.sender);
        }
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
        if (!already) {
          _addIncoming(
            conv,
            f,
            inner,
            rssi,
            at,
            otherBoard: otherBoard,
            missedFrom: missedFrom,
          );
          if (missedFrom != null) _countMissed(conv);
        } else {
          _replaceCopy(conv, f, inner, rssi, at, otherBoard, missedFrom);
        }
        if (confirm) _scheduleRoomAck(conv, f, viaPhones: viaPhones);
      }
      return;
    }
  }

  Future<void> _onDm(
    Frame f,
    int? rssi,
    DateTime at, {
    required bool viaPhones,
    required bool bridged,
    NetNote? net,
  }) async {
    final p = DmPayload.decode(f.payload);
    if (p.toUser != store.me.userId) return;
    // The same copy arriving twice (e.g. via two relays) is ACKed once;
    // a retry has a fresh nonce, so it's ACKed again.
    final copy = '${f.src}:${f.msgId}:${base64Encode(p.nonce)}';
    if (_sameCopy(copy)) return;
    // Try the keys of every peer we know on the sending node.
    for (final peer in _maybeFrom(f, viaPhones: viaPhones)) {
      final plain = await cipher.open(
        'dm:${peer.userId}',
        p.ciphertext,
        nonce: p.nonce,
        ad: f.associatedData(),
      );
      if (plain == null) continue;
      final inner = InnerPlaintext.decode(plain);
      if (inner.sender != peer.userId) continue;
      if (!viaPhones) {
        _provedBoard(peer, f.src, inner.sentAt);
        if (net == null && !bridged) _heardOnBoard(peer.userId, at);
      }
      // A courier's copy says nothing about where the sender is now.
      final written = ChatService._sentAt(inner.sentAt);
      final fresh =
          written == null ||
          at.difference(written) < ChatService.guestFor;
      if (viaPhones == bridged && fresh) {
        _heardOnLora(peer.userId, guest: bridged);
      }
      if (peer.blocked) {
        await _sendAck(
          peer,
          f,
          viaPhones: viaPhones,
          bridged: bridged,
          net: net,
        ); // hidden here; they can't tell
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
      await _sendAck(
        peer,
        f,
        viaPhones: viaPhones,
        bridged: bridged,
        net: net,
      );
      return;
    }
  }

  /// Whose DM this could be: first those on the sending board, then everyone
  /// else, because they may have changed boards (or somebody claimed so).
  @override
  List<Peer> _maybeFrom(Frame f, {required bool viaPhones}) {
    bool here(Peer x) =>
        (viaPhones ? phoneIdOf(x.userId) : x.nodeId) == f.src;
    final all = store.peers;
    final others = all.where((x) => !here(x));
    // Each one costs a key calculation, so not every stranger.
    final strangers = others.where((x) => !store.isContact(x)).toList()
      ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    return [
      ...all.where(here),
      ...others.where(store.isContact),
      ...strangers.take(32),
    ];
  }

  /// A DM only they could have written came from board [src]: that's theirs.
  void _provedBoard(Peer peer, int src, int sentAt) {
    if (peer.nodeId == src || sentAt <= peer.provenAt) return;
    peer
      ..nodeId = src
      ..provenAt = sentAt;
    store.savePeer(peer);
  }

  /// A room message that names someone whose board we know for sure, from
  /// another board. Boards put their own id on what they send.
  @override
  bool _fromOtherBoard(
    Frame f,
    int sender, {
    required bool viaPhones,
    required bool bridged,
  }) {
    final p = store.peer(sender);
    if (p == null || p.signKey == null) return false;
    // Whoever wrote the envelope chose what its `src` says. Over LoRa it only
    // counts for somebody who proved to be without a board.
    if (bridged && viaPhones && !_isGuest(sender)) return true;
    if (viaPhones) return f.src != phoneIdOf(sender);
    return p.nodeId != noBoardId && p.nodeId != f.src;
  }

  /// From the board's inbox it may be up to an hour old.
  static const _stillNews = Duration(hours: 1);

  /// A private SOS from the internet counts this long.
  static const _oldSos = Duration(hours: 1);

  /// A signed SOS we can't check yet, by sender: their ANNOUNCE may still
  /// come. With what we made of it so far.
  final Map<
    int,
    (Conversation, Frame, InnerPlaintext, int?, DateTime, SosProof)
  >
  _unproven = {};

  @override
  Future<void> _proveSos(int userId) async {
    final u = _unproven.remove(userId);
    if (u == null) return;
    final (conv, f, inner, rssi, at, was) = u;
    if (!identical(store.conversation(conv.id), conv)) return;
    await _onSos(conv, f, inner, rssi, at, was: was);
  }

  Future<void> _onSos(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at, {
    SosProof? was,
  }) async {
    // A public SOS only counts in #mesh, where everyone can read it; a
    // private one only in a group.
    if ((inner.sos != null) != (conv.id == ChatService.meshRoomId)) return;
    final proof = await _proofOf(conv, inner);
    // Also if the signature doesn't fit the key we know: that one could be
    // somebody else's.
    if (proof == SosProof.unknown ||
        proof == SosProof.none && inner.signed != null) {
      _unproven
        ..remove(inner.sender)
        ..[inner.sender] = (conv, f, inner, rssi, at, proof);
      if (_unproven.length > 32) _unproven.remove(_unproven.keys.first);
    }
    if (proof == was) return; // nothing new
    final m = inner.sos != null
        ? _incomingLocation(f, inner, rssi, at)
        : _incomingGroupSos(f, inner, rssi, at);
    m.location!
      ..proof = proof
      ..signedBy = proof == SosProof.disputed
          ? store.rivalSignKey(inner.sender)
          : null;
    store.applyIncomingLocation(conv.id, m);
  }

  Future<SosProof> _proofOf(Conversation conv, InnerPlaintext inner) async {
    final signed = inner.signed;
    final roomKey = keys.room(conv.title);
    if (signed == null || roomKey == null) return SosProof.none;
    final signKey = store.peer(inner.sender)?.signKey;
    if (signKey == null) return SosProof.unknown;
    final part = InnerPlaintext.signedPart(
      MeshCrypto.sha256(roomKey),
      signed.plain,
    );
    if (await MeshCrypto.verify(signKey, part, signed.signature)) {
      return SosProof.confirmed;
    }
    final rival = store.rivalSignKey(inner.sender);
    return rival != null &&
            await MeshCrypto.verify(rival, part, signed.signature)
        ? SosProof.disputed
        : SosProof.none;
  }

  /// This room message is already here, or you deleted it.
  @override
  bool _haveRoom(Conversation conv, int userId, int msgId) =>
      store.isDeleted(conv.id, userId, msgId) ||
      conv.messages.any(
        (m) => !m.outgoing && m.msgId == msgId && m.senderUserId == userId,
      );

  /// This DM is already here, or you deleted it.
  @override
  bool _haveDm(Conversation conv, int userId, int msgId) =>
      store.isDeleted(conv.id, userId, msgId) ||
      conv.messages.any((m) => !m.outgoing && m.msgId == msgId);

  @override
  Future<void> _sendAck(
    Peer peer,
    Frame dmFrame, {
    required bool viaPhones,
    required bool bridged,
    NetNote? net,
  }) async {
    final mac = await cipher.ackMac('dm:${peer.userId}', dmFrame.msgId);
    // Back the way it came: the sender may not be on the other network.
    final out = bridged ? link.toGuests : link.on(phones: viaPhones);
    if (mac == null || out == null && net == null) return;
    final payload = DmAckPayload(
      toUser: peer.userId,
      ackedMsgId: dmFrame.msgId,
      mac: mac,
    ).encode();
    if (net != null) return _ackOnNet(peer, dmFrame, payload, net);
    await out!.send(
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
    // Given up already, but a copy did arrive (over the other network).
    final late = p == null ? store.findOutgoing(a.ackedMsgId) : null;
    final waiting =
        late?.$2.status == DeliveryStatus.failed ||
        (late?.$2.carriedBy ?? 0) > 0 ||
        (late?.$2.onNet ?? false);
    if (p != null ? !p.isDm : !waiting) return;
    final from = p?.peerUserId ?? late?.$1.peerUserId;
    final expected = await cipher.ackMac('dm:$from', a.ackedMsgId);
    if (expected == null || !ChatService._equal(expected, a.mac)) return;
    p?.cancelTimers();
    _pending.remove(a.ackedMsgId);
    _onDelivered.remove(a.ackedMsgId)?.call();
    store.setStatus(p?.bubbleId ?? a.ackedMsgId, DeliveryStatus.delivered);
  }

  /// The original of a message that a member had passed on (PROTOCOL.md
  /// §3.6.6): it takes the copy's place.
  @override
  void _replaceCopy(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at,
    bool otherBoard,
    String? missedFrom,
  ) {
    final copy = conv.messages
        .where(
          (m) =>
              m.copied &&
              m.msgId == f.msgId &&
              m.senderUserId == inner.sender,
        )
        .firstOrNull;
    if (copy == null) return;
    store.replaceCopy(
      conv.id,
      _incoming(
        f,
        inner,
        rssi,
        copy.at, // or it would move after a restart
        otherBoard: otherBoard,
        missedFrom: missedFrom,
      ),
    );
  }

  @override
  void _addIncoming(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at, {
    bool otherBoard = false,
    String? missedFrom,
  }) {
    final m = _incoming(
      f,
      inner,
      rssi,
      at,
      otherBoard: otherBoard,
      missedFrom: missedFrom,
    );
    store.addMessage(conv.id, m);
    if (m.timer != DisappearTimer.off) _watchExpiry();
  }

  @override
  ChatMessage _incoming(
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at, {
    bool otherBoard = false,
    String? missedFrom,
  }) {
    final peer = store.peer(inner.sender);
    final effect = MessageEffect.of(inner.effect);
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
      sentAt: ChatService._sentAt(inner.sentAt),
      urgent: inner.urgent,
      effect: effect,
      // Too late for a show; a hidden one still opens with a tap.
      effectSeen: missedFrom != null && effect != MessageEffect.hidden,
      timer: DisappearTimer.of(inner.timer),
      otherBoard: otherBoard,
      missedFrom: missedFrom,
    );
  }
}
