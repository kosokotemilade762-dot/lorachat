import 'dart:async';

import '../protocol/ble_message.dart';
import 'node_link.dart';

/// What happened when we tried to name the board (PROTOCOL.md §4.4).
enum BoardNameResult {
  saved,

  /// Someone else named this board first; only they can rename it.
  notOwner,

  /// The board didn't answer: its firmware is older than 0.4.2.
  noAnswer,
}

/// How long to wait for the board's NODE_NAME answer.
const boardNameTimeout = Duration(seconds: 3);

/// Names the board we're connected to, as [ownerUserId] (this phone's user
/// id). An empty [name] clears it (owner only). The name is cut to fit.
Future<BoardNameResult> setBoardName(
  NodeLink link,
  int ownerUserId,
  String name,
) async {
  final answer = link.messages
      .where((m) => m is BleNodeName)
      .cast<BleNodeName>()
      .first
      .timeout(boardNameTimeout);
  try {
    await link.send(BleSetName(owner: ownerUserId, name: fitBoardName(name)));
  } catch (_) {
    answer.ignore();
    rethrow;
  }
  try {
    final r = await answer;
    return r.status == NameStatus.ok
        ? BoardNameResult.saved
        : BoardNameResult.notOwner;
  } on TimeoutException {
    return BoardNameResult.noAnswer;
  } on StateError {
    return BoardNameResult.noAnswer; // link closed
  }
}

/// True if this phone may (re)name the connected board.
bool canNameBoard(NodeLink link, int myUserId) {
  final n = link.nodeName;
  return n != null && (n.owner == 0 || n.owner == myUserId);
}

/// True if this phone owns the connected board (it named it), so it may lock
/// it with a passkey (PROTOCOL.md §4.6).
bool ownsBoard(NodeLink link, int myUserId) {
  final n = link.nodeName;
  return n != null && n.owner != 0 && n.owner == myUserId;
}

/// Turns the passkey lock on ([passkey] 0–999999) or off ([passkeyOff]).
/// On success the board restarts to apply it; every phone then pairs again
/// with the code.
Future<BoardNameResult> setBoardPasskey(
  NodeLink link,
  int ownerUserId,
  int passkey,
) async {
  final answer = link.messages
      .where((m) => m is BleNodeSecurity)
      .cast<BleNodeSecurity>()
      .first
      .timeout(boardNameTimeout);
  try {
    await link.send(BleSetPasskey(owner: ownerUserId, passkey: passkey));
  } catch (_) {
    answer.ignore();
    rethrow;
  }
  try {
    final r = await answer;
    return r.status == NameStatus.ok
        ? BoardNameResult.saved
        : BoardNameResult.notOwner;
  } on TimeoutException {
    return BoardNameResult.noAnswer;
  } on StateError {
    return BoardNameResult.noAnswer;
  }
}
