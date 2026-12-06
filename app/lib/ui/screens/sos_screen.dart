import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../location/location_service.dart';
import '../../protocol/payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../routes.dart';
import '../widgets/composer.dart';
import '../widgets/location_marks.dart';
import '../widgets/screen_header.dart';
import 'thread_screen.dart';

/// Your SOS while it's on: what's been sent, an optional note, and
/// "I'm safe" to cancel it.
class SosScreen extends StatefulWidget {
  const SosScreen({super.key});

  @override
  State<SosScreen> createState() => _SosScreenState();
}

class _SosScreenState extends State<SosScreen> {
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _note.text = context.read<LocationService>().sos?.note ?? '';
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _safe() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Cancel your SOS?"),
        content: const Text("Everyone nearby will be told you're safe now."),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(false),
            child: const Text('Keep it on'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text("I'm safe"),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    AppHaptics.selection();
    await context.read<LocationService>().cancelSos();
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final loc = context.watch<LocationService>();
    final s = loc.sos;
    final fix = loc.fix;

    if (s == null) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              const ScreenHeader(title: 'SOS'),
              Expanded(
                child: Center(
                  child: Text(
                    "SOS is off. You're marked safe.",
                    style: text.titleMedium,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final status = s.lastError != null
        ? 'Not sent yet: ${s.lastError}. It keeps trying every minute.'
        : s.sent == 0
        ? 'Sending…'
        : 'Sent to everyone nearby ${s.sent}× · repeats every minute';
    final position = fix == null
        ? 'Waiting for GPS: sending without your position for now'
        : loc.usingDemoPosition
        ? 'With your demo position'
        : 'With your position (±${fix.accuracyM.round()} m)';

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'SOS'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                children: [
                  Center(
                    child: SosPulse(
                      child: Container(
                        width: AppSizes.sosButton,
                        height: AppSizes.sosButton,
                        decoration: const BoxDecoration(
                          color: AppColors.sos,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          AppIcons.sos,
                          size: AppSizes.icon * 1.6,
                          color: AppColors.onSos,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge + AppSizes.gap),
                  Text(
                    'Your SOS is on',
                    textAlign: TextAlign.center,
                    style: text.headlineSmall?.copyWith(color: AppColors.sos),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Text(
                    status,
                    textAlign: TextAlign.center,
                    style: text.bodyLarge?.copyWith(
                      color: s.lastError != null
                          ? AppColors.warning
                          : AppColors.textPrimary,
                    ),
                  ),
                  Text(
                    position,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge + AppSizes.gap),
                  TextField(
                    controller: _note,
                    maxLines: 2,
                    inputFormatters: [
                      Utf8LengthLimitingFormatter(maxSosNoteBytes),
                    ],
                    decoration: const InputDecoration(
                      labelText: "What's wrong? (optional)",
                      hintText: 'twisted ankle by gate C',
                    ),
                    onSubmitted: (v) => loc.setSosNote(v.trim()),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () {
                        AppHaptics.selection();
                        FocusScope.of(context).unfocus();
                        loc.setSosNote(_note.text.trim());
                      },
                      child: Text(
                        utf8.encode(_note.text.trim()).isEmpty
                            ? 'Send without a note'
                            : 'Send note',
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      slideRoute<void>(
                        const ThreadScreen(
                          conversationId: ChatService.meshRoomId,
                        ),
                      ),
                    ),
                    icon: Icon(AppIcons.chats(), size: AppSizes.icon),
                    label: const Text('See replies in #mesh'),
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.success,
                      foregroundColor: AppColors.textOnAccent,
                      minimumSize: const Size.fromHeight(
                        AppSizes.minTapTarget + 8,
                      ),
                    ),
                    onPressed: _safe,
                    child: const Text("I'm safe: cancel SOS"),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
