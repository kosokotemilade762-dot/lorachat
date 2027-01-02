part of '../chat_store.dart';

/// Full photos. The bytes stay in the database and are read when needed; the
/// repository deletes them with their message.
mixin _StoredPhotos on _ChatStoreCore {
  @override
  void _hydratePhotos(List<SavedPhoto> saved) {
    for (final s in saved) {
      final img = _photoMessage(s.conversationId, s.sender, s.msgId)?.image;
      if (img == null) continue;
      try {
        final p = img.photo = SharedPhoto(
          PhotoInfoBody.fromBytes(s.info),
          s.state == PhotoState.loading ? PhotoState.waiting : s.state,
          blocks: {...s.blocks},
          told: s.told,
        );
        p.received = p.state == PhotoState.complete
            ? p.pieces
            : min(p.pieces, p.blocks.length * 32);
      } on PayloadFormatException {
        continue;
      }
    }
  }

  ChatMessage? _photoMessage(String conv, int sender, int msgId) =>
      _conversations[conv]?.messages
          .where((m) => m.msgId == msgId && m.senderUserId == sender)
          .firstOrNull;

  /// Saves what we know about [m]'s photo, and [data] when it is all here.
  void savePhoto(String conversationId, ChatMessage m, {Uint8List? data}) {
    final p = m.image?.photo;
    // Deleted meanwhile: a late receipt must not bring anything back.
    if (p == null ||
        !identical(
          _photoMessage(conversationId, m.senderUserId, m.msgId),
          m,
        )) {
      return;
    }
    final saved = SavedPhoto(
      conversationId: conversationId,
      sender: m.senderUserId,
      msgId: m.msgId,
      info: p.info.toBytes(),
      state: p.state,
      told: p.told,
    );
    _persist(() => repo.savePhoto(saved, data: data));
    notifyListeners();
  }

  void savePhotoBlock(String conv, ChatMessage m, int block, Uint8List data) =>
      _persist(
        () => repo.savePhotoBlock(conv, m.senderUserId, m.msgId, block, data),
      );

  /// Shown, not saved.
  void photoChanged() => notifyListeners();

  /// Progress: shown, not saved.
  void photoProgress(SharedPhoto p, int received) {
    p.received = received;
    // Dozens come in each second: redraw now and then.
    if (received % 16 == 0) notifyListeners();
  }

  /// The photo, or with [blocks] what came in so far, in order.
  Future<Uint8List?> loadPhoto(
    String conversationId,
    ChatMessage m, {
    bool blocks = false,
  }) async {
    await flush();
    return repo.loadPhoto(
      conversationId,
      m.senderUserId,
      m.msgId,
      blocks: blocks,
    );
  }
}
