import 'dart:isolate';
import 'dart:ui';

/// Phone builds: a named port the notification-action isolate can find.
class ReplyPort {
  ReplyPort(this.name, void Function(Map<dynamic, dynamic>) onMessage) {
    IsolateNameServer.removePortNameMapping(name);
    IsolateNameServer.registerPortWithName(_port.sendPort, name);
    _port.listen((m) {
      if (m is Map) onMessage(m);
    });
  }
  final String name;
  final _port = ReceivePort();

  /// From another isolate: deliver [message] to the app, if it's running.
  static bool send(String name, Map<String, String?> message) {
    final port = IsolateNameServer.lookupPortByName(name);
    port?.send(message);
    return port != null;
  }

  void close() {
    IsolateNameServer.removePortNameMapping(name);
    _port.close();
  }
}
