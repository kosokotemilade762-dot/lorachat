part of '../chat_service.dart';

/// What came of changing a place: [error] says why nothing happened. Without
/// one it's on your own map, and [sent] says whether it also went out.
typedef PlaceChange = ({String? error, bool sent});

/// Marks on the map for a group (PROTOCOL.md §3.6.5, DECISIONS #122).
mixin _Places on _ChatServiceCore {
  /// Places work in groups, not in public #mesh.
  static bool _canHave(Conversation? c) =>
      c != null &&
      c.kind == ConversationKind.room &&
      c.id != ChatService.meshRoomId;

  /// The groups you can mark places for.
  @override
  List<Conversation> get placeGroups =>
      store.allConversations.where(_canHave).toList()
        ..sort((a, b) => a.title.compareTo(b.title));

  /// Marks a place for everyone in the group.
  Future<PlaceChange> markPlace(
    String conversationId,
    GeoPoint point,
    PlaceType type, {
    String name = '',
    DateTime? meetAt,
  }) async {
    final c = store.conversation(conversationId);
    if (!_canHave(c)) return _refused('Places work in groups');
    final trimmed = name.trim();
    if (utf8.encode(trimmed).length > maxPlaceNameBytes) {
      return _refused('That name is too long');
    }
    if (_isFull(c!)) {
      return _refused(_fullText(c));
    }
    return _change(
      c,
      PlaceBody(
        id: randomId(),
        by: store.me.userId,
        at: _nowS(),
        latE7: point.latE7,
        lonE7: point.lonE7,
        type: type.code,
        here: true,
        meetAt: type == PlaceType.meetUp && meetAt != null
            ? meetAt.millisecondsSinceEpoch ~/ 1000
            : 0,
        name: trimmed,
      ),
    );
  }

  /// Removes a place for everyone in the group, whoever marked it.
  Future<PlaceChange> removePlace(String conversationId, int id) =>
      _setHere(conversationId, id, false);

  /// Puts a removed place back.
  Future<PlaceChange> restorePlace(String conversationId, int id) =>
      _setHere(conversationId, id, true);

  Future<PlaceChange> _setHere(String conversationId, int id, bool here) async {
    final c = store.conversation(conversationId);
    final p = c?.places[id];
    if (p == null) return _refused('That place is gone');
    if (p.here == here) return (error: null, sent: true); // somebody was faster
    if (here && _isFull(c!)) {
      return _refused(_fullText(c));
    }
    return _change(
      c!,
      p.changed(here: here, by: store.me.userId, now: _nowS()),
    );
  }

  bool _isFull(Conversation c) =>
      c.places.values.where((p) => p.here).length >= maxPlaces;

  /// You don't see places from people you blocked, but the group has them.
  String _fullText(Conversation c) {
    final hidden = c.places.values.any((p) => p.here && store.isBlocked(p.by));
    return '${c.title} already has $maxPlaces places'
        '${hidden ? ', some from people you blocked' : ''}. '
        'Remove one first.';
  }

  PlaceChange _refused(String why) => (error: why, sent: false);

  Future<PlaceChange> _change(Conversation c, Place p) async {
    final before = c.places[p.id];
    store.applyPlace(c.id, p);
    _placeNotice(c, before, p, randomId(), link.now());
    _askLater(c.id);
    return (error: null, sent: await _sendPlace(c.id, p));
  }

  /// Sends our own change. Without a way out it waits for one.
  @override
  Future<bool> _sendPlace(String conversationId, PlaceBody p) async {
    final error = await _sendExt(
      conversationId,
      p,
      sentAt: p.at,
      sayIfRefused: true,
      onLost: () => _placeUnsent(conversationId, p.id),
    );
    if (error != null) _placeUnsent(conversationId, p.id);
    return error == null;
  }

  /// How far ahead of ours another phone's clock may be. The newest version
  /// wins, so one dated years ahead would win for years.
  static const _maxAheadS = 300;

  @override
  void _onPlace(
    Conversation conv,
    Frame f,
    InnerPlaintext inner,
    PlaceBody p,
    DateTime at,
  ) {
    if (p.at > _nowS() + _maxAheadS) return;
    final before = conv.places[p.id];
    final news = store.applyPlace(conv.id, p);
    // Not what the board kept while we were away: that says nothing about who
    // has it now.
    if (link.now().difference(at) < const Duration(seconds: 5)) {
      _placeHeard(conv, p, inner.sender);
    }
    if (!news) return;
    _askLater(conv.id);
    // A copy for somebody who missed it isn't news, unless they can still go.
    final meet = _isNewMeetUp(before, p);
    if (meet || inner.sender == p.by && inner.sentAt == p.at) {
      final line = _placeNotice(conv, before, p, f.msgId, at);
      if (meet && line != null) store.announceMeetUp(conv.id, line);
    }
  }

  /// A meet-up without a time means about now.
  static const _meetNowFor = Duration(minutes: 30);

  /// Somebody else's meet-up, new or put back, that you can still make.
  bool _isNewMeetUp(Place? before, Place p) {
    if (!p.here || p.kind != PlaceType.meetUp) return false;
    if (before != null && before.here || p.by == store.me.userId) return false;
    if (store.isBlocked(p.by)) return false;
    final now = link.now();
    return (p.meetTime ?? p.changedAt.add(_meetNowFor)).isAfter(now);
  }

  /// "Sam marked Bathroom on the map", as a small line in the chat.
  ChatMessage? _placeNotice(
    Conversation c,
    Place? before,
    Place p,
    int msgId,
    DateTime at,
  ) {
    if (!p.here && !(before?.here ?? false)) return null; // never showed it
    final mine = p.by == store.me.userId;
    final who = mine ? 'You' : store.peer(p.by)?.displayName ?? 'Someone';
    final time = p.meetText(link.now());
    final line = ChatMessage(
      msgId: msgId,
      text: !p.here
          ? '$who removed ${p.label} from the map'
          : before != null && !before.here
          ? '$who put ${p.label} back on the map'
          : p.kind == PlaceType.meetUp
          ? '$who set a meet-up'
                '${p.name.isEmpty ? '' : ': ${p.name}'}'
                '${time == null ? '' : ', $time'}'
          : '$who marked ${p.label} on the map',
      outgoing: mine,
      at: at,
      senderUserId: p.by,
      senderName: who,
      status: DeliveryStatus.delivered,
      notice: true,
    );
    store.addNotice(c.id, line);
    return line;
  }
}
