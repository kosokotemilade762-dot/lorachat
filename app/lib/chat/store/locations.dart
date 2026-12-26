part of '../chat_store.dart';

/// Pins, live positions and SOS alerts.
mixin _StoredLocations on _ChatStoreCore {
  /// The newest message in [conversationId] from [senderUserId] carrying a
  /// location of [kind].
  ChatMessage? _latestLocation(
    String conversationId,
    int senderUserId,
    LocationKind kind,
  ) {
    final c = _conversations[conversationId];
    if (c == null) return null;
    for (final m in c.messages.reversed) {
      if (m.senderUserId == senderUserId && m.location?.kind == kind) return m;
    }
    return null;
  }

  /// Further back than this, their clock was changed: take it as new.
  static const _maxBehind = Duration(minutes: 10);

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
    final running = _latestLocation(conversationId, m.senderUserId, loc.kind);
    // LoRa can be slower than Bluetooth: an older update must not move the pin
    // back, or start an SOS again that is over.
    final behind = switch ((running?.location?.sentAt, m.sentAt)) {
      (final last?, final sent?) => last.difference(sent),
      _ => Duration.zero,
    };
    final id = loc.sosId;
    final late = behind > Duration.zero && behind < _maxBehind;
    // Their clock may have been set back instead. So a cancel counts unless
    // it's from before this SOS began (then it ended the one before), and so
    // does a new private SOS once the last one is over.
    final before = running?.location;
    final otherSos = id != null && before?.sosId != id;
    final began = running?.sentAt;
    final endsThis =
        loc.ended &&
        (began == null || m.sentAt == null || !m.sentAt!.isBefore(began));
    if (late && !endsThis && !(otherSos && before!.ended)) return;
    loc.sentAt = late && !otherSos ? before!.sentAt : m.sentAt;
    if (id != null && loc.ended && running?.location!.sosId != id) {
      return; // a late cancel of an older SOS: the running one stays on
    }
    if (id != null && running?.location!.sosId == id) {
      if (running!.location!.ended) return; // a late copy of one that's over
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
        r
          ..point = loc.point ?? r.point
          ..accuracyM = loc.point != null ? loc.accuracyM : r.accuracyM
          ..ended = loc.ended
          ..liveUntil = loc.liveUntil ?? r.liveUntil
          ..untilStopped = loc.kind == LocationKind.live
              ? loc.untilStopped
              : r.untilStopped
          ..updatedAt = loc.updatedAt
          ..sentAt = loc.sentAt
          ..note = loc.kind == LocationKind.sos ? loc.note : r.note
          ..sosId = loc.sosId ?? r.sosId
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
