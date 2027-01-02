part of '../chat_store.dart';

/// Pins, live positions and SOS alerts.
mixin _StoredLocations on _ChatStoreCore {
  /// The newest message in [conversationId] from [senderUserId] carrying a
  /// location of [kind]. An SOS signed with a second key ([disputed]) and a
  /// confirmed one never touch each other.
  ChatMessage? _latestLocation(
    String conversationId,
    int senderUserId,
    LocationKind kind, {
    bool disputed = false,
    List<int>? signedBy,
  }) {
    final other = disputed ? SosProof.confirmed : SosProof.disputed;
    final c = _conversations[conversationId];
    if (c == null) return null;
    if (disputed) {
      // An unsigned one that came later must not keep it from being ended.
      for (final m in c.messages.reversed) {
        final l = m.location;
        if (m.senderUserId == senderUserId &&
            l?.kind == kind &&
            l!.proof == SosProof.disputed &&
            listEquals(l.signedBy, signedBy) &&
            !l.ended) {
          return m;
        }
      }
    }
    for (final m in c.messages.reversed) {
      if (m.senderUserId != senderUserId || m.location?.kind != kind) continue;
      if (kind != LocationKind.sos) return m;
      final l = m.location!;
      // Nor do two that other keys signed.
      if (disputed &&
          l.proof == SosProof.disputed &&
          !listEquals(l.signedBy, signedBy)) {
        continue;
      }
      if (l.proof != other) return m;
    }
    return null;
  }

  /// Whether something sent at [sent] (their clock) and heard at [heard] is
  /// news, and remembers it. An older one than the last is late, or was
  /// recorded and sent again. Unless the last one came from the future: then
  /// their clock was wrong and may have been put right, so an end counts, and
  /// so does an update from about now. An end without a time counts, or their
  /// alarm would never stop; not if [signed], because those are signed and an old
  /// one could be sent again. One from the very second of the last is a copy:
  /// if that one is [over], it must not start again.
  bool _isNews(
    String key,
    DateTime? sent,
    DateTime heard, {
    required bool end,
    required bool signed,
    required bool over,
  }) {
    final last = _sentMarks[key];
    if (sent == null) return last == null || end && !signed;
    final at = sent.millisecondsSinceEpoch ~/ 1000;
    if (at == last) return end || !over;
    if (last != null && at < last) {
      final now = heard.millisecondsSinceEpoch ~/ 1000;
      if (last <= now) return false;
      if (end) return true;
      if (at > now + 5) return false;
    }
    _sentMarks.remove(key); // the newest go last
    _sentMarks[key] = at;
    if (last == null) _limitMarks(key);
    final v = _sentMarks.entries.map((e) => '${e.key}=${e.value}').join('\n');
    _persist(() => repo.setSetting(_ChatStoreCore._kSentMarks, v));
    return true;
  }

  /// Makes room after [added], among the marks of the same chat and kind of
  /// proof: made-up people in #mesh can't push out anybody's confirmed mark, nor
  /// one of another chat. Contacts' go last.
  void _limitMarks(String added) {
    (String, String) groupOf(String key) => (
      key.substring(0, key.lastIndexOf('|', key.lastIndexOf('|') - 1)),
      key.endsWith('+') || key.endsWith('~') ? key[key.length - 1] : '',
    );
    final group = groupOf(added);
    final same = _sentMarks.keys.where((k) => groupOf(k) == group).toList();
    final most = group.$2.isEmpty
        ? _ChatStoreCore._maxSentMarks
        : _ChatStoreCore._maxSureMarks;
    if (same.length <= most) return;
    bool stranger(String key) {
      final [..., user, _] = key.split('|');
      final p = _peers[int.parse(user)];
      return p == null || !isContact(p);
    }

    final old = same.where((k) => k != added);
    _sentMarks.remove(old.firstWhere(stranger, orElse: () => old.first));
  }

  /// The second in which something ended, by mark: a copy of its start from
  /// that same second is no news, whatever else is running by now.
  final Map<String, (int, int?)> _endedIn = {};

  /// An incoming location or SOS (PROTOCOL.md §3.6.2). Pins add a bubble.
  /// Live updates and SOS repeats update the sender's running bubble in place;
  /// one that starts something new adds a bubble. An end/cancel without a
  /// running bubble is ignored. [m.location] must be set.
  void applyIncomingLocation(String conversationId, ChatMessage m) {
    final loc = m.location!;
    if (loc.kind == LocationKind.pin) {
      addMessage(conversationId, m);
      return;
    }
    final sure = loc.proof == SosProof.confirmed;
    final disputed = loc.proof == SosProof.disputed;
    final signed = sure || disputed;
    final running = _latestLocation(
      conversationId,
      m.senderUserId,
      loc.kind,
      disputed: disputed,
      signedBy: loc.signedBy,
    );
    if (loc.kind == LocationKind.sos &&
        running != null &&
        !running.location!.ended &&
        running.location!.proof == SosProof.confirmed &&
        !sure) {
      return; // can't change an SOS we know is really theirs
    }
    // Signed ones count apart, so a forged date can't shut out real ones.
    final by = sure
        ? '+'
        : disputed
        ? '${base64Encode(loc.signedBy ?? const []).replaceAll('=', '')}~'
        : '';
    final key = '$conversationId|${m.senderUserId}|${loc.kind.name}$by';
    final second = (m.sentAt?.millisecondsSinceEpoch ?? 0) ~/ 1000;
    // An end from before this one began was for the one before it.
    final began = running?.sentAt;
    final endsThis =
        loc.ended &&
        (began == null || !(m.sentAt?.isBefore(began) ?? false));
    if (!_isNews(
      key,
      m.sentAt,
      m.at,
      end: endsThis,
      signed: signed,
      // A private SOS with another id is a new one, not a copy.
      over:
          _endedIn[key] == (second, loc.sosId) ||
          running == null ||
          running.location!.ended && running.location!.sosId == loc.sosId,
    )) {
      return;
    }
    if (loc.ended) {
      _endedIn[key] = (second, loc.sosId);
      if (_endedIn.length > 256) _endedIn.remove(_endedIn.keys.first);
    }
    if (loc.kind == LocationKind.sos &&
        running != null &&
        !running.location!.ended) {
      final r = running.location!;
      if (loc.ended && !sure && r.proof == SosProof.unknown) {
        // Their SOS was signed, so "I'm safe" has to be provably theirs.
        r.safeClaimed = true;
        _persist(() => repo.upsertMessage(conversationId, running));
        notifyListeners();
        return;
      }
      if (signed &&
          !loc.ended &&
          r.proof != loc.proof &&
          isSosAcknowledged(running.msgId)) {
        // You put away one that could have been anybody's. This is really
        // them, so it alarms again.
        r.ended = true;
        _persist(() => repo.upsertMessage(conversationId, running));
      }
    }
    final id = loc.sosId;
    if (id != null && loc.ended && running?.location!.sosId != id) {
      return; // a late cancel of an older SOS: the running one stays on
    }
    if (id != null && running?.location!.sosId == id) {
      // A late copy of one that's over.
      if (running!.location!.ended && running.location!.proof == loc.proof) {
        return;
      }
    } else if (id != null && running != null && !running.location!.ended) {
      // Its cancel never arrived; this is a new private SOS.
      running.location!.ended = true;
      _persist(() => repo.upsertMessage(conversationId, running));
    }
    if (running != null && !running.location!.ended) {
      final r = running.location!;
      if (loc.kind == LocationKind.live &&
          !(r.liveUntil?.isAfter(loc.updatedAt) ?? false) &&
          !loc.ended) {
        // That share ran out without an end message: this is a new one.
      } else {
        // A slow one: a location list has a newer position already.
        final late =
            loc.kind == LocationKind.live &&
            !loc.ended &&
            loc.updatedAt.isBefore(r.updatedAt);
        final moves = loc.point != null && !late;
        r
          ..point = moves ? loc.point : r.point
          ..accuracyM = moves ? loc.accuracyM : r.accuracyM
          ..ended = loc.ended
          ..liveUntil = loc.liveUntil ?? r.liveUntil
          ..untilStopped = loc.kind == LocationKind.live
              ? loc.untilStopped
              : r.untilStopped
          ..updatedAt = late ? r.updatedAt : loc.updatedAt
          ..proof = loc.proof
          ..signedBy = loc.signedBy
          ..safeClaimed = false
          ..note = loc.kind == LocationKind.sos ? loc.note : r.note
          ..sosId = loc.sosId ?? r.sosId
          ..via = late ? r.via : null
          ..rssi = loc.rssi ?? r.rssi;
        _persist(() => repo.upsertMessage(conversationId, running));
        notifyListeners();
        return;
      }
    }
    if (loc.ended) return;
    addMessage(
      conversationId,
      m,
      event: loc.kind == LocationKind.sos
          ? ChatEventKind.sos
          : ChatEventKind.incoming,
    );
  }

  /// The live share [userId] has running in [conversationId], if any.
  SharedLocation? liveShare(String conversationId, int userId, DateTime now) {
    final l = _latestLocation(
      conversationId,
      userId,
      LocationKind.live,
    )?.location;
    return l != null && l.isActive(now) ? l : null;
  }

  /// A position from a location list, written by [via]. It only moves a share
  /// that is running, and only forward in time: it can't start or end one, and
  /// an SOS is never touched (PROTOCOL.md §3.11).
  void moveLive(
    String conversationId,
    int userId,
    GeoPoint point,
    DateTime at, {
    required String via,
    DateTime? now,
  }) {
    final m = _latestLocation(conversationId, userId, LocationKind.live);
    final l = m?.location;
    if (m == null || m.outgoing || l == null) return;
    if (!l.isActive(now ?? at) || !at.isAfter(l.updatedAt)) return;
    l
      ..point = point
      ..updatedAt = at
      ..via = via
      ..rssi = null;
    if (l.untilStopped) l.liveUntil = at.add(SharedLocation.untilStoppedStale);
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
  }

  /// Updates one of your own location bubbles (live share / SOS) in place.
  void updateLocation(
    String conversationId,
    int msgId,
    void Function(SharedLocation l) change,
  ) {
    final m = findMessage(conversationId, msgId);
    final l = m?.location;
    if (m == null || l == null) return;
    change(l);
    _persist(() => repo.upsertMessage(conversationId, m));
    notifyListeners();
  }

  /// Everyone's latest known position (newest update per person, from any
  /// conversation), excluding you. Positionless SOS are left out.
  List<PersonLocation> get peopleLocations {
    final best = <int, PersonLocation>{};
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        final l = m.location;
        if (m.outgoing || l == null || l.point == null) continue;
        if (!isVisible(m)) continue;
        final prev = best[m.senderUserId];
        if (prev != null && !l.updatedAt.isAfter(prev.location.updatedAt)) {
          continue;
        }
        best[m.senderUserId] = PersonLocation(
          userId: m.senderUserId,
          name: _peers[m.senderUserId]?.displayName ?? m.senderName,
          conversationId: c.id,
          message: m,
        );
      }
    }
    return best.values.toList()
      ..sort((a, b) => b.location.updatedAt.compareTo(a.location.updatedAt));
  }

  /// SOS from other people that haven't been cancelled, newest first.
  List<PersonLocation> get activeSos {
    final out = <PersonLocation>[];
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        final l = m.location;
        if (m.outgoing || l?.kind != LocationKind.sos || l!.ended) continue;
        if (_dismissedSos.contains(m.msgId)) continue;
        out.add(
          PersonLocation(
            userId: m.senderUserId,
            name: _peers[m.senderUserId]?.displayName ?? m.senderName,
            conversationId: c.id,
            message: m,
          ),
        );
      }
    }
    return out
      ..sort((a, b) => b.location.updatedAt.compareTo(a.location.updatedAt));
  }

  /// Latest position for one person (map / Find screen), if any.
  PersonLocation? locationOf(int userId) {
    for (final p in peopleLocations) {
      if (p.userId == userId) return p;
    }
    return null;
  }

  /// Your newest SOS bubble in #mesh if it was never cancelled (the app was
  /// closed while it was on).
  (String, ChatMessage)? get unfinishedOwnSos => _unfinishedSos(group: false);

  /// The same for a private SOS in a group chat.
  (String, ChatMessage)? get unfinishedGroupSos => _unfinishedSos(group: true);

  /// Your SOS bubbles whose "I'm safe" still has to go out.
  List<(String, ChatMessage)> get owedAllClears => [
    for (final c in _conversations.values)
      for (final m in c.messages)
        if (m.outgoing && (m.location?.safeOwed ?? false)) (c.id, m),
  ];

  (String, ChatMessage)? _unfinishedSos({required bool group}) {
    for (final c in _conversations.values) {
      for (final m in c.messages.reversed) {
        final l = m.location;
        if (!m.outgoing || l?.kind != LocationKind.sos) continue;
        if ((l!.sosId != null) != group) continue;
        if (l.ended) break; // the newest one here is over
        return (c.id, m);
      }
    }
    return null;
  }

  /// SOS bubbles (msg ids) whose banner you closed. Repeats of the same SOS
  /// update the same bubble, so they stay hidden; the bubble stays in #mesh.
  final Set<int> _dismissedSos = {};

  /// Hides an SOS banner without waiting for the sender to cancel.
  /// Hiding it also counts as having seen it (stops the alarm).
  void dismissSos(int msgId) {
    final hid = _dismissedSos.add(msgId);
    final acked = _ack(msgId);
    if (hid || acked) notifyListeners();
  }

  static const _maxAckedSos = 50;

  /// Stops the alarm for this SOS; its banner stays so you can find them.
  void acknowledgeSos(int msgId) {
    if (_ack(msgId)) notifyListeners();
  }

  /// Tells [ChatEventKind.sosSeen] listeners about a private SOS you saw.
  void _announceSeen(int msgId) {
    for (final c in _conversations.values) {
      for (final m in c.messages.reversed) {
        if (m.msgId != msgId || m.outgoing || m.location?.sosId == null) {
          continue;
        }
        _events.add(ChatEvent(ChatEventKind.sosSeen, c.id, message: m));
        return;
      }
    }
  }

  bool isSosAcknowledged(int msgId) => _ackedSos.contains(msgId);

  bool _ack(int msgId) {
    if (!_ackedSos.add(msgId)) return false;
    _announceSeen(msgId);
    while (_ackedSos.length > _maxAckedSos) {
      _ackedSos.remove(_ackedSos.first);
    }
    final v = _ackedSos.join(',');
    _persist(() => repo.setSetting(ChatStore._kSosAcked, v));
    return true;
  }

  /// Active SOS from other people that you haven't acknowledged yet:
  /// these keep the alarm going. Newest first.
  List<PersonLocation> get unacknowledgedSos =>
      activeSos.where((p) => !_ackedSos.contains(p.message.msgId)).toList();

  /// [userId] tapped "I see it" on your private SOS [sosId].
  void addSosSeen(String conversationId, int sosId, int userId) {
    final c = _conversations[conversationId];
    if (c == null) return;
    for (final m in c.messages.reversed) {
      final l = m.location;
      if (!m.outgoing || l?.sosId != sosId) continue;
      if (!l!.seenBy.add(userId)) return;
      _persist(() => repo.upsertMessage(conversationId, m));
      notifyListeners();
      return;
    }
  }

  /// Deletes the positions in location messages last updated before
  /// [cutoff] (Settings → Location history, DECISIONS #66). The bubbles stay
  /// ("Location deleted"); running live shares and SOS are kept. Returns how
  /// many were deleted.
  int forgetLocationsBefore(DateTime cutoff, DateTime now) {
    var n = 0;
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        final l = m.location;
        if (l == null || l.removed || l.isActive(now)) continue;
        if (!l.updatedAt.isBefore(cutoff)) continue;
        l
          ..point = null
          ..accuracyM = 0
          ..removed = true;
        n++;
        _persist(() => repo.upsertMessage(c.id, m));
      }
    }
    if (n > 0) notifyListeners();
    return n;
  }
}
