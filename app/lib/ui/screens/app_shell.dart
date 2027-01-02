import 'dart:async';

import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../../app.dart';
import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../home_widgets/home_widgets.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../net/internet_link.dart';
import '../../notify/message_notifier.dart';
import '../../notify/sos_permission.dart';
import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../routes.dart';
import '../widgets/app_tab_bar.dart';
import '../widgets/celebration_overlay.dart';
import '../widgets/internet_notice.dart';
import '../widgets/phone_offer_card.dart';
import '../widgets/sos_alert.dart';
import '../widgets/sos_banner.dart';
import '../widgets/status_bar.dart';
import 'board_screen.dart';
import 'chats_screen.dart';
import 'find_screen.dart';
import 'group_sos_sheet.dart';
import 'map_screen.dart';
import 'new_message_sheet.dart';
import 'people_screen.dart';
import 'settings_screen.dart';
import 'thread_screen.dart';

/// Root layout: status bar on top, tab content, tab bar at the bottom.
/// Also the single place where chat/link events turn into haptics.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  static const chatsTab = 0;
  static const peopleTab = 1;
  static const mapTab = 2;
  static const boardTab = 3;
  static const settingsTab = 4;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _tab = AppShell.chatsTab;
  OverlayEntry? _celebration;
  StreamSubscription<ChatEvent>? _events;
  NodeLink? _link;
  LinkState _lastLinkState = LinkState.idle;
  MessageNotifier? _notifier;
  ChatStore? _store;
  OverlayEntry? _sosAlert;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _events ??= context.read<ChatStore>().events.listen(_onChatEvent);
    if (_store == null) {
      _store = context.read<ChatStore>()..addListener(_onStoreChanged);
      // An SOS may already be waiting (e.g. the app was opened from its
      // notification).
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSosAlert());
    }
    if (_notifier == null) {
      _notifier = context.read<MessageNotifier>();
      // After onboarding, so the permission prompt has some context.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notifier!.attachNavigator(_openConversation);
        _notifier!.requestPermission();
        HomeWidgets.onOpen(_openWidgetRoute);
      });
    }
    if (_link == null) {
      _link = context.read<NodeLink>()..addListener(_onLinkChanged);
      _lastLinkState = _link!.state;
      WidgetsBinding.instance.addObserver(this);
      final settings = context.read<AppSettings>();
      if (settings.quickStart) {
        // Just onboarded (fix 1): straight to finding the board.
        settings.quickStart = false;
        _offerChatOnConnect = true;
        _tab = AppShell.boardTab;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _link!.state == LinkState.idle) _link!.startScan();
        });
      }
    }
  }

  /// Ask who to write to as soon as the first board connects (first run).
  bool _offerChatOnConnect = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in the foreground: retry a dropped board now (fix 3).
    if (state == AppLifecycleState.resumed) {
      _link?.onAppResumed();
      context.read<InternetLink?>()?.onAppResumed();
      // People who joined while the app was away can find us (DECISIONS #88).
      context.read<ChatService>().announceIfStale();
      context.read<LocationService>().onAppResumed();
    }
  }

  @override
  void dispose() {
    _store?.removeListener(_onStoreChanged);
    _sosAlert?.remove();
    _sosAlert = null;
    _events?.cancel();
    _notifier?.onOpen = null;
    _endCelebration();
    _link?.removeListener(_onLinkChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// A notification was tapped: show that conversation (replacing any open one).
  void _openConversation(String conversationId) {
    final nav = appNavigatorKey.currentState;
    if (nav == null || !mounted) return;
    nav.popUntil((r) => r.isFirst);
    setState(() => _tab = AppShell.chatsTab);
    nav.push(slideRoute<void>(ThreadScreen(conversationId: conversationId)));
  }

  /// A Home Screen widget was tapped (DECISIONS #94).
  void _openWidgetRoute(String route) {
    if (!mounted) return;
    const chat = 'chat:';
    if (route.startsWith(chat)) {
      final id = route.substring(chat.length);
      if (_store?.conversation(id) != null) return _openConversation(id);
    }
    appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
    setState(
      () => _tab = switch (route) {
        'board' => AppShell.boardTab,
        'sos' => AppShell.mapTab,
        _ => AppShell.chatsTab,
      },
    );
    if (route == 'sos') startPublicSos(context);
  }

  void _onChatEvent(ChatEvent e) {
    final muted = _notifier?.isMuted(e.conversationId) ?? false;
    switch (e.kind) {
      case ChatEventKind.incoming:
      case ChatEventKind.meetUp:
        // In the background the notification does the buzzing.
        if (!muted && (_notifier?.inForeground ?? true)) AppHaptics.incoming();
      case ChatEventKind.reaction:
        if (!muted && (_notifier?.inForeground ?? true)) AppHaptics.reaction();
      case ChatEventKind.sos:
        // The full-screen SOS alert buzzes (and the notification, in the
        // background): see _syncSosAlert.
        break;
      case ChatEventKind.delivered:
        AppHaptics.delivered();
      case ChatEventKind.failed:
      case ChatEventKind.keyChanged:
        AppHaptics.failed();
      case ChatEventKind.firstSuccess:
        _celebrate();
      case ChatEventKind.sosSeen:
      case ChatEventKind.expired:
      case ChatEventKind.missed: // quiet: it is old news
        break;
    }
  }

  void _onStoreChanged() {
    // Never insert an overlay in the middle of a build.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSosAlert());
    } else {
      _syncSosAlert();
    }
  }

  /// Someone's SOS you haven't acknowledged takes over the screen, above any
  /// open screen, and buzzes until you tap "I see it" (DECISIONS #88).
  void _syncSosAlert() {
    final store = _store;
    if (!mounted || store == null) return;
    final want = store.unacknowledgedSos.isNotEmpty;
    if (want) _lockedAgain = false;
    if (want && _sosAlert == null) {
      final entry = OverlayEntry(
        builder: (_) => Positioned.fill(
          child: SosAlert(onFind: _findFromAlert, onMessage: _messageFromAlert),
        ),
      );
      _sosAlert = entry;
      Overlay.of(context, rootOverlay: true).insert(entry);
    } else if (!want) {
      _closeSosAlert();
    }
  }

  bool _lockedAgain = false;

  /// Locks the app again before the alert goes away, so whoever taps "I see
  /// it" on a locked phone doesn't end up in your chats.
  Future<void> _closeSosAlert() async {
    if (_sosAlert == null && _lockedAgain) return;
    _lockedAgain = true;
    final alert = _sosAlert;
    await SosPermission.alertGone();
    if (alert == null || _sosAlert != alert) return;
    if (_store?.unacknowledgedSos.isNotEmpty ?? false) return; // a new one
    alert.remove();
    _sosAlert = null;
  }

  void _findFromAlert(int userId) {
    if (mounted) openFind(context, userId);
  }

  void _messageFromAlert(int userId) {
    final store = _store;
    final peer = store?.peer(userId);
    if (peer != null) _openConversation(store!.ensureDirect(peer).id);
  }

  /// Shown in the root overlay so it appears above any open chat thread.
  void _celebrate() {
    if (!mounted || _celebration != null) return;
    final entry = OverlayEntry(
      builder: (_) =>
          Positioned.fill(child: CelebrationOverlay(onDone: _endCelebration)),
    );
    _celebration = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  void _endCelebration() {
    _celebration?.remove();
    _celebration = null;
  }

  bool _wasPhones = false;

  void _onLinkChanged() {
    final s = _link!.state;
    final phones = _link!.isPhones;
    if (_wasPhones && !phones && s == LinkState.connected) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Board connected. Back on LoRa.')),
      );
    }
    // Between the two the link is idle for a moment.
    if (phones || s != LinkState.idle) _wasPhones = phones;
    if (s == _lastLinkState) return;
    if (s == LinkState.connected) AppHaptics.connected();
    if (s == LinkState.connected && _offerChatOnConnect) {
      _offerChatOnConnect = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
        setState(() => _tab = AppShell.chatsTab);
        showNewMessageSheet(context);
      });
    }
    final dropped =
        s == LinkState.lost ||
        (s == LinkState.reconnecting && _lastLinkState == LinkState.connected);
    if (dropped) AppHaptics.disconnected();
    _lastLinkState = s;
  }

  void _select(int i) => setState(() => _tab = i);

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final now = context.read<NodeLink>().now();
    final unread = store.activeConversations.any(
      (c) => c.unread > 0 && !c.isMuted(now),
    );
    final keyWarning = store.peers.any(store.needsKeyCheck);
    final tabs = [
      AppTab(label: 'Chats', icon: AppIcons.chats, badge: unread ? 'Unread messages' : null),
      AppTab(
        label: 'People',
        icon: AppIcons.people,
        badge: keyWarning ? 'Someone has a new key' : null,
      ),
      AppTab(
        label: 'Map',
        icon: AppIcons.map,
        badge: store.activeSos.isNotEmpty ? 'Someone needs help' : null,
      ),
      const AppTab(label: 'Board', icon: AppIcons.board),
      const AppTab(label: 'Settings', icon: AppIcons.settings),
    ];
    final body = switch (_tab) {
      AppShell.chatsTab => ChatsScreen(
        onPairBoard: () => _select(AppShell.boardTab),
      ),
      AppShell.peopleTab => const PeopleScreen(),
      // The map runs on under the floating bar and keeps its buttons above it.
      AppShell.mapTab => const MapScreen(),
      AppShell.boardTab => const SafeArea(top: false, child: BoardScreen()),
      _ => const SettingsScreen(),
    };

    return Scaffold(
      // Lists scroll under the glass tab bar.
      extendBody: true,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const StatusBar(),
            const PhoneOfferCard(),
            const InternetNotice(),
            const SosBanner(),
            Expanded(
              child: PageTransitionSwitcher(
                duration: AppMotion.adaptive(context),
                transitionBuilder: (child, primary, secondary) =>
                    AppMotion.reduced(context)
                    ? ColoredBox(
                        color: AppColors.background,
                        child: FadeTransition(opacity: primary, child: child),
                      )
                    : FadeThroughTransition(
                      animation: primary,
                      secondaryAnimation: secondary,
                      fillColor: AppColors.background,
                      child: child,
                    ),
                // Own Material so list-row ripples show above the transition's fill.
                child: KeyedSubtree(
                  key: ValueKey(_tab),
                  child: Material(type: MaterialType.transparency, child: body),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: AppTabBar(
        tabs: tabs,
        index: _tab,
        onSelect: _select,
      ),
    );
  }
}
