import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'settings/app_settings.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'ui/screens/app_shell.dart';
import 'ui/screens/onboarding_screen.dart';
import 'ui/screens/tutorial_screen.dart';

/// Lets code outside the widget tree (notification taps) navigate.
final appNavigatorKey = GlobalKey<NavigatorState>();

class LoRaChatApp extends StatefulWidget {
  const LoRaChatApp({super.key});

  @override
  State<LoRaChatApp> createState() => _LoRaChatAppState();
}

class _LoRaChatAppState extends State<LoRaChatApp> with WidgetsBindingObserver {
  AppSettings? _settings;
  late ThemeData _theme;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_settings != null) return;
    WidgetsBinding.instance.addObserver(this);
    _settings = context.read<AppSettings>()..addListener(_syncTheme);
    AppColors.use(_wanted);
    _theme = AppTheme.current();
  }

  @override
  void dispose() {
    _settings?.removeListener(_syncTheme);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _syncTheme();

  /// MediaQuery doesn't report a change of the iPhone's Reduce Motion.
  @override
  void didChangeAccessibilityFeatures() => setState(() {});

  /// The iPhone's Reduce Motion is a separate flag that MediaQuery leaves out.
  /// Added here, so AppMotion.reduced sees it on every screen.
  Widget _withReduceMotion(BuildContext context, Widget? child) {
    final media = MediaQuery.of(context);
    final features = View.of(context).platformDispatcher.accessibilityFeatures;
    return MediaQuery(
      data: media.copyWith(
        disableAnimations: media.disableAnimations || features.reduceMotion,
      ),
      child: child!,
    );
  }

  AppPalette get _wanted => switch (_settings!.theme) {
    ThemeChoice.dark => AppPalette.dark,
    ThemeChoice.light => AppPalette.light,
    ThemeChoice.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.light
          ? AppPalette.light
          : AppPalette.dark,
  };

  /// Switches every color at once. Widgets read AppColors directly, so the
  /// whole tree is rebuilt (its state, like an open chat, is kept).
  void _syncTheme() {
    final want = _wanted;
    if (!mounted || identical(want, AppColors.palette)) return;
    AppColors.use(want);
    setState(() => _theme = AppTheme.current());
    void rebuild(Element e) {
      e.markNeedsBuild();
      if (e is RenderObjectElement) e.renderObject.markNeedsPaint();
      e.visitChildren(rebuild);
    }

    context.visitChildElements(rebuild);
  }

  @override
  Widget build(BuildContext context) {
    final onboarded = context.select<AppSettings, bool>((s) => s.hasNickname);
    // Brand-new installs see the tutorial once, before choosing a nickname.
    final tutorialSeen = context.select<AppSettings, bool>(
      (s) => s.tutorialSeen,
    );
    return MaterialApp(
      title: 'LoRaChat',
      navigatorKey: appNavigatorKey,
      debugShowCheckedModeBanner: false,
      theme: _theme,
      builder: _withReduceMotion,
      home: onboarded
          ? const AppShell()
          : tutorialSeen
          ? const OnboardingScreen()
          : const TutorialScreen(),
    );
  }
}
