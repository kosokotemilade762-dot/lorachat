part of '../chat_service.dart';

/// One frame with the live positions of several members of a room, for the
/// people a bridge helps (PROTOCOL.md §3.11). Rooms only: a position shared in
/// a DM never goes in a list (owner, DECISIONS #118).
mixin _LocationLists on _ChatServiceCore {
  /// Room -> who shares live right next to us, and when we heard it.
  final Map<String, Map<int, DateTime>> _liveNearby = {};

  /// Room -> person -> the last position in a list, ours or somebody else's.
  final Map<String, Map<int, (GeoPoint, DateTime)>> _listed = {};
  final Map<String, DateTime> _listSentAt = {};
  final Map<String, Timer> _listTimers = {};

  @override
  bool _listsOthers(String room) {
    final since = link.now().subtract(ChatService.listNearFor);
    final near = _liveNearby[room]?..removeWhere((_, at) => at.isBefore(since));
    return link.helpsNearby && (near?.isNotEmpty ?? false);
  }

  /// A live position came straight from a phone nearby.
  void _heardLiveNearby(Conversation room, int userId) {
    if (!link.helpsNearby) return;
    (_liveNearby[room.id] ??= {})[userId] = link.now();
    _planList(room.id);
  }

  @override
  void _planList(String room) {
    if (_listTimers[room]?.isActive ?? false) return;
    final last = _listSentAt[room];
    final gap = last == null
        ? Duration.zero
        : ChatService.listEvery - link.now().difference(last);
    // Somebody else's list may cover the same people.
    final wait = Duration(milliseconds: 2000 + _rng.nextInt(4000));
    _listTimers[room] = Timer(
      gap.isNegative ? wait : gap + wait,
      () => _sendLists(room),
    );
  }

  bool _listDue(String room, int userId, GeoPoint point) {
    final last = _listed[room]?[userId];
    return last == null ||
        link.now().difference(last.$2) >= ChatService.farAnyway ||
        Geo.distanceM(last.$1, point) >= ChatService.farMovedM;
  }

  final Set<String> _listing = {}; // rooms whose list is being written

  Future<void> _sendLists(String room) async {
    if (!_listing.add(room)) return;
    try {
      await _writeLists(room);
    } finally {
      _listing.remove(room);
    }
  }

  Future<void> _writeLists(String room) async {
    final conv = store.conversation(room);
    final route = _route(phones: false);
    if (conv?.roomTag == null || route == null || !_listsOthers(room)) return;
    final now = link.now();
    final me = store.me.userId;
    var due = false;
    final all = <ListedPosition>[];
    for (final user in {me, ..._liveNearby[room]!.keys}) {
      final l = store.liveShare(room, user, now);
      final p = l?.point;
      if (l == null || p == null) continue;
      due |= _listDue(room, user, p);
      all.add((
        user: user,
        latE7: p.latE7,
        lonE7: p.lonE7,
        ageS: max(0, now.difference(l.updatedAt).inSeconds),
      ));
    }
    if (!due) return;
    // Usually one; people kilometres apart don't fit in the same list.
    for (var lists = 0; all.isNotEmpty && lists < 3; lists++) {
      final from = all.first;
      final here = all
          .where((p) => LocationList.inRange(from.latE7, from.lonE7, p))
          .take(LocationList.maxPeople)
          .toList();
      all.removeWhere(here.contains);
      final sent = await _sendList(
        conv!,
        route,
        LocationList(
          writer: me,
          sentAt: _nowS(),
          latE7: from.latE7,
          lonE7: from.lonE7,
          people: here,
        ),
      );
      if (!sent) return; // the next position plans another
      _listSentAt[room] = now;
      for (final p in here) {
        _noteListed(room, p.user, GeoPoint.fromE7(p.latE7, p.lonE7));
      }
    }
  }

  Future<bool> _sendList(Conversation room, _Route r, LocationList list) async {
    final plain = list.encode();
    final nonce = _randomBytes(nonceLength);
    final msgId = randomId();
    final ad = Frame(
      type: FrameType.locList,
      ttl: 0,
      src: r.nodeId,
      dst: broadcastId,
      msgId: msgId,
      payload: Uint8List(2 + nonceLength + plain.length + macTagLength),
    ).associatedData();
    final ct = await cipher.seal(room.id, plain, nonce: nonce, ad: ad);
    return r.link.submit(
      BleSend(
        type: FrameType.locList,
        dst: broadcastId,
        ttl: _listHops,
        msgId: msgId,
        // Laid out like a room message.
        payload: RoomMsgPayload(
          roomTag: room.roomTag!,
          nonce: nonce,
          ciphertext: ct,
        ).encode(),
      ),
    );
  }

  void _noteListed(String room, int userId, GeoPoint p) =>
      (_listed[room] ??= {})[userId] = (p, link.now());

  /// Relays each board heard lately needed to reach us, so that a list goes no
  /// further than it has to.
  final Map<int, (int, DateTime)> _hopsFrom = {};

  void _noteHops(Frame f) =>
      _hopsFrom[f.src] = ((ttl - f.ttl).clamp(0, ttl), link.now());

  int get _listHops {
    final since = link.now().subtract(ChatService.hopsWindow);
    _hopsFrom.removeWhere((_, h) => h.$2.isBefore(since));
    if (_hopsFrom.isEmpty) return ttl;
    return _hopsFrom.values.map((h) => h.$1).reduce(max);
  }

  Future<void> _onLocList(
    Frame f,
    DateTime heard, {
    required bool bridged,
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
      final list = LocationList.decode(plain);
      if (list.writer == store.me.userId ||
          store.isBlocked(list.writer) ||
          _fromOtherBoard(
            f,
            list.writer,
            viaPhones: false,
            bridged: bridged,
          )) {
        return;
      }
      // When it was written, not when it got here: neither a slow list nor a
      // recording may look newer than what we have.
      final sent = ChatService._sentAt(list.sentAt);
      final at = sent != null && sent.isBefore(heard) ? sent : heard;
      final via = store.peer(list.writer)?.displayName ?? 'someone';
      for (final e in list.people) {
        final point = GeoPoint.fromE7(e.latE7, e.lonE7);
        _noteListed(conv.id, e.user, point);
        if (e.user == store.me.userId || store.isBlocked(e.user)) continue;
        store.moveLive(
          conv.id,
          e.user,
          point,
          at.subtract(Duration(seconds: e.ageS)),
          via: via,
          now: heard,
        );
      }
      return;
    }
  }

  @override
  void _disposeLists() {
    for (final t in _listTimers.values) {
      t.cancel();
    }
  }
}
