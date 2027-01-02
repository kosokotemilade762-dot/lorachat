part of '../chat_service.dart';

/// Messages over the internet, next to LoRa and Bluetooth (PROTOCOL.md §8).
mixin _Internet on _ChatServiceCore {
  InternetLink? _net;
  InternetLink? get internet => _net;
  StreamSubscription<NetNote>? _netSub;
  Timer? _netAnnouncer;
  DateTime? _netAnnouncedAt;

  /// Mailboxes of people, besides the groups': the ones you write with first.
  static const maxPeople = 40;

  /// Somebody heard in a mailbox this lately is online (§8.3).
  static const onlineFor = Duration(minutes: 25);
  static const _announceEvery = Duration(minutes: 10);

  /// Written without internet: sent if it is back this soon.
  static const laterFor = Duration(minutes: 10);
  static const _maxLater = 50;

  void useInternet(InternetLink net) {
    _net = net
      ..boxes = _boxes
      ..onOnline = _onOnline;
    _netSub = net.notes.listen(_onNote);
    store.addListener(net.refresh);
  }

  @override
  void _disposeNet() {
    _netSub?.cancel();
    _netAnnouncer?.cancel();
    final net = _net;
    if (net != null) store.removeListener(net.refresh);
  }

  /// Somebody heard in [room] (or, with '', in your own mailbox) -> when.
  final Map<String, Map<int, DateTime>> _netHeard = {};

  bool isOnline(int userId) => _netHeard.keys.any((r) => _isIn(r, userId));

  bool _isIn(String room, int userId) {
    final at = _netHeard[room]?[userId];
    return at != null && link.now().difference(at) < onlineFor;
  }

  void _heardOnNet(int userId, NetNote n) {
    // Only what they just sent themselves.
    if (link.now().millisecondsSinceEpoch ~/ 1000 - n.payload.at > 60) return;
    (_netHeard[n.box.isRoom ? n.box.keyId : ''] ??= {})[userId] = link.now();
  }

  @override
  void _metOnNet(int userId, NetNote note, {required bool isNew}) {
    _heardOnNet(userId, note);
    if (isNew) unawaited(_announceOnNet()); // so that they know us too
  }

  // ------------------------------------------------------------ what may go

  /// Whether this chat uses the internet at all.
  bool mayUseInternet(Conversation c) =>
      (_net?.enabled ?? false) &&
      !link.isDemo &&
      c.id != ChatService.meshRoomId &&
      !c.radioOnly &&
      !(c.peerUserId != null && store.isBlocked(c.peerUserId));

  /// What never goes there: what disappears, what is only true for a moment,
  /// and questions that are for people nearby.
  bool _mayGo(Conversation c, Uint8List plain) {
    if (!mayUseInternet(c)) return false;
    final InnerPlaintext inner;
    try {
      inner = InnerPlaintext.decode(plain);
    } on PayloadFormatException {
      return false;
    }
    final ext = inner.ext;
    if (ext is TimerBody) return true;
    if (c.timer != DisappearTimer.off || inner.timer != 0) return false;
    if (ext != null) {
      return ext is PollBody ||
          ext is VoteBody ||
          ext is PollCloseBody ||
          ext is PinBody ||
          ext is PlaceBody ||
          ext is GroupSosBody ||
          ext is SosSeenBody;
    }
    return inner.sos == null && inner.location?.mode != LocationMode.live;
  }

  List<NetBox> _boxes() {
    if (link.isDemo) return const [];
    final people = store.peers.where((p) => !p.blocked).toList()
      ..sort((a, b) {
        final (x, y) = (store.isContact(a) ? 0 : 1, store.isContact(b) ? 0 : 1);
        return x != y ? x - y : b.lastSeen.compareTo(a.lastSeen);
      });
    final ids = {
      for (final p in people.take(maxPeople)) p.userId,
      ...store.preVerified.take(maxPeople),
    }.toList()..sort(); // not by who was heard last: that changes all the time
    return [
      for (final c in placeGroups)
        if (!c.radioOnly) NetBox.room(c.id, c.roomTag!),
      for (final id in ids) NetBox.dm(id),
    ];
  }

  @override
  _Route? _netRoute(Conversation conv) {
    final n = _net;
    return n != null &&
            n.online &&
            !link.boardGone &&
            conv.timer == DisappearTimer.off &&
            mayUseInternet(conv)
        ? _Route(n, phoneIdOf(store.me.userId), net: true)
        : null;
  }

  /// With no board and no phones nearby, this chat still works right now.
  bool worksOnline(Conversation conv) => _netRoute(conv) != null;

  // --------------------------------------------------------------- sending

  /// Private groups [userId] is in, as far as we know, the liveliest first.
  List<Conversation> _sharedGroups(int userId) {
    DateTime last(Conversation c) =>
        c.messages.isEmpty ? DateTime(0) : c.messages.last.at;
    return [
      for (final c in placeGroups)
        if (mayUseInternet(c) &&
            (_isIn(c.id, userId) ||
                c.messages.any((m) => m.senderUserId == userId)))
          c,
    ]..sort((a, b) => last(b).compareTo(last(a)));
  }

  final Map<int, (_Pending, Conversation, DateTime)> _later = {};

  @override
  Future<bool> _toNet(
    int msgId,
    _Pending p,
    Conversation conv,
    Peer? peer,
  ) {
    final n = _net;
    if (n == null || p.imageOffer || !_mayGo(conv, p.inner)) {
      return Future.value(false);
    }
    if (!n.online) {
      if (!p.onNet) _later[msgId] = (p, conv, link.now());
      if (_later.length > _maxLater) _later.remove(_later.keys.first);
      return Future.value(false);
    }
    return p.netBusy = _put(n, msgId, p, conv, peer).whenComplete(
      () => p.netBusy = null,
    );
  }

  Future<bool> _put(
    InternetLink n,
    int msgId,
    _Pending p,
    Conversation conv,
    Peer? peer,
  ) async {
    // Nobody answered: somebody in a group you share may bring it to them.
    final wide = peer != null && (p.netTries > 0 || !isOnline(peer.userId));
    final boxes = [
      if (!p.onNet)
        peer == null
            ? NetBox.room(conv.id, conv.roomTag!)
            : NetBox.dm(peer.userId),
      if (wide)
        for (final g in _sharedGroups(peer.userId).take(3))
          NetBox.room(g.id, g.roomTag!),
    ];
    if (boxes.isEmpty) return p.onNet;
    p.netTries++;
    try {
      final route = _Route(n, phoneIdOf(store.me.userId), net: true);
      final s = await _seal(route, conv, peer, msgId, p.inner, ttl: 0);
      final f = Frame(
        type: s.type,
        ttl: 0,
        src: route.nodeId,
        dst: s.dst,
        msgId: msgId,
        payload: s.payload,
      );
      _knownOnNet(f);
      _keepOwn(route, conv, s, p.inner);
      final took = await Future.wait(boxes.map((b) => n.put(b, f)));
      if (!p.onNet && took.first) p.onNet = true;
      if (!took.contains(true)) return p.onNet;
    } catch (e) {
      debugPrint('Internet: not sent: $e');
      return p.onNet;
    }
    store
      ..setOnNet(p.bubbleId)
      ..setStatus(p.bubbleId, DeliveryStatus.transmitted);
    if (!_pending.containsKey(msgId)) _watchCarried();
    return true;
  }

  /// A text that waits for the board goes here at once.
  @override
  Future<void> _heldToNet(
    int msgId,
    Conversation conv,
    Uint8List inner,
  ) async {
    final user = conv.peerUserId;
    final p = _Pending(
      conversationId: conv.id,
      isDm: user != null,
      peerUserId: user,
      inner: inner,
      bubbleId: msgId,
      ttl: 0,
    );
    await _toNet(msgId, p, conv, user == null ? null : store.peer(user));
  }

  /// The radio gave up, but a relay has it: whoever it is for may come online.
  @override
  bool _leaveOnNet(int msgId, _Pending p) {
    if (!p.onNet) return false;
    p.cancelTimers();
    _pending.remove(msgId);
    p.report(false);
    store.setStatus(p.bubbleId, DeliveryStatus.transmitted);
    _watchCarried();
    return true;
  }

  void _onOnline(bool online) {
    _netAnnouncer?.cancel();
    if (!online) return;
    unawaited(_announceOnNet());
    _netAnnouncer = Timer.periodic(
      _announceEvery,
      (_) => unawaited(_announceOnNet()),
    );
    final since = link.now().subtract(laterFor);
    final waiting = _later.entries.toList();
    _later.clear();
    for (final MapEntry(key: msgId, value: (p, conv, at)) in waiting) {
      // Deleted, sent again by hand, or there already.
      final m = store.findOutgoing(p.bubbleId)?.$2;
      final bubble = msgId == p.bubbleId;
      if (at.isBefore(since) ||
          bubble && (m == null || m.status == DeliveryStatus.delivered) ||
          !identical(store.conversation(conv.id), conv)) {
        continue;
      }
      final user = p.peerUserId;
      _toNet(msgId, p, conv, user == null ? null : store.peer(user));
    }
  }

  /// Says "I'm here" in every group, and to people whose code you scanned but
  /// who don't know you yet. It names no board: you are at the end of the
  /// internet, wherever your board is.
  @override
  Future<void> _announceOnNet() async {
    final n = _net;
    if (n == null || !n.online || store.me.nickname.isEmpty) return;
    final last = _netAnnouncedAt;
    final now = link.now();
    if (last != null && now.difference(last).inSeconds.abs() < 20) return;
    _netAnnouncedAt = now;
    final frame = Frame(
      type: FrameType.announce,
      ttl: 0,
      src: phoneIdOf(store.me.userId),
      dst: broadcastId,
      msgId: randomId(),
      payload: AnnouncePayload(
        publicKey: keys.identity.publicKey,
        nickname: store.me.nickname,
        proof: await _announceProof(node: noNode),
      ).encode(),
    );
    final boxes = [
      for (final c in placeGroups)
        if (mayUseInternet(c)) NetBox.room(c.id, c.roomTag!),
      for (final id in store.preVerified.take(maxPeople)) NetBox.dm(id),
    ];
    for (final b in boxes) {
      await n.put(b, frame);
    }
  }

  // ------------------------------------------------------------- receiving

  /// Frames that are, or were, on the internet: each counts once.
  final _onNetKeys = <String>{};

  static String _frameKey(Frame f) =>
      '${f.type}:${f.src}:${f.msgId}:${crc16(f.payload)}';

  bool _knownOnNet(Frame f) {
    if (!_onNetKeys.add(_frameKey(f))) return false;
    if (_onNetKeys.length > 2048) _onNetKeys.remove(_onNetKeys.first);
    return true;
  }

  Future<void> _onNote(NetNote n) async {
    final f = n.frame;
    if (!_knownOnNet(f)) return;
    final age = max(0, _nowS() - n.payload.at);
    final direct = f.type == FrameType.dm || f.type == FrameType.dmAck;
    if (direct && !PhoneMeshLink.isFor(store.me.userId, f)) return;
    await _onFrame(
      f.encode(),
      null,
      ageS: age > InternetLink.liveFor.inSeconds ? age : 0,
      isPeerReplay: false,
      viaPhones: !n.payload.fromBoard,
      net: n,
    );
  }

  /// Back to the mailbox the message came from.
  @override
  void _ackOnNet(Peer peer, Frame dmFrame, Uint8List payload, NetNote note) {
    _heardOnNet(peer.userId, note);
    final f = Frame(
      type: FrameType.dmAck,
      ttl: 0,
      src: phoneIdOf(store.me.userId),
      dst: dmFrame.src,
      msgId: randomId(),
      payload: payload,
    );
    _knownOnNet(f);
    unawaited(_net?.put(note.box, f));
  }
}
