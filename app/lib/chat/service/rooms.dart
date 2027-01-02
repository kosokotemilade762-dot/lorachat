part of '../chat_service.dart';

/// Joining, inviting to and leaving rooms.
mixin _Rooms on _ChatServiceCore {
  /// Makes sure the public #mesh room exists and has its key (Argon2 runs once,
  /// then the key is cached in secure storage).
  Future<void> ensureMeshRoom() async {
    const name = MeshCrypto.meshRoomName;
    if (!keys.hasRoom(name)) {
      final missing = await keys.loadRooms([name]);
      if (missing.isNotEmpty) {
        await keys.addRoom(name, await MeshCrypto.roomKey(name, ''));
      }
    }
    store.ensureRoom(
      ChatService.meshRoomId,
      name,
      MeshCrypto.roomTag(keys.room(name)!),
    );
  }

  /// Joins (or creates — same thing) a room. Returns (conversationId, null) or
  /// (null, user-facing error). Deriving the key takes about a second.
  Future<(String?, String?)> joinRoom(String nameInput, String password) async {
    final name = MeshCrypto.normalizeRoomName(nameInput);
    if (name == null) {
      return (null, 'Use 1–24 letters, numbers, - or _ (like #crew)');
    }
    if (name == MeshCrypto.meshRoomName) {
      return (null, '#mesh is only for SOS calls');
    }
    // Without one, anyone nearby could read it. Rooms from before stay.
    if (password.isEmpty &&
        (store.conversation(ChatService.roomId(name))?.protectedRoom ?? true)) {
      return (null, 'Set a password, or anyone nearby could read it');
    }
    final key = await MeshCrypto.roomKey(name, password);
    return (await _joinWithKey(name, key, password.isNotEmpty), null);
  }

  /// Joins the room in a scanned invite QR code (PROTOCOL.md §5.12, fix 1).
  /// Returns the conversation id. #mesh just opens.
  Future<String> joinInvite(RoomInvite invite) async {
    if (invite.name == MeshCrypto.meshRoomName) return ChatService.meshRoomId;
    return _joinWithKey(invite.name, invite.key, invite.protectedRoom);
  }

  /// Why joining [name] with [key] needs a yes first, or null: you're in a
  /// room with that name and another key, and it would replace that one and
  /// delete its messages (DECISIONS #111).
  Conversation? replacedBy(String name, Uint8List key) {
    final c = store.conversation(ChatService.roomId(name));
    final old = keys.room(name);
    if (c == null || old == null || ChatService._equal(old, key)) return null;
    return c.joined || c.messages.isNotEmpty ? c : null;
  }

  /// The same for a name and password typed in.
  Future<Conversation?> replacedByTyped(String input, String password) async {
    final name = MeshCrypto.normalizeRoomName(input);
    if (name == null || name == MeshCrypto.meshRoomName) return null;
    if (password.isEmpty &&
        (store.conversation(ChatService.roomId(name))?.protectedRoom ?? true)) {
      return null; // refused anyway
    }
    return replacedBy(name, await MeshCrypto.roomKey(name, password));
  }

  /// An invite QR code for a room you're in, or null (#mesh, or no key).
  RoomInvite? inviteFor(String conversationId) {
    final c = store.conversation(conversationId);
    if (c == null ||
        c.kind != ConversationKind.room ||
        c.id == ChatService.meshRoomId) {
      return null;
    }
    final key = keys.room(c.title);
    if (key == null) return null;
    return RoomInvite(name: c.title, key: key, protectedRoom: c.protectedRoom);
  }

  Future<String> _joinWithKey(
    String name,
    Uint8List key,
    bool protected,
  ) async {
    final id = ChatService.roomId(name);
    final existing = store.conversation(id);
    final old = keys.room(name);
    final other = old != null && !ChatService._equal(old, key);
    await keys.addRoom(name, key);
    if (existing != null &&
        (other || existing.roomTag != MeshCrypto.roomTag(key))) {
      // Same name, different password: a different room. Start it fresh.
      store.removeConversation(id);
    }
    final isNew = store.conversation(id) == null;
    store.ensureRoom(
      id,
      name,
      MeshCrypto.roomTag(key),
      joined: true,
      protectedRoom: protected,
    );
    isNew ? _placesJoined(id) : catchUpOnPlaces();
    if (isNew) _historyJoined(id);
    return id;
  }

  /// Leaves a room: forgets its key and deletes its history. #mesh can't be left.
  /// While your SOS or live location runs there, leaving would also stop
  /// "I'm safe" from reaching the group: returns why you can't, or null.
  String? cantLeave(String conversationId) {
    final messages =
        store.conversation(conversationId)?.messages ?? const <ChatMessage>[];
    for (final m in messages) {
      if (!m.outgoing || m.location == null) continue;
      final why = cantDelete(m);
      if (why != null) return why;
      if (m.location!.safeOwed) {
        return 'Your "I\'m safe" still has to go out to this group';
      }
    }
    return null;
  }

  Future<void> leaveRoom(String conversationId) async {
    if (cantLeave(conversationId) != null) return;
    final c = store.conversation(conversationId);
    if (c == null ||
        c.kind != ConversationKind.room ||
        c.id == ChatService.meshRoomId) {
      return;
    }
    await keys.removeRoom(c.title);
    store.removeConversation(conversationId);
  }
}
