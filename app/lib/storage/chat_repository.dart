import '../chat/models.dart';

class StoredData {
  StoredData({
    required this.conversations,
    required this.peers,
    required this.settings,
  });
  final List<Conversation> conversations; // with messages, oldest first
  final List<Peer> peers;
  final Map<String, String> settings;
}

/// Chat history, peers and settings (not key material: see SecretStore).
abstract class ChatRepository {
  Future<StoredData> load();
  Future<void> upsertConversation(Conversation c);
  Future<void> deleteConversation(String id);
  Future<void> upsertMessage(String conversationId, ChatMessage m);
  Future<void> deleteMessage(String conversationId, ChatMessage m);
  Future<void> upsertPeer(Peer p);
  Future<void> deletePeer(int userId);
  Future<void> setSetting(String key, String value);
  Future<void> close();
}

/// Web preview and tests: same API, nothing survives a restart.
class MemoryChatRepository implements ChatRepository {
  final Map<String, Conversation> _convs = {};
  final Map<String, Map<String, ChatMessage>> _msgs = {};
  final Map<int, Peer> _peers = {};
  final Map<String, String> _settings = {};

  static String _mk(ChatMessage m) => '${m.senderUserId}:${m.msgId}';

  @override
  Future<StoredData> load() async {
    final convs = <Conversation>[];
    for (final c in _convs.values) {
      final copy = c.copyWithoutMessages();
      copy.messages.addAll(
        (_msgs[c.id]?.values.toList() ?? [])
          ..sort((a, b) => a.at.compareTo(b.at)),
      );
      convs.add(copy);
    }
    return StoredData(
      conversations: convs,
      peers: _peers.values.toList(),
      settings: Map.of(_settings),
    );
  }

  @override
  Future<void> upsertConversation(Conversation c) async =>
      _convs[c.id] = c.copyWithoutMessages();
  @override
  Future<void> deleteConversation(String id) async {
    _convs.remove(id);
    _msgs.remove(id);
  }

  @override
  Future<void> upsertMessage(String conversationId, ChatMessage m) async =>
      (_msgs[conversationId] ??= {})[_mk(m)] = m.copy();
  @override
  Future<void> deleteMessage(String conversationId, ChatMessage m) async =>
      _msgs[conversationId]?.remove(_mk(m));
  @override
  Future<void> upsertPeer(Peer p) async => _peers[p.userId] = p.copy();
  @override
  Future<void> deletePeer(int userId) async => _peers.remove(userId);
  @override
  Future<void> setSetting(String key, String value) async =>
      _settings[key] = value;
  @override
  Future<void> close() async {}
}
