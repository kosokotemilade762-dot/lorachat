part of '../chat_service.dart';

/// Telling others you are here, and what they announce.
mixin _Announcing on _ChatServiceCore {
  DateTime? _lastAnnounceAt;

  /// Regular announces sent so far.
  int _regular = 0;

  /// Broadcasts our nickname + public key (PROTOCOL.md §3.1, §5.6), to boards
  /// and to phones nearby. Returns false when there's no board connected (or
  /// no nickname yet).
  @override
  Future<bool> announceNow({bool signed = true}) async {
    final outs = [
      ?link.on(phones: false),
      ?link.on(phones: true),
    ].where((l) => l.state == LinkState.connected).toList();
    unawaited(_announceOnNet());
    if (outs.isEmpty || store.me.nickname.isEmpty) return false;
    _lastAnnounceAt = link.now();
    for (final out in outs) {
      await _announceOn(out, signed: signed);
    }
    return true;
  }

  @override
  Future<void> _announceOn(NodeLink out, {bool signed = true}) async {
    if (store.me.nickname.isEmpty) return;
    final msgId = randomId();
    // Between phones the bigger one costs nothing.
    final proof = signed || out.isPhones ? await _announceProof() : null;
    final payload = AnnouncePayload(
      publicKey: keys.identity.publicKey,
      nickname: store.me.nickname,
      proof: proof,
    ).encode();
    await out.send(
      BleSend(
        type: FrameType.announce,
        dst: broadcastId,
        ttl: ttl,
        msgId: msgId,
        payload: payload,
      ),
    );
  }

  @override
  Future<AnnounceProof> _announceProof({int? node}) async {
    final me = keys.identity;
    final signKey = await me.signKey();
    final at = link.now().millisecondsSinceEpoch ~/ 1000;
    node ??= _route(phones: false)?.nodeId ?? noNode;
    final part = AnnouncePayload.signedPart(
      publicKey: me.publicKey,
      signKey: signKey,
      at: at,
      node: node,
      nickname: store.me.nickname,
    );
    return AnnounceProof(
      signKey: signKey,
      at: at,
      node: node,
      signature: await me.sign(part),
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
      // Signed ones are three times as long, so most of the regular ones
      // aren't: a crowd would lose messages over it (DECISIONS #110).
      announceNow(signed: ++_regular % ChatService.signedAnnounceEvery == 0);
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
    required bool bridged,
    NetNote? net,
  }) {
    final a = AnnouncePayload.decode(f.payload);
    final uid = userIdFromPublicKey(a.publicKey);
    if (uid == store.me.userId) return;
    final known = store.peer(uid);
    if (known != null && !ChatService._equal(known.publicKey, a.publicKey)) {
      return; // somebody else whose key gives the same short id
    }
    final proof = a.proof;
    if (proof != null) {
      if (!viaPhones && proof.node != f.src) return; // sent on by a stranger
      _proving = Future.wait([
        ?_proving,
        _checkAnnounce(
          a,
          proof,
          uid,
          rssi,
          ageS,
          live,
          viaPhones,
          bridged,
          net,
          f,
        ),
      ]);
      return;
    }
    if (net != null) return; // there they are always signed
    // A short one proves nothing: anyone can send it. It can introduce
    // someone, but not change what we know about a contact.
    final trusted =
        known != null && (known.signKey != null || store.isContact(known));
    final board = known?.nodeId ?? noBoardId;
    if (trusted && !viaPhones && board != noBoardId && f.src != board) return;
    _meet(
      a,
      uid,
      nickname: trusted ? known.nickname : a.nickname,
      nodeId: viaPhones ? board : f.src,
      rssi: rssi,
      ageS: ageS,
      live: live,
      viaPhones: viaPhones,
      bridged: bridged,
    );
  }

  Future<void> _checkAnnounce(
    AnnouncePayload a,
    AnnounceProof p,
    int uid,
    int? rssi,
    int ageS,
    bool live,
    bool viaPhones,
    bool bridged,
    NetNote? net,
    Frame f,
  ) async {
    final part = AnnouncePayload.signedPart(
      publicKey: a.publicKey,
      signKey: p.signKey,
      at: p.at,
      node: p.node,
      nickname: a.nickname,
    );
    if (!await MeshCrypto.verify(p.signKey, part, p.signature)) return;
    final known = store.peer(uid);
    final signKey = known?.signKey ?? store.preSignKey(uid);
    if (signKey != null && !ChatService._equal(signKey, p.signKey)) {
      // Whoever was first isn't always the real one. We keep the key we have,
      // but an SOS signed with this one must not get lost.
      store.addRivalKey(uid, p.signKey);
      await _proveSos(uid);
      return;
    }
    // Recorded earlier and sent again. (A last time in the future was a wrong
    // clock.)
    final last = known?.provenAt ?? 0;
    final isNew = known == null;
    if (p.at < last && last <= _nowS()) return;
    _meet(
      a,
      uid,
      nickname: a.nickname,
      nodeId: p.node != noNode ? p.node : known?.nodeId ?? noBoardId,
      proof: p,
      rssi: rssi,
      ageS: ageS,
      live: live,
      viaPhones: viaPhones,
      bridged: bridged,
      net: net != null,
      hello: f,
    );
    // One that somebody passed on from LoRa doesn't say they are online.
    if (net != null && viaPhones) {
      _metOnNet(uid, net, signedAt: p.at, isNew: isNew);
    }
    await _proveSos(uid);
  }

  /// What an ANNOUNCE says is good: remember it.
  void _meet(
    AnnouncePayload a,
    int uid, {
    required String nickname,
    required int nodeId,
    AnnounceProof? proof,
    required int? rssi,
    required int ageS,
    required bool live,
    required bool viaPhones,
    required bool bridged,
    bool net = false,
    Frame? hello,
  }) {
    // Which network it really came in on.
    final fromPhones = viaPhones != bridged;
    // Someone new is on the air: they may have connected after our last
    // announce, so tell them about us (otherwise only one side could verify
    // the other). Phones introduce themselves when they link up, and what one
    // says never causes traffic over LoRa.
    if (live &&
        !net &&
        store.peer(uid) == null &&
        fromPhones == link.isPhones) {
      _scheduleReplyAnnounce();
    }
    // PLAN.md §7.4: a new key using a contact's nickname or board gets a warning.
    final replaced = store.keyChangeCandidate(
      userId: uid,
      nickname: nickname,
      nodeId: nodeId == noBoardId ? null : nodeId,
    );
    store.upsertPeer(
      Peer(
        userId: uid,
        nickname: nickname,
        nodeId: nodeId,
        publicKey: a.publicKey,
        lastSeen: link.now().subtract(Duration(seconds: ageS)),
        rssi: rssi,
        keyChangedFrom: replaced?.userId,
        signKey: proof?.signKey,
        provenAt: proof?.at ?? 0,
      ),
    );
    // One without proof doesn't say where someone we can check is. And one that
    // names a board isn't from somebody without: a stranger put it in an
    // envelope.
    final proven = proof != null && (!bridged || proof.node == noNode);
    if (proof != null && proof.node != noNode) _guests.remove(uid);
    if (!fromPhones && !net && (proven || store.peer(uid)?.signKey == null)) {
      _heardOnLora(uid, guest: bridged);
    }
    if (!fromPhones && !bridged && !net) {
      _heardOnBoard(
        uid,
        link.now().subtract(Duration(seconds: ageS)),
        hello: hello,
      );
    }
    if (ageS == 0) {
      _onPeerHeard(uid, viaPhones: fromPhones);
      final p = store.peer(uid);
      if (p != null) onPeerHeard?.call(p);
    }
  }
}
