part of '../chat_store.dart';

/// Pinned chats, folders, aliases, blocking, looks and "delete for me".
mixin _InboxTools on _ChatStoreCore {
  /// Chats pinned to the top of the inbox, in your order.
  List<Conversation> get pinnedConversations =>
      activeConversations.where((c) => c.pinned).toList()
        ..sort((a, b) => a.pinOrder!.compareTo(b.pinOrder!));

  /// Pins or unpins a chat. False when all [maxPinnedChats] places are taken.
  bool setPinned(String conversationId, bool pinned) {
    final c = _conversations[conversationId];
    if (c == null || c.pinned == pinned) return true;
    if (pinned) {
      final all = _conversations.values.where((x) => x.pinned);
      if (all.length >= ChatStore.maxPinnedChats) return false;
      c.pinOrder =
          all.fold<int>(-1, (m, x) => x.pinOrder! > m ? x.pinOrder! : m) + 1;
    } else {
      c.pinOrder = null;
    }
    _saveConversation(c);
    return true;
  }

  /// Puts [conversationId] where [beforeId] is now (dragging in the grid).
  void movePin(String conversationId, String beforeId) {
    final list = pinnedConversations;
    final from = list.indexWhere((c) => c.id == conversationId);
    final to = list.indexWhere((c) => c.id == beforeId);
    if (from < 0 || to < 0 || from == to) return;
    list.insert(to, list.removeAt(from));
    for (var i = 0; i < list.length; i++) {
      if (list[i].pinOrder == i) continue;
      list[i].pinOrder = i;
      _persist(() => repo.upsertConversation(list[i]));
    }
    notifyListeners();
  }

  /// Mutes a chat until [until] ([Conversation.mutedForever] = until you turn
  /// it back on); null unmutes.
  void setMuted(String conversationId, DateTime? until) {
    final c = _conversations[conversationId];
    if (c == null) return;
    c.mutedUntil = until;
    _saveConversation(c);
  }

  void setRadioOnly(String conversationId, bool v) {
    final c = _conversations[conversationId];
    if (c == null || c.radioOnly == v) return;
    c.radioOnly = v;
    _saveConversation(c);
  }

  List<ChatFolder> get folders => List.unmodifiable(_folders);

  ChatFolder? folder(String? id) {
    for (final f in _folders) {
      if (f.id == id) return f;
    }
    return null;
  }

  ChatFolder addFolder(String name) {
    final f = ChatFolder(
      id: '${DateTime.now().microsecondsSinceEpoch}-${_folders.length}',
      name: name.trim(),
    );
    _folders.add(f);
    _saveFolders();
    return f;
  }

  void renameFolder(String id, String name) {
    folder(id)?.name = name.trim();
    _saveFolders();
  }

  /// Deletes the folder only; its chats stay.
  void deleteFolder(String id) {
    _folders.removeWhere((f) => f.id == id);
    _saveFolders();
  }

  /// Moves a folder one place to the left (its tab, and up in the list).
  void moveFolderUp(String id) {
    final i = _folders.indexWhere((f) => f.id == id);
    if (i <= 0) return;
    _folders.insert(i - 1, _folders.removeAt(i));
    _saveFolders();
  }

  void setInFolder(String folderId, String conversationId, bool inFolder) {
    final f = folder(folderId);
    if (f == null) return;
    if (inFolder) {
      f.chats.add(conversationId);
    } else {
      f.chats.remove(conversationId);
    }
    _saveFolders();
  }

  @override
  void _saveFolders() {
    final v = ChatFolder.encodeAll(_folders);
    _persist(() => repo.setSetting(ChatFolder.settingKey, v));
    notifyListeners();
  }

  /// Your own name for someone, only on this phone; null or empty removes it.
  void setAlias(int userId, String? alias) {
    final p = _peers[userId];
    if (p == null) return;
    final a = alias?.trim() ?? '';
    p.alias = a.isEmpty || a == p.nickname ? null : a;
    _applyName(p);
    _persist(() => repo.upsertPeer(p));
    notifyListeners();
  }

  /// Shows [Peer.displayName] on their DM and on messages already here.
  @override
  void _applyName(Peer p) {
    final dm = _conversations['dm:${p.userId}'];
    if (dm != null && dm.title != p.displayName) {
      dm.title = p.displayName;
      _persist(() => repo.upsertConversation(dm));
    }
    for (final c in _conversations.values) {
      for (final m in c.messages) {
        if (!m.outgoing &&
            m.senderUserId == p.userId &&
            m.senderName != p.displayName) {
          m.senderName = p.displayName;
          _persist(() => repo.upsertMessage(c.id, m));
        }
      }
    }
  }

  @override
  bool isBlocked(int? userId) => _peers[userId]?.blocked ?? false;

  List<Peer> get blockedPeers => peers.where((p) => p.blocked).toList();

  void setBlocked(int userId, bool blocked) {
    final p = _peers[userId];
    if (p == null) return;
    p.blocked = blocked;
    if (blocked) {
      markRead('dm:$userId');
      for (final c in _conversations.values) {
        if (!_recent.containsKey(c.id)) continue;
        for (final m in c.messages) {
          if (m.senderUserId == userId) _dontPassOn(c.id, m.msgId);
        }
      }
    }
    _persist(() => repo.upsertPeer(p));
    notifyListeners();
  }

  /// False for messages from people you blocked. An SOS always shows: it
  /// could be real.
  @override
  bool isVisible(ChatMessage m) =>
      m.outgoing ||
      m.location?.kind == LocationKind.sos ||
      !isBlocked(m.senderUserId);

  /// What a chat shows (all of [Conversation.messages] except blocked people).
  List<ChatMessage> visibleMessages(Conversation c) =>
      c.messages.where(isVisible).toList();

  @override
  ChatMessage? lastVisible(Conversation c) {
    for (final m in c.messages.reversed) {
      if (isVisible(m) && !m.notice) return m;
    }
    return null;
  }

  /// A small saved picture: `bg:<conversation>` or `bg:main` (backgrounds).
  Uint8List? blob(String key) => _blobs[key];

  @override
  void setBlob(String key, Uint8List? data) {
    if (data == null) {
      if (_blobs.remove(key) == null) return;
    } else {
      _blobs[key] = data;
    }
    _persist(() => repo.setBlob(key, data));
    notifyListeners();
  }

  /// The look of every chat without its own (DECISIONS #90).
  ChatStyle get mainStyle => _mainStyle;

  ChatStyle styleOf(Conversation c) => c.style ?? _mainStyle;

  /// The photo behind [c], if its style uses one.
  Uint8List? backgroundPhoto(Conversation c) => styleOf(c).photo
      ? blob(ChatStore.backgroundKey(c.style == null ? null : c.id))
      : null;

  /// Saves a look: for one chat, or for all of them ([conversationId] null).
  /// A null [style] makes that chat follow the main look again.
  void setStyle(String? conversationId, ChatStyle? style, {Uint8List? photo}) {
    final usesPhoto = style?.photo ?? false;
    setBlob(
      ChatStore.backgroundKey(conversationId),
      usesPhoto ? photo ?? blob(ChatStore.backgroundKey(conversationId)) : null,
    );
    if (conversationId == null) {
      _mainStyle = style ?? const ChatStyle();
      final v = jsonEncode(_mainStyle.toJson());
      _persist(() => repo.setSetting(ChatStyle.settingKey, v));
      notifyListeners();
      return;
    }
    final c = _conversations[conversationId];
    if (c == null) return;
    c.style = style;
    _saveConversation(c);
  }

  static String _deletedKey(String conv, int sender, int msgId) =>
      '$conv|$sender|$msgId';

  bool isDeleted(String conversationId, int senderUserId, int msgId) =>
      _deleted.containsKey(_deletedKey(conversationId, senderUserId, msgId));

  /// Deletes messages from this phone only. [now] stamps the reminder that
  /// keeps late copies away.
  void deleteForMe(
    String conversationId,
    Iterable<ChatMessage> gone,
    DateTime now,
  ) {
    final c = _conversations[conversationId];
    if (c == null) return;
    for (final m in gone.toList()) {
      if (!c.messages.remove(m)) continue;
      _persist(() => repo.deleteMessage(c.id, m));
      _dontPassOn(c.id, m.msgId);
      // Also our own: it may still be on its way to the board.
      final key = _deletedKey(c.id, m.senderUserId, m.msgId);
      _deleted[key] = now;
      _persist(() => repo.addDeleted(key, now));
    }
    final incoming = c.messages.where((m) => !m.outgoing).length;
    if (c.unread > incoming) {
      c.unread = incoming;
      _persist(() => repo.upsertConversation(c));
    }
    notifyListeners();
  }

  void forgetOldDeletions(DateTime now) {
    final cutoff = now.subtract(ChatStore.rememberDeletedFor);
    _deleted.removeWhere((_, at) => at.isBefore(cutoff));
    _persist(() => repo.forgetDeletedBefore(cutoff));
  }
}
