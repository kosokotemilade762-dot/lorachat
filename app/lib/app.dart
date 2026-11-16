import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'settings/app_settings.dart';
import 'theme/app_theme.dart';
import 'ui/screens/app_shell.dart';
import 'ui/screens/onboarding_screen.dart';

/// Lets code outside the widget tree (notification taps) navigate.
final appNavigatorKey = GlobalKey<NavigatorState>();

class LoRaChatApp extends StatelessWidget {
  const LoRaChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = AppTheme.dark();
    final onboarded = context.select<AppSettings, bool>((s) => s.hasNickname);
    return MaterialApp(
      title: 'LoRaChat',
      navigatorKey: appNavigatorKey,
      debugShowCheckedModeBanner: false,
      theme: theme,
      darkTheme: theme,
      themeMode: ThemeMode.dark,
      home: onboarded ? const AppShell() : const OnboardingScreen(),
    );
  }
}
