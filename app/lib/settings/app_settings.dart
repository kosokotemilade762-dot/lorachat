import 'package:flutter/foundation.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../notify/message_notifier.dart';
import '../storage/chat_repository.dart';
import '../theme/app_haptics.dart';

/// User preferences, saved in the chat repository's settings table.
class AppSettings extends ChangeNotifier {
  AppSettings({
    required this.repo,
    required this.store,
    required this.service,
    required this.notifier,
  });

  final ChatRepository repo;
  final ChatStore store;
  final ChatService service;
  final MessageNotifier notifier;

  static const _kNickname = 'nickname';
  static const _kHaptics = 'haptics';
  static const _kIncoming = 'incoming_haptics';
  static const _kNotify = 'notifications';
  static const _kNotifyMesh = 'notifications_mesh';
  static const _kMapRadar = 'map_radar';
  static const _kTutorial = 'tutorial_done';

  bool _tutorialDone = false;

  /// The first-run tour was finished or skipped. People who already had a
  /// nickname before the tour existed skip it (they can replay it in Settings).
  bool get tutorialDone => _tutorialDone || hasNickname;

  Future<void> finishTutorial() async {
    _tutorialDone = true;
    notifyListeners();
    await repo.setSetting(_kTutorial, 'true');
  }

  /// Old builds' saved choice of the demo board. Demo mode is gone from
  /// phones (DECISIONS #68); the key is only reset by the one-time clean-up.
  static const demoModeKey = 'demo_mode';

  bool _mapRadar = false;

  /// Map tab shows the radar (no map tiles) instead of the street map.
  bool get mapRadar => _mapRadar;
  set mapRadar(bool v) {
    _mapRadar = v;
    repo.setSetting(_kMapRadar, '$v');
    notifyListeners();
  }

  void load(Map<String, String> saved) {
    AppHaptics.enabled = saved[_kHaptics] != 'false';
    AppHaptics.incomingEnabled = saved[_kIncoming] != 'false';
    notifier.enabled = saved[_kNotify] != 'false';
    notifier.meshEnabled = saved[_kNotifyMesh] == 'true';
    _mapRadar = saved[_kMapRadar] == 'true';
    _tutorialDone = saved[_kTutorial] == 'true';
  }

  bool get notifications => notifier.enabled;
  bool get meshNotifications => notifier.meshEnabled;

  set notifications(bool v) {
    notifier.enabled = v;
    repo.setSetting(_kNotify, '$v');
    if (v) notifier.requestPermission();
    notifyListeners();
  }

  /// #mesh is the busy public room, so its notifications are off by default.
  set meshNotifications(bool v) {
    notifier.meshEnabled = v;
    repo.setSetting(_kNotifyMesh, '$v');
    notifyListeners();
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
