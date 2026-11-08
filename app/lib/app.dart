import 'package:flutter/material.dart';

import 'theme/app_theme.dart';
import 'ui/screens/app_shell.dart';

class LoRaChatApp extends StatelessWidget {
  const LoRaChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = AppTheme.dark();
    return MaterialApp(
      title: 'LoRaChat',
      debugShowCheckedModeBanner: false,
      theme: theme,
      darkTheme: theme,
      themeMode: ThemeMode.dark,
      home: const AppShell(),
    );
  }
}
