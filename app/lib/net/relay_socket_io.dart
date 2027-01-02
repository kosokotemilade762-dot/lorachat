import 'dart:async';
import 'dart:io';

import 'relay_socket.dart';

const Future<RelaySocket> Function(String url) relayOpener = _open;

Future<RelaySocket> _open(String url) async {
  if (!url.startsWith('wss://')) throw ArgumentError('not encrypted: $url');
  final late = WebSocket.connect(url);
  try {
    return _WebSocketRelay(await late.timeout(const Duration(seconds: 15)));
  } on TimeoutException {
    // It may still come: nobody would close it then.
    unawaited(late.then((s) => s.close(), onError: (_) {}));
    rethrow;
  }
}

class _WebSocketRelay implements RelaySocket {
  _WebSocketRelay(this._socket) {
    // Finds out when a phone network drops a connection without saying so.
    _socket.pingInterval = const Duration(seconds: 45);
  }
  final WebSocket _socket;

  @override
  Stream<String> get messages => _socket.where((m) => m is String).cast();
  @override
  void send(String text) => _socket.add(text);
  @override
  Future<void> close() => _socket.close();
}
