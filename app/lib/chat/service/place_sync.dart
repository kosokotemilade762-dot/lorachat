part of '../chat_service.dart';

/// Catching up on places someone missed (PROTOCOL.md §3.6.5): a phone says
/// which versions it has, and somebody sends the rest.
mixin _PlaceSync on _ChatServiceCore {
  static const _askEvery = Duration(minutes: 30);
  static const _askGap = Duration(minutes: 10);
  static const _answerEvery = Duration(seconds: 6);

  final Map<String, DateTime> _askedAt = {};

  /// Our next question per group, and when it's due.
  final Map<String, (DateTime, Timer)> _asking = {};

  /// Places somebody lacks, by group, and the timer that sends the next one.
  final Map<String, Set<int>> _answers = {};
  final Map<String, Timer> _answering = {};

  /// Changes made without a board, by group. They go out once there is a way.
  final Map<String, Set<int>> _unsent = {};

  Duration _between(int minS, int maxS) =>
      Duration(milliseconds: minS * 1000 + _rng.nextInt((maxS - minS) * 1000));

  /// Tries in a row that didn't get out, by group: questions and answers.
  static const _maxTries = 5;
  final Map<String, int> _askTries = {};
  final Map<String, int> _answerTries = {};

  /// Asks every group soon: the map was opened, or there is a link again.
  @override
  void catchUpOnPlaces() {
    _askTries.clear();
    for (final c in placeGroups) {
      _askSoon(c.id);
    }
  }

  void _askSoon(String room) => _askIn(room, _between(2, 20));

  /// While there are places, now and then: both copies of one may get lost.
  @override
  void _askLater(String room) {
    if (store.conversation(room)?.places.isEmpty ?? true) return;
    _askIn(room, _askEvery + _between(-300, 300));
  }

  /// Asks after [wait], but not within [_askGap] of the last time. An earlier
  /// plan stays.
  void _askIn(String room, Duration wait) {
    final now = link.now();
    var due = now.add(wait);
    final earliest = _askedAt[room]?.add(_askGap);
    if (earliest != null && due.isBefore(earliest)) due = earliest;
    final planned = _asking[room];
    if (planned != null && !due.isBefore(planned.$1)) return;
    planned?.$2.cancel();
    _asking[room] = (due, Timer(due.difference(now), () => _ask(room)));
  }

  /// We just asked, or heard that we're up to date.
  void _asked(String room) {
    _askedAt[room] = link.now();
    _askTries.remove(room);
    _asking.remove(room)?.$2.cancel();
    _askLater(room);
  }

  Future<void> _ask(String room) async {
    _asking.remove(room);
    final c = store.conversation(room);
    if (c == null) return;
    final error = await _sendExt(
      room,
      PlacesReqBody([for (final p in c.places.values) p.versionHash]),
      repeat: false,
      sayIfRefused: true,
    );
    // Replaced meanwhile by another room of that name: it has its own plan.
    if (!identical(store.conversation(room), c)) return;
    if (error == null) return _asked(room);
    // A new board may not have said who it is yet, or was busy. After a few
    // tries the next connection asks again.
    final tries = (_askTries[room] ?? 0) + 1;
    _askTries[room] = tries;
    if (tries < _maxTries) _askIn(room, const Duration(seconds: 30));
  }

  /// An older question may be a recording: answering takes a lot of airtime,
  /// and nobody waits for it.
  static const _reqFreshFor = Duration(minutes: 5);

  @override
  void _onPlacesReq(Conversation conv, PlacesReqBody req, int sentAt) {
    if ((_nowS() - sentAt).abs() > _reqFreshFor.inSeconds) return;
    final theirs = req.versions.toSet();
    final missing = <int>{};
    for (final p in conv.places.values) {
      if (!theirs.remove(p.versionHash)) missing.add(p.id);
    }
    if (theirs.isNotEmpty) {
      _askIn(conv.id, _between(5, 30)); // they have something we don't
    } else if (missing.isEmpty) {
      _asked(conv.id);
    }
    if (missing.isEmpty) return;
    (_answers[conv.id] ??= {}).addAll(missing);
    _answering[conv.id] ??= Timer(
      _between(1, 8),
      () => _answerNext(conv.id),
    );
  }

  Future<void> _answerNext(String room) async {
    _answering.remove(room);
    final c = store.conversation(room);
    final next = (c?.places.values.toList() ?? [])
      ..sort(newestPlaceFirst)
      ..retainWhere((p) => _answers[room]?.contains(p.id) ?? false);
    if (next.isEmpty) {
      _answers.remove(room);
      return;
    }
    // Before sending: a request heard meanwhile may add to the rest.
    final p = next.first;
    _answers[room]!.remove(p.id);
    _answering[room] = Timer(_answerEvery, () => _answerNext(room));
    final error = await _sendExt(
      room,
      p,
      repeat: false,
      sayIfRefused: true,
    );
    if (error == null) {
      _answerTries.remove(room);
      return;
    }
    final tries = (_answerTries[room] ?? 0) + 1;
    if (tries < _maxTries) {
      _answerTries[room] = tries;
      (_answers[room] ??= {}).add(p.id); // with the next one
      _answering[room] ??= Timer(_answerEvery, () => _answerNext(room));
    } else {
      _answerTries.remove(room);
      _answering.remove(room)?.cancel();
      _answers.remove(room);
    }
  }

  /// [sender] sent [p]: everyone near has that version now. If we were about to
  /// send some too, the lower user id goes on and the other waits: two phones
  /// in step would send everything twice.
  @override
  void _placeHeard(Conversation conv, PlaceBody p, int sender) {
    final ours = conv.places[p.id];
    if (ours == null || !ours.beats(p)) _answers[conv.id]?.remove(p.id);
    final running = _answering[conv.id];
    if (running == null || store.me.userId < sender) return;
    running.cancel();
    _answering[conv.id] = Timer(
      _between(13, 16),
      () => _answerNext(conv.id),
    );
  }

  @override
  void _placeUnsent(String room, int id) {
    (_unsent[room] ??= {}).add(id);
    _unsentTimer ??= Timer(_unsentEvery, _sendUnsentPlaces);
  }

  /// If a board keeps refusing, not at every sign of life from it.
  static const _unsentEvery = Duration(seconds: 30);
  DateTime? _unsentAt;
  Timer? _unsentTimer;

  /// There is a way out: our own changes that found none go now.
  @override
  void _sendUnsentPlaces() {
    _unsentTimer?.cancel();
    _unsentTimer = null;
    // Without a way out, the next sign of one calls this again.
    if (_unsent.isEmpty || _routeTo(null) == null) return;
    final now = link.now();
    final due = _unsentAt?.add(_unsentEvery);
    if (due != null && due.isAfter(now)) {
      _unsentTimer = Timer(due.difference(now), _sendUnsentPlaces);
      return;
    }
    _unsentAt = now;
    final waiting = Map.of(_unsent);
    _unsent.clear();
    waiting.forEach((room, ids) {
      for (final id in ids) {
        final p = store.conversation(room)?.places[id];
        if (p != null && p.by == store.me.userId) _sendPlace(room, p);
      }
    });
  }

  /// A group that is new here: nothing we knew about its name counts.
  @override
  void _placesJoined(String room) {
    _askedAt.remove(room);
    _asking.remove(room)?.$2.cancel();
    _answers.remove(room);
    _unsent.remove(room);
    _askSoon(room);
  }

  @override
  void _disposePlaces() {
    _unsentTimer?.cancel();
    for (final (_, t) in _asking.values) {
      t.cancel();
    }
    for (final t in _answering.values) {
      t.cancel();
    }
  }
}
