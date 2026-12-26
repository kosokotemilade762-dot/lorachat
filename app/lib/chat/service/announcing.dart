part of '../chat_service.dart';

/// Telling others you are here, and what they announce.
mixin _Announcing on _ChatServiceCore {
  DateTime? _lastAnnounceAt;

  /// Broadcasts our nickname + public key (PROTOCOL.md §3.1, §5.6), to boards
  /// and to phones nearby. Returns false when there's no board connected (or
  /// no nickname yet).
  @override
  Future<bool> announceNow() async {
    final outs = [
      ?link.on(phones: false),
      ?link.on(phones: true),
    ].where((l) => l.state == LinkState.connected).toList();
    if (outs.isEmpty || store.me.nickname.isEmpty) return false;
    _lastAnnounceAt = link.now();
    for (final out in outs) {
      await _announceOn(out);
    }
    return true;
  }

  @override
  Future<void> _announceOn(NodeLink out) async {
    if (store.me.nickname.isEmpty) return;
    final payload = AnnouncePayload(
      publicKey: keys.identity.publicKey,
      nickname: store.me.nickname,
    ).encode();
    await out.send(
      BleSend(
        type: FrameType.announce,
        dst: broadcastId,
        ttl: ttl,
        msgId: _rng.nextInt(0xFFFFFFFF) + 1,
        payload: payload,
      ),
    );
  }

  /// Announces unless we did so in the last [announceMinGap]
  /// (app back in the foreground, or someone new just announced).
  Future<void> announceIfStale() async {
    final last = _lastAnnounceAt;
    if (last != null &&
        link.now().difference(last) < ChatService.announceMinGap) {
      return;
    }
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

  /// Peers heard within the last 30 minutes.
  int get recentPeerCount {
    final since = link.now().subtract(const Duration(minutes: 30));
    return store.peers.where((p) => p.lastSeen.isAfter(since)).length;
  }

  @override
  void _scheduleAnnounce() {
    _announceTimer?.cancel();
    final peers = recentPeerCount;
    final every = ChatService.adaptiveAnnounceInterval(announceEvery, peers);
    final jitterMs = ChatService.adaptiveAnnounceInterval(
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

  @override
  void _onAnnounce(
    Frame f,
    int? rssi,
    int ageS, {
    required bool live,
    required bool viaPhones,
  }) {
    final a = AnnouncePayload.decode(f.payload);
    final uid = userIdFromPublicKey(a.publicKey);
    if (uid == store.me.userId) return;
    // Someone new is on the air: they may have connected after our last
    // announce, so tell them about us (otherwise only one side could verify
    // the other). Phones introduce themselves when they link up, and what one
    // says never causes traffic over LoRa.
    if (live && store.peer(uid) == null && viaPhones == link.isPhones) {
      _scheduleReplyAnnounce();
    }
    // PLAN.md §7.4: a new key using a contact's nickname or board gets a warning.
    final replaced = store.keyChangeCandidate(
      userId: uid,
      nickname: a.nickname,
      nodeId: viaPhones ? null : f.src, // a phone's address is no board
    );
    store.upsertPeer(
      Peer(
        userId: uid,
        nickname: a.nickname,
        // Heard over Bluetooth: their board, if any, stays as we knew it.
        nodeId: viaPhones ? store.peer(uid)?.nodeId ?? noBoardId : f.src,
        publicKey: a.publicKey,
        lastSeen: link.now().subtract(Duration(seconds: ageS)),
        rssi: rssi,
        keyChangedFrom: replaced?.userId,
      ),
    );
    if (ageS == 0) {
      _onPeerHeard(uid, viaPhones: viaPhones);
      final p = store.peer(uid);
      if (p != null) onPeerHeard?.call(p);
    }
  }
}
