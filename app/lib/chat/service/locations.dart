part of '../chat_service.dart';

/// Pins, live positions, SOS and who has seen it.
mixin _Locations on _ChatServiceCore {
  /// bubble msg_id -> msg_id of its newest frame (live shares and SOS).
  final Map<int, int> _latestFrame = {};

  /// Shares a one-off pin of [fix] (PROTOCOL.md §3.6.2). Returns null on
  /// success or a user-facing reason.
  @override
  Future<String?> sendPin(
    String conversationId,
    GeoFix fix, {
    bool approximate = false,
  }) async {
    final (conv, peer, route, error) = _ready(conversationId);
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
      route!,
      _locationInner(now, fix, LocationMode.pin, 0),
      repeat: true,
    );
    return null;
  }

  /// Running shares: what last went out over LoRa, and when.
  final Map<int, (GeoPoint, DateTime)> _wentFar = {};

  /// Starts a live share ([bubbleId] null: adds a bubble) or sends the next
  /// update of one. Returns the bubble's msg_id, or a user-facing error.
  /// [phonesOnly]: an extra update of [bubbleId], just for phones nearby.
  /// Otherwise it only uses LoRa when it helps: after moving 25 m, or after
  /// 5 minutes, or with [always].
  Future<(int?, String?)> sendLive(
    String conversationId,
    GeoFix fix, {
    required DateTime until,
    int? bubbleId,
    bool approximate = false,
    bool untilStopped = false,
    bool phonesOnly = false,
    bool always = false,
  }) async {
    final (conv, peer, route, error) = _ready(conversationId);
    if (error != null) return (null, error);
    if (route!.net) return (null, ChatService.needsRadio);
    final near = phonesOnly ? _route(phones: true) : null;
    if (phonesOnly &&
        (near == null || peer != null && !near.link.reaches(peer.userId))) {
      return (null, 'Not near a phone that can get it');
    }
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
      _wentFar[id] = (fix.point, now);
      await _queue(id, conv!, peer, route, inner, repeat: true);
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
    if (near != null) {
      final id = randomId();
      near.link.stayNearby(id);
      final ok = await _sendOnce(near, conv!, peer, id, inner, ttl);
      return (bubbleId, ok ? null : ChatService.notHandedToPhone);
    }
    final last = _wentFar[bubbleId];
    final lately =
        !always &&
        last != null &&
        now.difference(last.$2) < ChatService.farAnyway;
    if (lately && !route.phones) {
      if (peer == null && _listsOthers(conversationId)) {
        _planList(conversationId); // in there, with the people we help
        return (bubbleId, null);
      }
      final moved = Geo.distanceM(last.$1, fix.point) >= ChatService.farMovedM;
      if (!moved || route.toGuest) return (bubbleId, null);
    }
    // In Bluetooth mode somebody else's board has to do the work.
    final nearbyOnly = lately && route.phones;
    if (!nearbyOnly) _wentFar[bubbleId] = (fix.point, now);
    await _queueUpdate(
      bubbleId,
      conv!,
      peer,
      route,
      inner,
      repeat: true,
      nearbyOnly: nearbyOnly,
    );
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
    final (conv, peer, route, error) = _ready(conversationId);
    if (error != null) return error;
    if (route!.net) {
      _dropRepeat(bubbleId); // it must not say "live" later
      return ChatService.needsRadio;
    }
    final fix = GeoFix(
      last.point!,
      accuracyM: last.accuracyM.toDouble(),
      at: now,
    );
    await _queueUpdate(
      bubbleId,
      conv!,
      peer,
      route,
      _locationInner(now, fix, LocationMode.liveEnd, 0),
      repeat: true,
    );
    _latestFrame.remove(bubbleId);
    _wentFar.remove(bubbleId);
    return null;
  }

  /// Sends (or repeats, with [bubbleId]) an SOS in #mesh with TTL 7, or a
  /// cancel when [active] is false. [fix] may be null before the first GPS
  /// fix. Returns the bubble's msg_id, or a user-facing error. The bubble is
  /// created even when the board isn't connected, so the screen shows it.
  ///
  /// It goes over LoRa and to phones nearby, or whichever of them is there;
  /// with [phonesOnly] it's an extra update just for phones. [onResult] says
  /// how far it got on each (over LoRa, "sent" is the board's TX_DONE).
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
    bool phonesOnly = false,
    SendResult? onResult,
  }) async {
    final room = groupId ?? ChatService.meshRoomId;
    note = _fitNote(note); // the signature takes the rest of the packet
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
    final (conv, _, route, error) = _ready(room, sos: true);
    if (error != null) return (id, error);
    final body = SosBody(
      latE7: fix?.point.latE7,
      lonE7: fix?.point.lonE7,
      accuracy: fix?.accuracyByte ?? 0,
      active: active,
    );
    final sentAt = now.millisecondsSinceEpoch ~/ 1000;
    final (type, plain) = SosType.parse(note);
    final plainText = groupId == null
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
    final inner = await _signSos(conv!, plainText);
    if (phonesOnly) {
      final near = _route(phones: true);
      if (near == null) return (id, 'No phones nearby');
      final frameId = randomId();
      near.link.stayNearby(frameId);
      final ok = await _sendOnce(
        near,
        conv,
        null,
        frameId,
        inner,
        ChatService.sosTtl,
      );
      onResult?.call(
        ok ? SendStep.sent : SendStep.failed,
        phones: near.link.tookIt(frameId),
      );
      return (id, ok ? null : ChatService.notHandedToPhone);
    }
    // Right after it, so whoever doesn't know us yet can check it is ours.
    if (bubbleId == null || !active) scheduleMicrotask(announceNow);
    if (bubbleId == null) {
      _latestFrame[id] = id;
      return (
        id,
        await _queue(
          id,
          conv,
          null,
          route!,
          inner,
          ttl: ChatService.sosTtl,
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
          conv,
          null,
          route!,
          inner,
          ttl: ChatService.sosTtl,
          onResult: onResult,
        ),
      );
    }
  }

  /// When the board heard it, or when it was sent if that is much earlier: a
  /// recording mustn't look like where they are now.
  static DateTime _positionTime(InnerPlaintext inner, DateTime at) {
    final sent = ChatService._sentAt(inner.sentAt);
    return sent != null && at.difference(sent) > ChatMessage.delayedAfter
        ? sent
        : at;
  }

  Future<Uint8List> _signSos(Conversation room, Uint8List plain) async {
    final roomKey = keys.room(room.title);
    if (roomKey == null) return plain; // left meanwhile: sending fails anyway
    final part = InnerPlaintext.signedPart(MeshCrypto.sha256(roomKey), plain);
    return InnerPlaintext.withSignature(plain, await keys.identity.sign(part));
  }

  static String _fitNote(String note) {
    var n = note;
    while (utf8.encode(n).length > maxSignedSosNoteBytes) {
      n = String.fromCharCodes(n.runes.take(n.runes.length - 1));
    }
    return n;
  }

  /// The frame before is out of date: no more tries and no second copy.
  void _dropRepeat(int bubbleId) {
    final prev = _latestFrame[bubbleId];
    if (prev != null) _pending.remove(prev)?.cancelTimers();
    _repeatTimers.remove(bubbleId)?.cancel();
  }

  /// Sends a new frame for an existing bubble. A DM update makes the
  /// previous frame obsolete, so its retries stop (PROTOCOL.md §3.6.2).
  Future<String?> _queueUpdate(
    int bubbleId,
    Conversation conv,
    Peer? peer,
    _Route route,
    Uint8List inner, {
    int? ttl,
    bool repeat = false,
    bool nearbyOnly = false,
    SendResult? onResult,
  }) async {
    _dropRepeat(bubbleId);
    final frameId = _rng.nextInt(0xFFFFFFFF) + 1;
    _latestFrame[bubbleId] = frameId;
    if (nearbyOnly) route.link.stayNearby(frameId);
    return _queue(
      frameId,
      conv,
      peer,
      route,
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

  /// "I see it" on a private SOS: tell its sender after a random 1–8 s, so
  /// a whole group doesn't answer at once.
  @override
  void _tellSosSeen(ChatEvent e) {
    final m = e.message;
    final id = m?.location?.sosId;
    if (m == null || id == null) return;
    late final Timer t;
    t = Timer(Duration(milliseconds: 1000 + _rng.nextInt(7000)), () {
      _seenTimers.remove(t);
      _sendSeen(
        e.conversationId,
        SosSeenBody(toUser: m.senderUserId, sosId: id),
      );
    });
    _seenTimers.add(t);
  }

  Future<void> _sendSeen(String conversationId, SosSeenBody body) async {
    if (store.conversation(conversationId) == null) return;
    if (await _sendExt(conversationId, body, sos: true) != null) {
      _seenLater.add((conversationId, body));
    }
  }

  @override
  void _sendSeenLater() {
    final later = _seenLater.toList();
    _seenLater.clear();
    for (final (room, body) in later) {
      _sendSeen(room, body);
    }
  }

  @override
  ChatMessage _incomingLocation(
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at,
  ) {
    final now = _positionTime(inner, at);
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

  /// A private SOS (PROTOCOL.md §3.6.3).
  @override
  ChatMessage _incomingGroupSos(
    Frame f,
    InnerPlaintext inner,
    int? rssi,
    DateTime at,
  ) {
    final ext = inner.ext! as GroupSosBody;
    final base = _incoming(f, inner, rssi, at);
    return ChatMessage(
      msgId: f.msgId,
      text: SharedLocation.previewText(LocationKind.sos),
      outgoing: false,
      at: at,
      senderUserId: inner.sender,
      senderName: base.senderName,
      status: DeliveryStatus.delivered,
      rssi: rssi,
      sentAt: base.sentAt,
      location: SharedLocation(
        kind: LocationKind.sos,
        updatedAt: _positionTime(inner, at),
        point: ext.sos.hasPosition
            ? GeoPoint.fromE7(ext.sos.latE7!, ext.sos.lonE7!)
            : null,
        accuracyM: ext.sos.accuracy,
        rssi: rssi,
        ended: !ext.sos.active,
        note: SosType.tag(SosType.of(ext.type), ext.note),
        sosId: ext.sosId,
      ),
    );
  }
}
