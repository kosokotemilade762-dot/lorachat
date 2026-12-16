import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/random_nickname.dart';
import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_sizes.dart';
import '../widgets/mascot_view.dart';
import '../widgets/nickname_field.dart';

/// First run (fix 1): a random nickname is already filled in, so one tap on
/// "Find my board" is enough: it saves the name, opens the Board tab and starts
/// scanning; tapping your board connects and opens #mesh (3 taps to a sent
/// message). The identity key was already created silently.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _name = TextEditingController(text: randomNickname());

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    if (_name.text.trim().isEmpty) return;
    AppHaptics.connected();
    final settings = context.read<AppSettings>()..quickStart = true;
    await settings.setNickname(_name.text);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSizes.pagePadding + 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MascotView(pose: MascotPose.searching),
                const SizedBox(height: 28),
                Text(
                  'Hi! People nearby will see you as',
                  textAlign: TextAlign.center,
                  style: text.titleLarge,
                ),
                const SizedBox(height: AppSizes.gap),
                Text(
                  'Keep it or type your own. You can change it later.',
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 24),
                NicknameField(controller: _name, onSubmitted: (_) => _done()),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _name.text.trim().isEmpty ? null : _done,
                  child: const Text('Find my board'),
                ),
                const SizedBox(height: AppSizes.gap),
                Text(
                  'Turn your LoRaChat board on and keep it close.',
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
