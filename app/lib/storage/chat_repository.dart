import 'dart:typed_data';

import '../chat/models.dart';
import '../link/couriers.dart';

class StoredData {
  StoredData({
    required this.conversations,
    required this.peers,
    required this.settings,
    Map<String, DateTime>? deleted,
    Map<String, Uint8List>? blobs,
    this.carried = const [],
    this.recent = const [],
    this.photos = const [],
  }) : deleted = deleted ?? {},
       blobs = blobs ?? {};
  final List<Conversation> conversations; // with messages, oldest first
  final List<Peer> peers;
  final Map<String, String> settings;

  /// Messages you deleted lately ("conversation|sender|msg_id" -> when), so
  /// late copies don't bring them back (DECISIONS #89).
  final Map<String, DateTime> deleted;

  /// Small pictures by name (chat backgrounds, profile pics).
  final Map<String, Uint8List> blobs;

  /// Other people's sealed DMs this phone carries, oldest first.
  final List<SavedCarried> carried;

  /// Sealed group messages for members who missed them.
  final List<KeptFrame> recent;

  /// Full photos, without their bytes.
  final List<SavedPhoto> photos;
}

/// Chat history, peers and settings (not key material: see SecretStore).
abstract class ChatRepository {
  /// Chats are on this phone's storage without encryption, because the old
  /// database couldn't be converted (tried again at every start).
  bool get plaintextOnDisk;

  Future<StoredData> load();
  Future<void> upsertConversation(Conversation c);
  Future<void> deleteConversation(String id);
  Future<void> upsertMessage(String conversationId, ChatMessage m);
  Future<void> deleteMessage(String conversationId, ChatMessage m);
  Future<void> upsertPeer(Peer p);
  Future<void> deletePeer(int userId);
  Future<void> setSetting(String key, String value);

  /// Remembers a deleted message (only its id, never its text).
  Future<void> addDeleted(String key, DateTime at);
  Future<void> forgetDeletedBefore(DateTime cutoff);

  /// Saves a small picture in the (encrypted) database; null deletes it.
  Future<void> setBlob(String key, Uint8List? data);

  /// A sealed frame carried for somebody else (PROTOCOL.md §7.7).
  Future<void> saveCarried(String key, SavedCarried c);
  Future<void> removeCarried(String key);
  Future<void> forgetCarriedBefore(DateTime cutoff);

  /// A sealed group message (PROTOCOL.md §7.8). [deleteConversation] deletes
  /// a room's.
  Future<void> saveRecent(KeptFrame k);
  Future<void> forgetRecentBefore(DateTime cutoff);
  Future<void> forgetRecent(KeptFrame k);

  /// A full photo. With [data] (the whole file) the saved blocks go; empty
  /// data only clears them. Deleting the message or the chat deletes it.
  Future<void> savePhoto(SavedPhoto p, {Uint8List? data});
  Future<void> savePhotoBlock(
    String conversationId,
    int sender,
    int msgId,
    int block,
    Uint8List data,
  );

  /// The file, or with [blocks] the saved blocks joined. Null: nothing here.
  Future<Uint8List?> loadPhoto(
    String conversationId,
    int sender,
    int msgId, {
    bool blocks = false,
  });
  Future<void> close();
}

/// Web preview and tests: same API, nothing survives a restart.
class MemoryChatRepository implements ChatRepository {
  @override
  bool plaintextOnDisk = false;

  final Map<String, Conversation> _convs = {};
  final Map<String, Map<String, ChatMessage>> _msgs = {};
  final Map<int, Peer> _peers = {};
  final Map<String, String> _settings = {};
  final Map<String, DateTime> _deleted = {};
  final Map<String, Uint8List> _blobs = {};
  final Map<String, SavedCarried> _carried = {};
  final Map<(String, int), KeptFrame> _recent = {};
  final Map<(String, int, int), SavedPhoto> _photos = {};
  final Map<(String, int, int), Map<int, Uint8List>> _photoData = {};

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
      deleted: Map.of(_deleted),
      blobs: Map.of(_blobs),
      carried: _carried.values.toList(),
      recent: _recent.values.toList(),
      photos: [
        for (final MapEntry(:key, value: p) in _photos.entries)
          SavedPhoto(
            conversationId: p.conversationId,
            sender: p.sender,
            msgId: p.msgId,
            info: p.info,
            state: p.state,
            told: p.told,
            blocks: {...?_photoData[key]?.keys.where((b) => b >= 0)},
          ),
      ],
    );
  }

  @override
  Future<void> upsertConversation(Conversation c) async =>
      _convs[c.id] = c.copyWithoutMessages();
  @override
  Future<void> deleteConversation(String id) async {
    _convs.remove(id);
    _msgs.remove(id);
    _recent.removeWhere((k, _) => k.$1 == id);
    _photos.removeWhere((k, _) => k.$1 == id);
    _photoData.removeWhere((k, _) => k.$1 == id);
  }

  @override
  Future<void> upsertMessage(String conversationId, ChatMessage m) async =>
      (_msgs[conversationId] ??= {})[_mk(m)] = m.copy();
  @override
  Future<void> deleteMessage(String conversationId, ChatMessage m) async {
    _msgs[conversationId]?.remove(_mk(m));
    final key = (conversationId, m.senderUserId, m.msgId);
    _photos.remove(key);
    _photoData.remove(key);
  }

  @override
  Future<void> savePhoto(SavedPhoto p, {Uint8List? data}) async {
    final key = (p.conversationId, p.sender, p.msgId);
    _photos[key] = p;
    if (data != null) _photoData[key] = {if (data.isNotEmpty) -1: data};
  }

  @override
  Future<void> savePhotoBlock(
    String conversationId,
    int sender,
    int msgId,
    int block,
    Uint8List data,
  ) async =>
      (_photoData[(conversationId, sender, msgId)] ??= {})[block] = data;
  @override
  Future<Uint8List?> loadPhoto(
    String conversationId,
    int sender,
    int msgId, {
    bool blocks = false,
  }) async {
    final all = _photoData[(conversationId, sender, msgId)];
    if (!blocks || all == null) return all?[-1];
    final keys = all.keys.where((b) => b >= 0).toList()..sort();
    if (keys.isEmpty) return null;
    return Uint8List.fromList([for (final k in keys) ...all[k]!]);
  }
  @override
  Future<void> upsertPeer(Peer p) async => _peers[p.userId] = p.copy();
  @override
  Future<void> deletePeer(int userId) async => _peers.remove(userId);
  @override
  Future<void> setSetting(String key, String value) async =>
      _settings[key] = value;
  @override
  Future<void> addDeleted(String key, DateTime at) async => _deleted[key] = at;
  @override
  Future<void> forgetDeletedBefore(DateTime cutoff) async =>
      _deleted.removeWhere((_, at) => at.isBefore(cutoff));
  @override
  Future<void> setBlob(String key, Uint8List? data) async =>
      data == null ? _blobs.remove(key) : _blobs[key] = data;
  @override
  Future<void> saveCarried(String key, SavedCarried c) async =>
      _carried[key] = c;
  @override
  Future<void> removeCarried(String key) async => _carried.remove(key);
  @override
  Future<void> forgetCarriedBefore(DateTime cutoff) async =>
      _carried.removeWhere((_, c) => c.at.isBefore(cutoff));
  @override
  Future<void> saveRecent(KeptFrame k) async => _recent[(k.room, k.msgId)] = k;
  @override
  Future<void> forgetRecent(KeptFrame k) async =>
      _recent.remove((k.room, k.msgId));
  @override
  Future<void> forgetRecentBefore(DateTime cutoff) async =>
      _recent.removeWhere((_, k) => k.heardAt.isBefore(cutoff));
  @override
  Future<void> close() async {}
}
