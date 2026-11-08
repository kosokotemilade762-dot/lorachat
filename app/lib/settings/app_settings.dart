import 'package:flutter/foundation.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../storage/chat_repository.dart';
import '../theme/app_haptics.dart';

/// User preferences, saved in the chat repository's settings table.
class AppSettings extends ChangeNotifier {
  AppSettings({required this.repo, required this.store, required this.service});

  final ChatRepository repo;
  final ChatStore store;
  final ChatService service;

  static const _kNickname = 'nickname';
  static const _kHaptics = 'haptics';
  static const _kIncoming = 'incoming_haptics';

  void load(Map<String, String> saved) {
    AppHaptics.enabled = saved[_kHaptics] != 'false';
    AppHaptics.incomingEnabled = saved[_kIncoming] != 'false';
  }

  String get nickname => store.me.nickname;
  bool get hasNickname => nickname.isNotEmpty;
  bool get haptics => AppHaptics.enabled;
  bool get incomingHaptics => AppHaptics.incomingEnabled;

  /// Saves the nickname and re-announces it (PROTOCOL.md §5.6).
  Future<void> setNickname(String value) async {
    final v = value.trim();
    store.setNickname(v);
    notifyListeners();
    await repo.setSetting(_kNickname, v);
    await service.announceNow();
  }

  set haptics(bool v) {
    AppHaptics.enabled = v;
    repo.setSetting(_kHaptics, '$v');
    notifyListeners();
  }

  set incomingHaptics(bool v) {
    AppHaptics.incomingEnabled = v;
    repo.setSetting(_kIncoming, '$v');
    notifyListeners();
  }
}
