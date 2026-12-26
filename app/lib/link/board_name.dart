import 'dart:async';

import '../protocol/ble_message.dart';
import 'node_link.dart';

/// Names the board on [link], or takes its name away with an empty [name].
/// True once the board has said that is its name now.
Future<bool> setBoardName(
  NodeLink link,
  String name, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final said = link.messages
      .firstWhere((m) => m is BleNodeName && m.name == name)
      .then((_) => true, onError: (Object _) => false)
      .timeout(timeout, onTimeout: () => false);
  await link.send(BleSetName(name));
  return said;
}
