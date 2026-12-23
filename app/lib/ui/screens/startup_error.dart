import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';

/// Shown instead of the app when the keys or the chat history can't be opened
/// (the phone's secure storage was busy or locked, for example).
class StartupErrorApp extends StatefulWidget {
  const StartupErrorApp({
    super.key,
    required this.error,
    required this.onRetry,
  });
  final String error;
  final Future<void> Function() onRetry;

  @override
  State<StartupErrorApp> createState() => _StartupErrorAppState();
}

class _StartupErrorAppState extends State<StartupErrorApp> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSizes.gapLarge),
            child: Column(
              children: [
                Text(
                  "LoRaChat couldn't open your chats",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textPrimary, fontSize: 22),
                ),
                const SizedBox(height: AppSizes.gap),
                Text(
                  'Nothing was deleted. Try again, or restart your phone if it '
                  'keeps happening. Do not uninstall the app: that would '
                  'delete your chats.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: AppSizes.gapLarge),
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          await widget.onRetry();
                          if (mounted) setState(() => _busy = false);
                        },
                  child: Text(_busy ? 'Trying…' : 'Try again'),
                ),
                const SizedBox(height: AppSizes.gapLarge),
                Text(
                  widget.error,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
