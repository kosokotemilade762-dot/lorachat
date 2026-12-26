part of '../chat_service.dart';

/// Room ACKs: who confirms a room message, and when to repeat it.
mixin _RoomConfirmations on _ChatServiceCore {
  /// ROOM_ACKers heard per acked room message, "src:msgId" -> node ids.
  final Map<String, Set<int>> _roomAckers = {};

  /// Second copy of a room location frame (DECISIONS #66): the identical
  /// bytes, so everyone who already has it drops it as a duplicate. Skipped
  /// when a newer update for the same bubble went out meanwhile.
  @override
  void _scheduleRepeat(int msgId, _Pending p) {
    final send = p.sent;
    if (send == null || _repeatFrame[p.bubbleId] != msgId) return;
    _repeatTimers.remove(p.bubbleId)?.cancel();
    _repeatTimers[p.bubbleId] = Timer(roomRepeatAfter, () {
      _repeatTimers.remove(p.bubbleId);
      if (_repeatFrame[p.bubbleId] != msgId) return;
      _repeatFrame.remove(p.bubbleId);
      final out = link.on(phones: p.phones);
      if (out?.state == LinkState.connected) out!.send(send);
    });
  }

  static String _ackKey(int src, int msgId) => '$src:$msgId';

  /// Boards (or phones) heard directly in the last 10 minutes (at least 1).
  int _directNeighbours({required bool viaPhones}) {
    final since = link.now().subtract(ChatService.directWindow);
    _directHeard.removeWhere((_, at) => at.isBefore(since));
    return max(1, _directHeard.keys.where((k) => k.$1 == viaPhones).length);
  }

  /// We showed a room text: if it came straight from the sender's board, ACK
  /// it after a random 1–3 s unless two others did first; in a crowd only
  /// some phones try (PROTOCOL.md §5.11).
  @override
  void _scheduleRoomAck(Conversation conv, Frame f, {required bool viaPhones}) {
    final key = _ackKey(f.src, f.msgId);
    if (_roomAckTimers.containsKey(key)) return;
    // Relayed: our ACK couldn't reach the sender.
    if (!_isDirect(f, viaPhones: viaPhones)) return;
    if (_rng.nextDouble() * _directNeighbours(viaPhones: viaPhones) >=
        ChatService.roomAckTarget) {
      return;
    }
    final spanMs =
        ChatService.roomAckMaxDelay.inMilliseconds -
        ChatService.roomAckMinDelay.inMilliseconds;
    final wait =
        ChatService.roomAckMinDelay +
        Duration(milliseconds: _rng.nextInt(spanMs + 1));
    _roomAckTimers[key] = Timer(wait, () async {
      _roomAckTimers.remove(key);
      if ((_roomAckers[key]?.length ?? 0) >= ChatService.roomAckEnough) return;
      // Back the way it came: the sender may not be on the other network.
      final route = _route(phones: viaPhones);
      if (route == null) return;
      final out = route.link;
      final mac = await cipher.roomAckMac(
        conv.id,
        route.nodeId,
        f.src,
        f.msgId,
      );
      if (mac == null || conv.roomTag == null) return;
      await out.send(
        BleSend(
          type: FrameType.roomAck,
          dst: broadcastId,
          ttl: 0, // one hop back to the sender's board; never relayed
          msgId: _rng.nextInt(0xFFFFFFFF) + 1,
          payload: RoomAckPayload(
            roomTag: conv.roomTag!,
            ackedSrc: f.src,
            ackedMsgId: f.msgId,
            mac: mac,
          ).encode(),
        ),
      );
    });
  }

  @override
  Future<void> _onRoomAck(Frame f, {required bool viaPhones}) async {
    if (f.ttl != 0) return; // they only ever go one hop
    final a = RoomAckPayload.decode(f.payload);
    for (final conv in store.allConversations.toList()) {
      if (conv.kind != ConversationKind.room || conv.roomTag != a.roomTag) {
        continue;
      }
      final expected = await cipher.roomAckMac(
        conv.id,
        f.src,
        a.ackedSrc,
        a.ackedMsgId,
      );
      if (expected == null || !ChatService._equal(expected, a.mac)) continue;
      final key = _ackKey(a.ackedSrc, a.ackedMsgId);
      final ackers = _roomAckers.putIfAbsent(key, () => <int>{})..add(f.src);
      if (_roomAckers.length > 512) _roomAckers.remove(_roomAckers.keys.first);
      if (a.ackedSrc == _route(phones: viaPhones)?.nodeId) {
        final p = _pending[a.ackedMsgId];
        // A phone nearby has the copy; LoRa still has to reach the others.
        if (p != null && p.viaPhones == viaPhones) {
          p.cancelTimers();
          _pending.remove(a.ackedMsgId);
        }
        final bubble = p?.bubbleId ?? a.ackedMsgId;
        final other = _route(phones: !viaPhones)?.nodeId;
        final there = other == null
            ? 0
            : _roomAckers[_ackKey(other, a.ackedMsgId)]?.length ?? 0;
        store.setStatus(bubble, DeliveryStatus.delivered);
        store.setHeardBy(bubble, max(ackers.length, there));
      }
      return;
    }
  }
}
