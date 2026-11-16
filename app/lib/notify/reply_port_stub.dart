/// Web preview: no isolates, no notification actions.
class ReplyPort {
  ReplyPort(this.name, void Function(Map<dynamic, dynamic>) onMessage);
  final String name;
  static bool send(String name, Map<String, String?> message) => false;
  void close() {}
}
