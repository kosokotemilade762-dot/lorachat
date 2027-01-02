part of '../chat_service.dart';

/// Thumbnails in direct chats and profile pictures (PROTOCOL.md §3.8).
mixin _Images on _ChatServiceCore {
  /// The way for a picture to [p]: straight to their phone if it is linked, so
  /// it costs no airtime; else over boards; else through other phones. A
  /// bridge doesn't carry pictures.
  _Route? _imageRoute(Peer p) {
    final near = _route(phones: true);
    if (near != null && near.link.near.contains(p.userId)) return near;
    if (!link.isPhones && p.nodeId != noBoardId && !_isGuest(p.userId)) {
      final board = _route(phones: false);
      if (board != null) return board;
    }
    return near != null && near.link.reachesByPhones(p.userId) ? near : null;
  }

  String _noImageRoute(Peer p) => _route(phones: link.isPhones) == null
      ? link.notReadyText
      : 'Get closer to ${p.displayName} to send a picture';

  /// Sends a thumbnail in a DM (PROTOCOL.md §3.8): the offer goes now, like a
  /// DM; the rest is sent when the other phone asks for it. Returns null on
  /// success or a user-facing reason.
  @override
  Future<String?> sendImage(
    String conversationId,
    Thumbnail thumb, {
    FullPhoto? photo,
  }) async {
    if (thumb.size < 1 || thumb.size > maxImageBytes) {
      return 'Thumbnail is too big';
    }
    final conv = store.conversation(conversationId);
    if (conv == null) return 'Conversation not found';
    if (conv.kind == ConversationKind.room) {
      return 'Thumbnails can only be sent in direct messages';
    }
    final peer = store.peer(conv.peerUserId!);
    if (peer == null) return 'Unknown contact';
    final route = _imageRoute(peer);
    if (route == null) return _noImageRoute(peer);
    final msgId = _rng.nextInt(0xFFFFFFFF) + 1;
    final now = link.now();
    final offer = await images.newOffer(
      thumb: thumb,
      peerUserId: peer.userId,
      peerNodeId: _addressOf(peer, route),
      near: route.phones,
      offerMsgId: msgId,
      sentAt: now.millisecondsSinceEpoch ~/ 1000,
    );
    if (offer == null) return 'No key for this contact yet';
    final inner = offer.encode();
    store.addMessage(
      conversationId,
      ChatMessage(
        msgId: msgId,
        text: SharedImage.previewText,
        outgoing: true,
        at: now,
        senderUserId: store.me.userId,
        senderName: store.me.nickname,
        image: SharedImage(
          offer: inner,
          width: thumb.width,
          height: thumb.height,
          size: thumb.size,
          chunks: offer.chunks,
          bytes: thumb.bytes,
        ),
        timer: conv.timer,
        readAt: now,
      ),
    );
    if (conv.timer != DisappearTimer.off) _watchExpiry();
    await _queue(msgId, conv, peer, route, inner, imageOffer: true);
    if (photo != null) _offerPhoto(peer, msgId, photo);
    return null;
  }

  /// The user tapped a thumbnail placeholder (or "try again"). Returns null
  /// or a user-facing reason.
  Future<String?> loadImage(String conversationId, int msgId) async {
    final conv = store.conversation(conversationId);
    final m = store.findMessage(conversationId, msgId);
    final img = m?.image;
    if (conv == null || m == null || img == null || m.outgoing) {
      return 'Thumbnail not found';
    }
    if (img.state == ImageState.complete) return null;
    final peer = store.peer(conv.peerUserId ?? -1);
    if (peer == null) return 'Unknown contact';
    final known = images.incoming(peer.userId, msgId);
    // The sender only answers on the network it was offered on.
    final near = known?.near ?? img.near;
    final route = _route(phones: near);
    if (route == null) {
      return near
          ? 'Get closer to ${peer.displayName} to load it'
          : 'Connect a board to load';
    }
    if (known == null) {
      // After a restart: the offer comes back from the database.
      final ImageOfferInner offer;
      try {
        offer = ImageOfferInner.decode(img.offer);
      } on PayloadFormatException {
        return "Thumbnail can't be loaded";
      }
      await images.restoreIncoming(
        peerUserId: peer.userId,
        peerNodeId: _addressOf(peer, route),
        near: route.phones,
        offerMsgId: msgId,
        offer: offer,
      );
    }
    await images.load(peer.userId, msgId);
    return null;
  }

  @override
  void _onIncomingImage(IncomingImage img) {
    if (img.offer.mime == imageMimeProfile) {
      final bytes = img.bytes;
      if (bytes != null) onProfilePicture?.call(img.peerUserId, bytes);
      return;
    }
    final state = switch (img.state) {
      IncomingImageState.offered => ImageState.offered,
      IncomingImageState.loading => ImageState.loading,
      IncomingImageState.complete => ImageState.complete,
      IncomingImageState.incomplete => ImageState.incomplete,
      IncomingImageState.failed => ImageState.failed,
    };
    final done = img.isDone || state == ImageState.incomplete;
    store.updateImage('dm:${img.peerUserId}', img.offerMsgId, (i) {
      i
        ..state = state
        ..received = img.received
        ..bytes = img.bytes ?? i.bytes;
    }, save: done);
  }

  @override
  void _onOutgoingImage(OutgoingImage o) {
    store.updateImage('dm:${o.peerUserId}', o.offerMsgId, (i) {
      i.chunksSent = o.chunksSent;
    });
  }

  /// For ProfileService: your profile picture, outside the chat.
  Future<String?> sendProfilePicture(Peer peer, Thumbnail thumb) async {
    final route = _imageRoute(peer);
    if (route == null) return _noImageRoute(peer);
    final conv = store.ensureDirect(peer);
    final msgId = randomId();
    final offer = await images.newOffer(
      thumb: thumb,
      peerUserId: peer.userId,
      peerNodeId: _addressOf(peer, route),
      near: route.phones,
      offerMsgId: msgId,
      sentAt: _nowS(),
      mime: imageMimeProfile,
    );
    if (offer == null) return 'No key for this contact yet';
    await _queue(msgId, conv, peer, route, offer.encode(), imageOffer: true);
    return null;
  }

  /// IMG_OFFER: decrypted like a DM, ACKed like a DM (PROTOCOL.md §3.8.2).
  @override
  Future<void> _onImgOffer(
    Frame f,
    int? rssi,
    DateTime at, {
    required bool viaPhones,
  }) async {
    final p = ImgOfferPayload.decode(f.payload);
    if (p.toUser != store.me.userId) return;
    final copy = '${f.src}:${f.msgId}:${base64Encode(p.nonce)}';
    if (_sameCopy(copy)) return;
    for (final peer in _maybeFrom(f, viaPhones: viaPhones)) {
      final plain = await cipher.open(
        'dm:${peer.userId}',
        p.ciphertext,
        nonce: p.nonce,
        ad: f.associatedData(),
      );
      if (plain == null) continue;
      final offer = ImageOfferInner.decode(plain);
      if (offer.sender != peer.userId) continue;
      if (peer.blocked) {
        await _sendAck(peer, f, viaPhones: viaPhones, bridged: false);
        return;
      }
      if (offer.mime == imageMimeProfile) {
        // A profile picture: loads by itself, never shows in the chat. Only
        // from someone whose code you scanned.
        await _sendAck(peer, f, viaPhones: viaPhones, bridged: false);
        if (offer.size > thumbnailBudget) return;
        final written = ChatService._sentAt(offer.sentAt);
        if (!(wantsProfileFrom?.call(peer, written) ?? false)) return;
        await images.onOffer(
          peerUserId: peer.userId,
          peerNodeId: f.src,
          near: viaPhones,
          offerMsgId: f.msgId,
          offer: offer,
        );
        await images.load(peer.userId, f.msgId);
        return;
      }
      final conv = store.ensureDirect(peer);
      final already = _haveDm(conv, peer.userId, f.msgId);
      if (!already) {
        final img = await images.onOffer(
          peerUserId: peer.userId,
          peerNodeId: f.src,
          near: viaPhones,
          offerMsgId: f.msgId,
          offer: offer,
        );
        if (img == null) return;
        // Another copy of the same offer may have got here first.
        if (_haveDm(conv, peer.userId, f.msgId)) {
          await _sendAck(peer, f, viaPhones: viaPhones, bridged: false);
          return;
        }
        store.addMessage(
          conv.id,
          ChatMessage(
            msgId: f.msgId,
            text: SharedImage.previewText,
            outgoing: false,
            at: at,
            senderUserId: peer.userId,
            senderName: peer.displayName,
            status: DeliveryStatus.delivered,
            rssi: rssi,
            sentAt: ChatService._sentAt(offer.sentAt),
            image: SharedImage(
              offer: plain,
              width: offer.width,
              height: offer.height,
              size: offer.size,
              chunks: offer.chunks,
              bytes: img.bytes, // tiny images arrive whole in the offer
              near: viaPhones,
            ),
            timer: conv.timer,
          ),
        );
        _photoFor(conv, conv.messages.firstWhere((m) => m.msgId == f.msgId));
        if (conv.timer != DisappearTimer.off) _watchExpiry();
      }
      await _sendAck(peer, f, viaPhones: viaPhones, bridged: false);
      return;
    }
  }
}
