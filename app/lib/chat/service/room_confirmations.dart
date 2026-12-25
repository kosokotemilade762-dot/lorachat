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
      if (link.state != LinkState.connected) return;
      if (link.isPhones != p.phones) return;
      link.send(send);
    });
  }

  static String _ackKey(int src, int msgId) => '$src:$msgId';

  /// Boards heard directly in the last 10 minutes (at least 1).
  int _directNeighbours() {
    final since = link.now().subtract(ChatService.directWindow);
    _directHeard.removeWhere((_, at) => at.isBefore(since));
    return _directHeard.isEmpty ? 1 : _directHeard.length;
  }

  /// We showed a room text: if it came straight from the sender's board, ACK
  /// it after a random 1–3 s unless two others did first; in a crowd only
  /// some phones try (PROTOCOL.md §5.11).
  @override
  void _scheduleRoomAck(Conversation conv, Frame f, {required bool viaPhones}) {
    final key = _ackKey(f.src, f.msgId);
    if (_roomAckTimers.containsKey(key)) return;
    if (f.ttl < ttl) return; // relayed: our ACK couldn't reach the sender
    if (_rng.nextDouble() * _directNeighbours() >= ChatService.roomAckTarget) {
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
      if (link.state != LinkState.connected) return;
      final mac = await cipher.roomAckMac(conv.id, f.src, f.msgId);
      if (mac == null || conv.roomTag == null) return;
      if (link.isPhones != viaPhones) return; // the sender isn't there
      await link.send(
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
  Future<void> _onRoomAck(Frame f) async {
    final a = RoomAckPayload.decode(f.payload);
    for (final conv in store.allConversations.toList()) {
      if (conv.kind != ConversationKind.room || conv.roomTag != a.roomTag) {
        continue;
      }
      final expected = await cipher.roomAckMac(
        conv.id,
        a.ackedSrc,
        a.ackedMsgId,
      );
      if (expected == null || !ChatService._equal(expected, a.mac)) continue;
      final key = _ackKey(a.ackedSrc, a.ackedMsgId);
      final ackers = _roomAckers.putIfAbsent(key, () => <int>{})..add(f.src);
      if (_roomAckers.length > 512) _roomAckers.remove(_roomAckers.keys.first);
      if (a.ackedSrc == link.nodeInfo?.nodeId) {
        final p = _pending.remove(a.ackedMsgId);
        p?.cancelTimers();
        final bubble = p?.bubbleId ?? a.ackedMsgId;
        store.setStatus(bubble, DeliveryStatus.delivered);
        store.setHeardBy(bubble, ackers.length);
      }
      return;
    }
  }
}
