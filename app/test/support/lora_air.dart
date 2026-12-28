// Boards in LoRa range of each other, behind the fake phones.
import 'dart:async';

import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';

import '../link/ble_node_link_test.dart' show FakeTransport;
import '../link/phone_mesh_link_test.dart' show App;

class LoraAir {
  final Map<int, FakeTransport> _boards = {};

  /// Every frame sent, by the board that sent it.
  final sent = <Frame>[];

  /// Says which frames are lost.
  bool Function(Frame f, int to) lost = (_, _) => false;

  /// Gives [app] a working board with this node id.
  void give(App app, int nodeId) {
    app.board
      ..nodeId = nodeId
      ..onAir = (s) => _send(nodeId, s);
    _boards[nodeId] = app.board;
    app.link.real.connect(
      DiscoveredBoard(id: 'b$nodeId', name: 'LoRaChat-$nodeId', rssi: -50),
    );
  }

  void _send(int from, BleSend s) {
    final f = Frame(
      type: s.type,
      ttl: s.ttl,
      src: from, // a board always writes its own id
      dst: s.dst,
      msgId: s.msgId,
      payload: s.payload,
    );
    sent.add(f);
    final raw = f.encode();
    Timer(const Duration(milliseconds: 400), () {
      for (final MapEntry(key: id, value: board) in _boards.entries) {
        if (id == from || lost(f, id)) continue;
        if (s.dst != broadcastId && s.dst != id) continue;
        board.toPhone(BleRecv(rssi: -90, frame: raw));
      }
    });
  }

  List<Frame> of(int type) => sent.where((f) => f.type == type).toList();
}
