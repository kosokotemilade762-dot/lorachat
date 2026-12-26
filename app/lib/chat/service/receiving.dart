part of '../chat_service.dart';

/// Reading frames from the mesh into messages.
mixin _Receiving on _ChatServiceCore {
  final Set<int> _seen = {}; // frames already handled: src * 2^32 + msgId, per network

  @override
  Future<void> _onFrame(
    Uint8List raw,
    int? rssi, {
    required int ageS,
    required bool isPeerReplay,
    required bool viaPhones,
  }) async {
    final Frame f;
    try {
      f = Frame.decode(raw);
    } on FrameFormatException {
      return;
    }
    final stored = !isPeerReplay && ageS > 0;
    final at = link.now().subtract(Duration(seconds: ageS));
    if (!isPeerReplay && !stored && _isDirect(f, viaPhones: viaPhones)) {
      _directHeard[(viaPhones, f.src)] = at;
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
          (viaPhones ? 0x1000000000000 : 0);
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
          );
        case FrameType.roomMsg:
          await _onRoomMsg(
            f,
            rssi,
            at,
            stored: stored,
            viaPhones: viaPhones,
          );
        case FrameType.dm:
          await _onDm(f, rssi, at, viaPhones: viaPhones);
        case FrameType.dmAck:
          await _onDmAck(f);
        case FrameType.roomAck:
          if (!isPeerReplay && !stored) {
            await _onRoomAck(f, viaPhones: viaPhones);
          }
        case FrameType.imgOffer:
          if (!isPeerReplay && !viaPhones) await _onImgOffer(f, rssi, at);
        case FrameType.imgChunk:
          if (!isPeerReplay &&
              !viaPhones &&
              f.dst == link.nodeInfo?.nodeId) {
            await images.onChunk(f);
          }
        case FrameType.imgReq:
          if (!isPeerReplay &&
              !viaPhones &&
              f.dst == link.nodeInfo?.nodeId) {
            await images.onRequest(f);
          }
        default:
          break; // PING and unknown types: nothing to show
      }
    } on PayloadFormatException {
      return; // malformed payload: ignore
    }
  }

  Future<void> _onRoomMsg(
    Frame f,
    int? rssi,
    DateTime at, {
    bool stored = false,
    required bool viaPhones,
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
          // So they can't tell, and don't retry.
          _scheduleRoomAck(conv, f, viaPhones: viaPhones);
        }
        return;
      }
      if (inner.ext != null) {
        _onExt(conv, f, inner, rssi, at);
        return;
      }
      if (inner.location != null || inner.sos != null) {
        // SOS only counts in #mesh, where everyone can read it.
        if (inner.sos != null && conv.id != ChatService.meshRoomId) return;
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
        // Stored: stale by now, no ACK.
        if (!stored) _scheduleRoomAck(conv, f, viaPhones: viaPhones);
      }
      return;
    }
  }

  Future<void> _onDm(
    Frame f,
    int? rssi,
    DateTime at, {
    required bool viaPhones,
  }) async {
    final p = DmPayload.decode(f.payload);
    if (p.toUser != store.me.userId) return;
    // The same copy arriving twice (e.g. via two relays) is ACKed once;
    // a retry has a fresh nonce, so it's ACKed again.
    final copy = '${f.src}:${f.msgId}:${base64Encode(p.nonce)}';
    if (!_seenDmCopies.add(copy)) return;
    if (_seenDmCopies.length > 512) _seenDmCopies.remove(_seenDmCopies.first);
    // Try the keys of every peer we know on the sending node.
    for (final peer in store.peers.where(
      (x) => (viaPhones ? phoneIdOf(x.userId) : x.nodeId) == f.src,
    )) {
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
        await _sendAck(
          peer,
          f,
          viaPhones: viaPhones,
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
      await _sendAck(peer, f, viaPhones: viaPhones);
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
  @override
  bool _haveDm(Conversation conv, int userId, int msgId) =>
      store.isDeleted(conv.id, userId, msgId) ||
      conv.messages.any((m) => !m.outgoing && m.msgId == msgId);

  @override
  Future<void> _sendAck(
    Peer peer,
    Frame dmFrame, {
    required bool viaPhones,
  }) async {
    final mac = await cipher.ackMac('dm:${peer.userId}', dmFrame.msgId);
    // Back the way it came: the sender may not be on the other network.
    final out = link.on(phones: viaPhones);
    if (mac == null || out == null) return;
    final payload = DmAckPayload(
      toUser: peer.userId,
      ackedMsgId: dmFrame.msgId,
      mac: mac,
    ).encode();
    await out.send(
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
    if (p != null ? !p.isDm : late?.$2.status != DeliveryStatus.failed) return;
    final from = p?.peerUserId ?? late?.$1.peerUserId;
    final expected = await cipher.ackMac('dm:$from', a.ackedMsgId);
    if (expected == null || !ChatService._equal(expected, a.mac)) return;
    p?.cancelTimers();
    _pending.remove(a.ackedMsgId);
    _onDelivered.remove(a.ackedMsgId)?.call();
    store.setStatus(p?.bubbleId ?? a.ackedMsgId, DeliveryStatus.delivered);
  }

  void _addIncoming(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at,
  ) {
    final mesh = conv.id == ChatService.meshRoomId;
    final m = _incoming(f, inner, rssi, at, mesh: mesh);
    store.addMessage(conv.id, m);
    if (m.timer != DisappearTimer.off) _watchExpiry();
  }

  @override
  ChatMessage _incoming(
    Frame f,
    InnerPlaintext inner,
    int? rssi,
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
      sentAt: ChatService._sentAt(inner.sentAt),
      urgent: inner.urgent,
      // #mesh is public: no full-screen effects or timers from strangers.
      effect: mesh && effect.fullScreen ? MessageEffect.none : effect,
      timer: mesh ? DisappearTimer.off : DisappearTimer.of(inner.timer),
    );
  }
}
