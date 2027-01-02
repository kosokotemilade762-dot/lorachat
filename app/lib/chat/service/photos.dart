part of '../chat_service.dart';

/// Full photos in DMs, over a direct link between two phones
/// (docs/design/missed-messages.md part E).
mixin _Photos on _ChatServiceCore {
  PhotoExchange? _photoExchange;

  /// A PHOTO_INFO that came before its picture, by sender and offer.
  final Map<(int, int), PhotoInfoBody> _photosEarly = {};

  @override
  void _syncPhotos(PhoneMeshLink phones) {
    phones.photos = _photoExchange = PhotoExchange(
      now: link.now,
      send: (user, m) => phones.sendWhenIdle(user, m, last: true),
      keyFor: (user, salt) => cipher.photoKey('dm:$user', salt),
      next: _nextPhoto,
      onLinkedTo: _tellPhotos,
      onProgress: (user, id, n) {
        final p = _photoOf(user, id, mine: false)?.image?.photo;
        if (p == null) return;
        p.state = PhotoState.loading;
        store.photoProgress(p, n);
      },
      onBlock: (user, id, block, data) async {
        final m = _photoOf(user, id, mine: false);
        final p = m?.image?.photo;
        if (p == null || store.isBlocked(user)) return false;
        p.blocks.add(block);
        store.savePhotoBlock('dm:$user', m!, block, data);
        return true;
      },
      onDone: _photoDone,
      serve: (user, id) async {
        final m = _photoOf(user, id, mine: true);
        final p = m?.image?.photo;
        if (p == null || store.isBlocked(user)) return null;
        final bytes = await store.loadPhoto('dm:$user', m!);
        return bytes == null ? null : (bytes: bytes, keySalt: p.info.keySalt);
      },
      onTaken: (user, id) {},
    );
  }

  ChatMessage? _photoOf(int user, int offerMsgId, {required bool mine}) => store
      .conversation('dm:$user')
      ?.messages
      .where(
        (m) =>
            m.msgId == offerMsgId &&
            m.outgoing == mine &&
            m.image?.photo != null,
      )
      .firstOrNull;

  /// Their phone is linked to ours: a photo can go straight there.
  bool isNear(int userId) =>
      _route(phones: true)?.link.near.contains(userId) ?? false;

  // ---------------------------------------------------------------- sending

  /// The picture [msgId] has a full version: keep it, and say so.
  @override
  void _offerPhoto(Peer peer, int msgId, FullPhoto f) {
    final conv = 'dm:${peer.userId}';
    final m = store.findMessage(conv, msgId);
    if (m == null || f.bytes.isEmpty || f.bytes.length > maxPhotoBytes) return;
    m.image!.photo = SharedPhoto(
      PhotoInfoBody(
        offerMsgId: msgId,
        keySalt: _randomBytes(photoSaltLength),
        size: f.bytes.length,
        hash: MeshCrypto.sha256(f.bytes).sublist(0, photoHashLength),
        width: f.width,
        height: f.height,
      ),
      PhotoState.complete,
    );
    store.savePhoto(conv, m, data: f.bytes);
    _tellPhoto(peer, m);
  }

  void _tellPhoto(Peer peer, ChatMessage m) {
    final p = m.image!.photo!;
    sendExtTo(
      peer,
      p.info,
      onDelivered: () {
        p.told = true;
        store.savePhoto('dm:${peer.userId}', m);
      },
    );
  }

  /// [user]'s phone is linked: tell it about photos it never confirmed.
  void _tellPhotos(int user) {
    final peer = store.peer(user);
    final messages = store.conversation('dm:$user')?.messages ?? const <ChatMessage>[];
    if (peer == null) return;
    for (final m in messages.toList()) {
      if (m.outgoing && m.image?.photo?.told == false) _tellPhoto(peer, m);
    }
  }

  // -------------------------------------------------------------- receiving

  @override
  void _onPhotoInfo(Conversation conv, PhotoInfoBody info, int sender) {
    final m = conv.messages
        .where((m) => !m.outgoing && m.msgId == info.offerMsgId)
        .firstOrNull;
    if (m == null) {
      if (store.isDeleted(conv.id, sender, info.offerMsgId)) return;
      _photosEarly[(sender, info.offerMsgId)] = info;
      if (_photosEarly.length > 32) _photosEarly.remove(_photosEarly.keys.first);
      return;
    }
    if (m.image == null || m.image!.photo != null) return;
    _addPhoto(conv, m, info);
  }

  /// The picture [m] just came in: its PHOTO_INFO may have been faster.
  @override
  void _photoFor(Conversation conv, ChatMessage m) {
    final info = _photosEarly.remove((m.senderUserId, m.msgId));
    if (info != null) _addPhoto(conv, m, info);
  }

  void _addPhoto(Conversation conv, ChatMessage m, PhotoInfoBody info) {
    // Somebody you know: verified, or you wrote to them.
    final known =
        (store.peer(m.senderUserId)?.verified ?? false) ||
        conv.messages.any((x) => x.outgoing);
    m.image!.photo = SharedPhoto(
      info,
      known ? PhotoState.waiting : PhotoState.offered,
    );
    store.savePhoto(conv.id, m);
    _photoExchange?.poke(m.senderUserId);
  }

  /// The user tapped "Load photo", or a failed one.
  void getPhoto(String conversationId, int msgId) {
    final m = store.findMessage(conversationId, msgId);
    final p = m?.image?.photo;
    if (m == null || p == null || m.outgoing) return;
    if (p.state != PhotoState.offered && p.state != PhotoState.failed) return;
    p.state = PhotoState.waiting;
    store.savePhoto(conversationId, m);
    _photoExchange?.poke(m.senderUserId);
  }

  PhotoWant? _nextPhoto(int user) {
    if (store.isBlocked(user)) return null;
    final all = store.conversation('dm:$user')?.messages;
    for (final m in all ?? const <ChatMessage>[]) {
      final p = m.image?.photo;
      if (m.outgoing || p == null) continue;
      if (p.state == PhotoState.waiting || p.state == PhotoState.loading) {
        return (info: p.info, blocks: p.blocks);
      }
    }
    return null;
  }

  Future<void> _photoDone(int user, int offerMsgId, Duration? took) async {
    final conv = 'dm:$user';
    final m = _photoOf(user, offerMsgId, mine: false);
    final p = m?.image?.photo;
    if (m == null || p == null) return;
    final bytes = await store.loadPhoto(conv, m, blocks: true);
    if (_photoOf(user, offerMsgId, mine: false) != m) return; // deleted
    final good =
        bytes != null &&
        bytes.length == p.info.size &&
        ChatService._equal(
          MeshCrypto.sha256(bytes).sublist(0, photoHashLength),
          p.info.hash,
        ) &&
        // Ours are always WebP. Another kind could unpack to something huge.
        webpSize(bytes) == (p.info.width, p.info.height);
    p
      ..state = good ? PhotoState.complete : PhotoState.failed
      ..took = good ? took : null
      ..received = good ? p.pieces : 0
      ..blocks.clear();
    // Without the photo this clears the blocks: a tap starts over.
    store.savePhoto(conv, m, data: good ? bytes : Uint8List(0));
  }

  /// Stops fetching or sending what was deleted.
  @override
  void _forgetPhotos(String conversationId, Iterable<ChatMessage> gone) {
    final user = store.conversation(conversationId)?.peerUserId;
    if (user == null) return;
    for (final m in gone) {
      if (m.image?.photo != null) _photoExchange?.forget(user, m.msgId);
    }
  }

  @override
  void _disposePhotos() => _photoExchange?.dispose();
}
