import 'relay_socket_stub.dart'
    if (dart.library.io) 'relay_socket_io.dart'
    as platform;

/// One connection to an internet relay. The real one is in
/// `relay_socket_io.dart`, the only file that may open it (DECISIONS #135).
abstract class RelaySocket {
  /// Null where there is none (the web preview).
  static Future<RelaySocket> Function(String url)? get opener =>
      platform.relayOpener;

  /// Ends when the connection is gone.
  Stream<String> get messages;
  void send(String text);
  Future<void> close();
}
