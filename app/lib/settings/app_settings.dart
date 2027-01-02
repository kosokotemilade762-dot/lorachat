import 'package:flutter/foundation.dart';

import '../chat/chat_service.dart';
import '../chat/chat_store.dart';
import '../link/background_keeper.dart';
import '../link/mesh_bridge.dart';
import '../link/switchable_node_link.dart';
import '../notify/message_notifier.dart';
import '../net/internet_link.dart';
import '../notify/screen_privacy.dart';
import '../storage/chat_repository.dart';
import '../theme/app_haptics.dart';

/// Settings → Appearance (DECISIONS #90). New installs start on dark.
enum ThemeChoice {
  system('Same as the phone'),
  light('Light'),
  dark('Dark');

  const ThemeChoice(this.label);
  final String label;
}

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
  static const _kMapRadar = 'map_radar';
  static const _kTutorial = 'tutorial_seen';
  static const _kTheme = 'theme';
  static const _kReduceGlass = 'reduce_glass';
  static const _kWidgetText = 'widget_text';
  static const _kHideText = 'notifications_hide_text';
  static const _kPrivateScreen = 'private_screen';

  ThemeChoice _theme = ThemeChoice.dark;
  ThemeChoice get theme => _theme;
  set theme(ThemeChoice v) {
    _theme = v;
    repo.setSetting(_kTheme, v.name);
    notifyListeners();
  }

  bool _widgetText = false;

  /// Home Screen widgets show message text, not only names and counts.
  bool get widgetText => _widgetText;
  set widgetText(bool v) {
    _widgetText = v;
    repo.setSetting(_kWidgetText, '$v');
    notifyListeners();
  }

  bool get hideNotificationText => notifier.hideText;
  set hideNotificationText(bool v) {
    notifier.hideText = v;
    repo.setSetting(_kHideText, '$v');
    notifyListeners();
  }

  static const keepConnectedKey = 'keep_connected';

  /// Set at start-up; null where the phone does this by itself.
  BackgroundKeeper? keeper;

  /// The board stays connected with the screen off (Android).
  bool get keepConnected => keeper?.enabled ?? false;
  set keepConnected(bool v) {
    keeper?.enabled = v;
    repo.setSetting(keepConnectedKey, '$v');
    notifyListeners();
  }

  static const helpNearbyKey = 'help_nearby';

  /// Phones without a board reach LoRa through this one (DECISIONS #118).
  bool get helpNearby => _bridge?.enabled ?? false;
  set helpNearby(bool v) {
    _bridge?.enabled = v;
    repo.setSetting(helpNearbyKey, '$v');
    notifyListeners();
  }

  MeshBridge? get _bridge => switch (service.link) {
    final SwitchableNodeLink l => l.bridge,
    _ => null,
  };

  /// Whether this phone can do that at all (not in the web preview).
  bool get canHelpNearby => _bridge != null;

  static const internetKey = 'internet';

  /// Null where there is none (the web preview).
  InternetLink? get _internet => service.internet;
  bool get canUseInternet => _internet != null;
  bool? _useInternet;

  /// On for everyone, but not before they have been told (DECISIONS #135):
  /// a relay sees the phone's address.
  bool get tellAboutInternet =>
      canUseInternet && _useInternet == null && !service.link.isDemo;

  /// The demo people aren't on the internet.
  void _applyInternet() => (_useInternet ?? false) && !service.link.isDemo
      ? _internet?.start()
      : _internet?.stop();

  bool get internet => _useInternet ?? true;
  set internet(bool v) {
    _useInternet = v;
    _applyInternet();
    repo.setSetting(internetKey, '$v');
    notifyListeners();
  }

  static const helpFriendsKey = 'help_friends';

  /// Groups of yours reach friends by radio and internet through this phone.
  bool get helpFriends => service.helpFriends;
  set helpFriends(bool v) {
    service.helpFriends = v;
    repo.setSetting(helpFriendsKey, '$v');
    notifyListeners();
  }

  bool _privateScreen = false;

  /// No screenshots, and blank in the app switcher (Android).
  bool get privateScreen => _privateScreen;
  set privateScreen(bool v) {
    _privateScreen = v;
    ScreenPrivacy.set(private: v);
    repo.setSetting(_kPrivateScreen, '$v');
    notifyListeners();
  }

  bool _reduceGlass = false;

  /// Solid bars and sheets instead of glass.
  bool get reduceGlass => _reduceGlass;
  set reduceGlass(bool v) {
    _reduceGlass = v;
    repo.setSetting(_kReduceGlass, '$v');
    notifyListeners();
  }

  /// Saved choice: demo board instead of the real one (Board tab).
  static const demoModeKey = 'demo_mode';

  /// Switches between the real board and the demo board (DECISIONS #63).
  /// Returns why it can't right now, or null.
  Future<String?> setDemoMode(bool v) async {
    final link = service.link;
    if (link is! SwitchableNodeLink) return null;
    final blocked = blocksBoardSwitch?.call();
    if (blocked != null) return blocked;
    await link.setUseDemo(v);
    _applyInternet();
    await repo.setSetting(demoModeKey, '$v');
    notifyListeners();
    return null;
  }

  /// Set at start-up (LocationService.blocksBoardSwitch).
  String? Function()? blocksBoardSwitch;

  bool _tutorialSeen = false;

  /// The first-run tutorial has been shown (or skipped). Saved.
  bool get tutorialSeen => _tutorialSeen;

  Future<void> markTutorialSeen() async {
    _tutorialSeen = true;
    notifyListeners();
    await repo.setSetting(_kTutorial, 'true');
  }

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
    _mapRadar = saved[_kMapRadar] == 'true';
    _theme = ThemeChoice.values.asNameMap()[saved[_kTheme]] ?? ThemeChoice.dark;
    _reduceGlass = saved[_kReduceGlass] == 'true';
    _widgetText = saved[_kWidgetText] == 'true';
    _tutorialSeen = saved[_kTutorial] == 'true';
    notifier.hideText = saved[_kHideText] == 'true';
    _privateScreen = saved[_kPrivateScreen] == 'true';
    if (_privateScreen) ScreenPrivacy.set(private: true);
    _bridge?.enabled = saved[helpNearbyKey] != 'false';
    _useInternet = switch (saved[internetKey]) {
      'true' => true,
      'false' => false,
      _ => null,
    };
    service.helpFriends = saved[helpFriendsKey] != 'false';
    _applyInternet();
  }

  bool get notifications => notifier.enabled;

  set notifications(bool v) {
    notifier.enabled = v;
    repo.setSetting(_kNotify, '$v');
    if (v) notifier.requestPermission();
    notifyListeners();
  }

  String get nickname => store.me.nickname;
  bool get hasNickname => nickname.isNotEmpty;
  bool get haptics => AppHaptics.enabled;
  bool get incomingHaptics => AppHaptics.incomingEnabled;

  /// Saves the nickname and re-announces it (PROTOCOL.md §5.6).
  /// Set by the first-run screen: the shell then opens the Board tab, starts
  /// scanning, and asks who to write to once a board connects (fix 1). Not saved.
  bool quickStart = false;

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
