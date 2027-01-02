part of '../chat_service.dart';

/// Where a group stands with missed messages, for the line in its chat.
enum CatchUp {
  /// Nobody was heard for a while: there may be some.
  mayMiss,
  asking,

  /// Asked, and nobody in range had more.
  nothing,
}

/// "Get the last 5" over LoRa (PROTOCOL.md §3.6.6): only on a tap, because
/// everyone shares the channel.
mixin _HistoryLora on _ChatServiceCore {
  static const askGap = Duration(minutes: 10);
  static const awayFor = Duration(minutes: 10);
  static const _answers = 5;
  static const _answerEvery = Duration(seconds: 6);

  /// Longer than the longest pause between two answers.
  static const _answersOver = Duration(seconds: 20);
  static const _answersPerHour = 20;

  /// The first answer takes at most 8 s, plus the way there and back.
  static const _waitFor = Duration(seconds: 30);
  static const _reqFreshFor = Duration(minutes: 5);

  /// Rooms with something to say; the rest is quiet.
  final ValueNotifier<Map<String, CatchUp>> catchUp = ValueNotifier(const {});

  void _say(String room, CatchUp? c) => catchUp.value = {
    for (final e in catchUp.value.entries)
      if (e.key != room) e.key: e.value,
    room: ?c,
  };

  /// The user closed the line.
  void closeCatchUp(String room) => _say(room, null);

  // ------------------------------------------------------------ being away

  DateTime? _heardAt;
  DateTime? _heardSavedAt;

  /// Somebody was heard. After a long silence we may have missed something.
  @override
  void _heardSomebody() {
    if (link.isDemo) return;
    final now = link.now();
    final last = _heardAt ?? store.heardAt;
    _heardAt = now;
    if (last != null && now.difference(last) >= awayFor) {
      for (final c in placeGroups) {
        if (c.timer == DisappearTimer.off &&
            catchUp.value[c.id] != CatchUp.asking) {
          _say(c.id, CatchUp.mayMiss);
        }
      }
    }
    final saved = _heardSavedAt;
    if (saved == null || now.difference(saved) >= const Duration(minutes: 2)) {
      _heardSavedAt = now;
      store.saveHeardAt(now);
    }
  }

  // ---------------------------------------------------------------- asking

  final Map<String, DateTime> _histAskedAt = {};
  final Map<String, Timer> _histWait = {};

  /// Asks the group for the newest messages we don't have. Returns why not, or
  /// null.
  Future<String?> getLastMissed(String room) async {
    final c = store.conversation(room);
    if (c == null || !placeGroups.contains(c)) return 'Only in groups';
    if (c.timer != DisappearTimer.off) {
      return "Doesn't work in a chat with disappearing messages";
    }
    final now = link.now();
    final last = _histAskedAt[room];
    if (last != null && now.difference(last) < askGap) {
      final wait = askGap - now.difference(last);
      return 'You can ask again in ${wait.inMinutes + 1} min';
    }
    final have = <(DateTime, int)>[
      for (final k in store.recentOf(room, now)) (k.heardAt, k.code),
      // What others passed on to us isn't kept for passing on.
      for (final m in c.messages)
        if (m.copied && now.difference(m.at) <= historyFor)
          (m.at, messageCode(m.msgId)),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final newest = have.skip(max(0, have.length - maxHistReqCodes)).toList();
    _histAskedAt[room] = now;
    _say(room, CatchUp.asking);
    var lost = false;
    void again() {
      lost = true;
      _histWait.remove(room)?.cancel();
      _histAskedAt.remove(room);
      _say(room, CatchUp.mayMiss);
    }

    final error = await _sendExt(
      onLost: again, // the board took it, but couldn't send it
      room,
      HistReqBody(
        [for (final (_, code) in newest) code],
        oldestS: newest.length == have.length
            ? 0
            : now.difference(newest.first.$1).inSeconds,
      ),
      repeat: false,
      sayIfRefused: true,
    );
    if (error != null) {
      again();
      return error;
    }
    if (lost) return null; // the board already said it couldn't
    _histWait[room]?.cancel();
    _histWait[room] = Timer(_waitFor, () {
      _histWait.remove(room);
      _say(room, CatchUp.nothing);
    });
    return null;
  }

  /// [sender] passed on what [b] says. Less certain than an original: they
  /// sealed it, not its author.
  @override
  void _onHistMsg(Conversation conv, HistMsgBody b, int sender) {
    _heardAnswer(conv.id, b.msgId, sender);
    final sent = ChatService._sentAt(b.sentAt);
    final now = link.now();
    if (b.fromUser == store.me.userId ||
        sent == null ||
        sent.isBefore(now.subtract(historyFor)) ||
        sent.isAfter(now.add(const Duration(minutes: 5))) ||
        conv.timer != DisappearTimer.off ||
        store.isBlocked(b.fromUser)) {
      return;
    }
    final waiting = _histWait.remove(conv.id);
    waiting?.cancel();
    // Also when it is later than we waited.
    if (waiting != null || catchUp.value[conv.id] == CatchUp.nothing) {
      _say(conv.id, null);
    }
    if (_haveRoom(conv, b.fromUser, b.msgId) ||
        store.recentOf(conv.id, now).any((k) => k.msgId == b.msgId)) {
      return;
    }
    store.addMessage(
      conv.id,
      ChatMessage(
        msgId: b.msgId,
        text: b.text,
        outgoing: false,
        at: sent.isAfter(now) ? now : sent,
        senderUserId: b.fromUser,
        senderName:
            store.peer(b.fromUser)?.displayName ??
            'Unknown ${b.fromUser.toRadixString(16).padLeft(8, '0')}',
        status: DeliveryStatus.delivered,
        sentAt: sent,
        missedFrom: store.peer(sender)?.displayName ?? 'someone',
        copied: true,
      ),
    );
    _countMissed(conv, quiet: _answersOver);
  }

  // ------------------------------------------------------------- answering

  /// msg_ids to pass on, by group.
  final Map<String, List<int>> _histGive = {};
  final Map<String, Timer> _histGiving = {};
  final Map<(String, int), DateTime> _histReqBy = {};
  final Map<String, List<DateTime>> _histGiven = {};

  @override
  void _onHistReq(Conversation conv, HistReqBody req, int sender, int sentAt) {
    // An older one may be a recording, sent to fill the channel.
    if ((_nowS() - sentAt).abs() > _reqFreshFor.inSeconds) return;
    final now = link.now();
    final last = _histReqBy[(conv.id, sender)];
    if (last != null && now.difference(last) < askGap) return;
    _histReqBy[(conv.id, sender)] = now;
    final theirs = req.codes.toSet();
    final missing = [
      for (final k in store.recentOf(conv.id, now))
        if (!theirs.contains(k.code) &&
            (req.oldestS == 0 ||
                now.difference(k.heardAt).inSeconds <= req.oldestS))
          if (_passable(conv, k) case final m?)
            if (m.senderUserId != sender) k.msgId,
    ];
    final give = _histGive[conv.id] ??= [];
    for (final id in missing.skip(max(0, missing.length - _answers))) {
      if (!give.contains(id)) give.add(id);
    }
    if (give.isEmpty) return;
    _histGiving[conv.id] ??= Timer(
      Duration(milliseconds: 1000 + _rng.nextInt(7000)),
      () => _giveNext(conv.id),
    );
  }

  bool get _sosRunning =>
      store.activeSos.isNotEmpty ||
      store.unfinishedOwnSos != null ||
      store.unfinishedGroupSos != null;

  /// The text behind [k], if it is one and may be passed on.
  ChatMessage? _passable(Conversation conv, KeptFrame k) {
    if (!k.canPassOn) return null;
    final m = conv.messages.where((m) => m.msgId == k.msgId).firstOrNull;
    return m == null || m.poll != null || m.notice || m.text.isEmpty ? null : m;
  }

  Future<void> _giveNext(String room) async {
    _histGiving.remove(room);
    final conv = store.conversation(room);
    final give = _histGive[room];
    if (conv == null || give == null || give.isEmpty) return;
    final now = link.now();
    final given = _histGiven[room] ??= [];
    given.removeWhere((t) => now.difference(t) >= const Duration(hours: 1));
    // Somebody needs help: the channel is theirs.
    if (given.length >= _answersPerHour || _sosRunning) {
      give.clear();
      return;
    }
    _histGiving[room] = Timer(_answerEvery, () => _giveNext(room));
    // Our own messages haven't left yet: they go first.
    if (_pending.values.any((p) => p.ackTimer == null)) return;
    // Our own first, then any: two phones that start at the same moment then
    // rarely send the same one. The chat puts them in order.
    final own = give.indexWhere(
      (id) => conv.messages.any((m) => m.outgoing && m.msgId == id),
    );
    final id = give.removeAt(own >= 0 ? own : _rng.nextInt(give.length));
    final k = store
        .recentOf(room, now)
        .where((k) => k.msgId == id)
        .firstOrNull;
    final m = k == null ? null : _passable(conv, k);
    if (m == null) return; // deleted meanwhile
    given.add(now);
    await _sendExt(
      room,
      HistMsgBody(
        fromUser: m.senderUserId,
        msgId: id,
        sentAt: (m.sentAt ?? m.at).millisecondsSinceEpoch ~/ 1000,
        text: _short(m.text),
      ),
      repeat: false,
    );
  }

  /// [text] in at most [maxHistTextBytes], cut between characters.
  static String _short(String text) {
    if (utf8.encode(text).length <= maxHistTextBytes) return text;
    final out = StringBuffer();
    var n = 3; // the "…"
    for (final r in text.runes) {
      final c = String.fromCharCode(r);
      n += utf8.encode(c).length;
      if (n > maxHistTextBytes) break;
      out.write(c);
    }
    return '$out…';
  }

  /// [sender] passed it on: we needn't. The lower user id does the rest, or
  /// two phones in step would send everything twice.
  void _heardAnswer(String room, int msgId, int sender) {
    _histGive[room]?.remove(msgId);
    final running = _histGiving[room];
    if (running == null || store.me.userId < sender) return;
    running.cancel();
    _histGiving[room] = Timer(
      Duration(milliseconds: 13000 + _rng.nextInt(3000)),
      () => _giveNext(room),
    );
  }

  @override
  void _disposeHistoryLora() {
    for (final t in [..._histWait.values, ..._histGiving.values]) {
      t.cancel();
    }
    catchUp.dispose();
  }
}
