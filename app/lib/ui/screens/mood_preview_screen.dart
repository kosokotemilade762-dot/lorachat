import 'package:flutter/material.dart';

import '../../mood/mood.dart';
import '../../profile/avatar_code.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/avatar_art.dart';
import '../widgets/mood_ring.dart';

/// Every mood ring with made-up people, to judge the look (docs/design/moods.md,
/// step 1). Nothing here is sent or saved.
class MoodPreviewScreen extends StatefulWidget {
  const MoodPreviewScreen({super.key});

  @override
  State<MoodPreviewScreen> createState() => _MoodPreviewScreenState();
}

class _MoodPreviewScreenState extends State<MoodPreviewScreen> {
  static const _own = Mood.custom(
    ownLabel: 'Dancing',
    color: MoodKind.needABreak,
    symbol: MoodKind.hyped,
  );
  static final _moods = [for (final k in MoodKind.values) Mood(k), _own];

  Mood? _mood = _moods.first;
  double _strength = 1;
  bool _still = false;

  Widget _picture(int id, double size) =>
      AvatarArt(avatar: AvatarCode.fromUserId(id), size: size);

  void _pick(Mood? m) {
    AppHaptics.selection();
    setState(() => _mood = m);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        disableAnimations: media.disableAnimations || _still,
      ),
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: Icon(AppIcons.back, size: AppSizes.icon),
          ),
          title: const Text('Mood rings'),
        ),
        body: _list(Theme.of(context).textTheme),
      ),
    );
  }

  Widget _list(TextTheme text) {
    final quiet = text.bodyMedium?.copyWith(color: AppColors.textSecondary);
    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(0, 24, 0, 10),
      child: Text(
        s,
        style: text.titleMedium?.copyWith(color: AppColors.accent),
      ),
    );
    return ListView(
      padding: const EdgeInsets.all(AppSizes.pagePadding),
      children: [
        Text('A preview with made-up people. Nothing is sent.', style: quiet),
        const SizedBox(height: AppSizes.gapLarge * 2),
        Center(
          child: MoodRing(
            mood: _mood,
            size: AppSizes.avatarProfile,
            motion: RingMotion.always,
            strength: _strength,
            child: _picture(7, AppSizes.avatarProfile),
          ),
        ),
        const SizedBox(height: AppSizes.gapLarge * 1.5),
        Text(
          _mood?.label ?? 'No mood',
          textAlign: TextAlign.center,
          style: text.titleLarge,
        ),
        Row(
          children: [
            Text('2 h old', style: quiet),
            Expanded(
              child: Slider(
                value: _strength,
                semanticFormatterCallback: (v) =>
                    '${(v * 100).round()} percent bright',
                onChanged: (v) => setState(() => _strength = v),
              ),
            ),
            Text('New', style: quiet),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Keep rings still'),
          subtitle: const Text('As with Reduce Motion'),
          value: _still,
          onChanged: (v) {
            AppHaptics.selection();
            setState(() => _still = v);
          },
        ),
        heading('Tap one'),
        Wrap(
          spacing: AppSizes.gap,
          runSpacing: AppSizes.gapLarge,
          alignment: WrapAlignment.center,
          children: [
            for (final m in _moods) _choice(m, text),
          ],
        ),
        Center(
          child: TextButton(
            onPressed: _mood == null ? null : () => _pick(null),
            child: const Text('Clear mood'),
          ),
        ),
        heading('Top of a chat: one turn, then still'),
        Row(
          children: [
            MoodRing(
              mood: _mood,
              size: AppSizes.avatarSmall,
              motion: RingMotion.once,
              strength: _strength,
              child: _picture(7, AppSizes.avatarSmall),
            ),
            const SizedBox(width: AppSizes.gapLarge),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Ada', style: text.titleMedium),
                  if (_mood != null) Text(_mood!.label, style: quiet),
                ],
              ),
            ),
          ],
        ),
        heading('Chat list: still'),
        for (final (i, name) in const ['Ada', 'Sam', 'Zoë', 'Noor'].indexed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            // Ada has the mood you tap, Noor has none.
            leading: MoodRing(
              mood: switch (i) {
                0 => _mood,
                3 => null,
                _ => _moods[i * 4],
              },
              size: AppSizes.avatar,
              strength: i == 0 ? _strength : 1,
              child: _picture(7 + i * 31, AppSizes.avatar),
            ),
            title: Text(name),
            subtitle: const Text('see you at gate C'),
          ),
      ],
    );
  }

  Widget _choice(Mood m, TextTheme text) => Semantics(
    button: true,
    selected: m == _mood,
    label: m.label,
    excludeSemantics: true,
    onTap: () => _pick(m),
    child: InkWell(
      onTap: () => _pick(m),
      borderRadius: BorderRadius.circular(AppSizes.radius),
      child: SizedBox(
        // Wider with large text, so a name isn't broken inside a word.
        width: 104 * MediaQuery.textScalerOf(context).scale(16) / 16,
        child: Column(
          children: [
            const SizedBox(height: AppSizes.gap),
            MoodRing(
              mood: m,
              size: AppSizes.avatarPicker,
              child: _picture(
                _moods.indexOf(m) * 17 + 3,
                AppSizes.avatarPicker,
              ),
            ),
            const SizedBox(height: AppSizes.gap + 4),
            Text(
              m.label,
              textAlign: TextAlign.center,
              style: text.labelLarge?.copyWith(
                fontWeight: m == _mood ? FontWeight.w700 : null,
                color: m == _mood ? AppColors.accent : AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: AppSizes.gap),
          ],
        ),
      ),
    ),
  );
}
