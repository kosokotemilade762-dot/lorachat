import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../crypto/key_ring.dart';
import '../../demo/demo_world.dart';
import '../../home_widgets/home_widgets.dart';
import '../../link/switchable_node_link.dart';
import '../../map/tile_store.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../notify/sos_permission.dart';
import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../widgets/nickname_field.dart';
import '../routes.dart';
import 'blocked_screen.dart';
import 'chat_style_screen.dart';
import 'gallery_screen.dart';
import 'how_it_works_screen.dart';
import 'tutorial_screen.dart';
import 'my_code_screen.dart';
import 'my_profile_screen.dart';

const appVersion = '0.6.0';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    final link = context.watch<NodeLink>();
    final text = Theme.of(context).textTheme;

    Widget section(String title) => Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSizes.pagePadding,
        20,
        AppSizes.pagePadding,
        6,
      ),
      child: Text(
        title,
        style: text.labelLarge?.copyWith(color: AppColors.textSecondary),
      ),
    );
    Widget action(
      IconData icon,
      String title,
      VoidCallback? onTap, {
      String? subtitle,
      bool? enabled,
    }) => ListTile(
      minTileHeight: 60,
      enabled: enabled ?? onTap != null,
      leading: Icon(icon, size: AppSizes.icon),
      title: Text(title, style: text.bodyLarge),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
      onTap: onTap,
    );

    final demo = demoLinkOf(link);
    final connected = link.state == LinkState.connected;

    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSizes.pagePadding,
            12,
            AppSizes.pagePadding,
            0,
          ),
          child: Text('Settings', style: text.headlineSmall),
        ),
        section('You'),
        action(
          AppIcons.user,
          settings.nickname,
          () => _editNickname(context, settings),
          subtitle: 'Your nickname · tap to change',
        ),
        action(
          AppIcons.profile,
          'My profile',
          () =>
              Navigator.of(context)
                  .push(slideRoute<void>(const MyProfileScreen())),
          subtitle: 'Avatar, picture and bio',
        ),
        action(
          AppIcons.qrCode,
          'My code',
          () =>
              Navigator.of(context)
                  .push(slideRoute<void>(const MyCodeScreen())),
          subtitle:
              'Fingerprint ${context.read<KeyRing>().identity.fingerprintText(groups: 4)} …',
        ),
        section('Appearance'),
        action(
          settings.theme == ThemeChoice.light
              ? AppIcons.lightMode
              : AppIcons.darkMode,
          'Dark and light mode',
          () => _pickTheme(context, settings),
          subtitle: settings.theme.label,
        ),
        action(
          AppIcons.chatStyle,
          'Chat style',
          () =>
              Navigator.of(context)
                  .push(slideRoute<void>(const ChatStyleScreen())),
          subtitle: 'Background and bubble color for every chat',
        ),
        SwitchListTile(
          secondary: Icon(AppIcons.palette, size: AppSizes.icon),
          title: Text('Reduce glass', style: text.bodyLarge),
          subtitle: Text(
            'Solid bars and menus: easier to read, and lighter on the battery',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          value: settings.reduceGlass,
          onChanged: (v) {
            settings.reduceGlass = v;
            AppHaptics.selection();
          },
        ),
        section('Haptics'),
        SwitchListTile(
          secondary: Icon(AppIcons.vibrate, size: AppSizes.icon),
          title: Text('Tap and status haptics', style: text.bodyLarge),
          subtitle: Text(
            'Send, delivered, failed, connection',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          value: settings.haptics,
          onChanged: (v) {
            settings.haptics = v;
            AppHaptics.selection();
          },
        ),
        SwitchListTile(
          secondary: Icon(AppIcons.vibrate, size: AppSizes.icon),
          title: Text('Incoming message pulses', style: text.bodyLarge),
          subtitle: Text(
            'Strong double pulse you can feel in a pocket. Keep on at shows.',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          value: settings.incomingHaptics,
          onChanged: (v) {
            settings.incomingHaptics = v;
            AppHaptics.selection();
          },
        ),
        section('Notifications'),
        SwitchListTile(
          secondary: Icon(AppIcons.notification, size: AppSizes.icon),
          title: Text('Message notifications', style: text.bodyLarge),
          subtitle: Text(
            'Name and message on the lock screen. Reply right from the notification.',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          value: settings.notifications,
          onChanged: (v) {
            settings.notifications = v;
            AppHaptics.selection();
          },
        ),
        SwitchListTile(
          secondary: Icon(AppIcons.publicRoom, size: AppSizes.icon),
          title: Text('Notify for #mesh', style: text.bodyLarge),
          subtitle: Text(
            'The public room gets busy. Off by default.',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          value: settings.meshNotifications,
          onChanged: settings.notifications
              ? (v) {
                  settings.meshNotifications = v;
                  AppHaptics.selection();
                }
              : null,
        ),
        const _SosPermissionTile(),
        section('Privacy'),
        action(
          AppIcons.block,
          'Blocked people',
          () =>
              Navigator.of(context)
                  .push(slideRoute<void>(const BlockedScreen())),
          subtitle: switch (context
              .watch<ChatStore>()
              .blockedPeers
              .length) {
            0 => 'Nobody',
            1 => '1 person',
            final n => '$n people',
          },
        ),
        if (HomeWidgets.supported) ...[
          section('Home Screen widgets'),
          for (final k in HomeWidgetKind.values)
            action(
              switch (k) {
                HomeWidgetKind.unread => AppIcons.chats(),
                HomeWidgetKind.board => AppIcons.loraBoard,
                HomeWidgetKind.pinned => AppIcons.pin,
                HomeWidgetKind.sos => AppIcons.sos,
              },
              k.label,
              () => _addWidget(context, k),
              subtitle: k.about,
            ),
          SwitchListTile(
            secondary: Icon(AppIcons.show, size: AppSizes.icon),
            title: Text('Show message text', style: text.bodyLarge),
            subtitle: Text(
              'Off: widgets show names and counts. Anyone who sees your Home '
              'Screen can read them. Hidden and disappearing messages never '
              'show.',
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            value: settings.widgetText,
            onChanged: (v) {
              settings.widgetText = v;
              AppHaptics.selection();
            },
          ),
        ],
        section('Map'),
        _OfflineMapsTile(),
        const _LocationHistoryTile(),
        if (demo != null) ...[
          section('Demo controls'),
          action(
            AppIcons.sos,
            demo.sosRunning
                ? 'Simulate: Mia is safe'
                : 'Simulate: Mia sends an SOS',
            connected
                ? (demo.sosRunning ? demo.simulateSosSafe : demo.simulateSos)
                : null,
            subtitle:
                'A red banner appears on every tab; tap it to find her. '
                'Kofi shares a pin and Ada her live location by themselves.',
          ),
          action(
            AppIcons.sos,
            'Simulate: Kofi sends a private SOS',
            connected ? demo.simulateCrewSos : null,
            subtitle:
                'Join the room #crew first (password: backstage). He is safe '
                'again after 40 s.',
          ),
          action(
            AppIcons.notification,
            'Simulate: Ada messages you in 6 s',
            connected ? demo.simulateDmLater : null,
            subtitle:
                'Lock the phone or open another chat to see the notification, '
                'then reply from it',
          ),
          action(
            AppIcons.image,
            'Simulate: Ada sends you a thumbnail',
            connected ? demo.simulateImageLater : null,
            subtitle:
                'Open your chat with Ada and tap it to load (some chunks get '
                'lost on purpose, so you see it ask again)',
          ),
          action(
            AppIcons.bluetoothOff,
            'Simulate signal loss',
            connected ? demo.simulateSignalLoss : null,
            subtitle: 'Board walks out of Bluetooth range',
          ),
          action(
            AppIcons.battery(5),
            'Simulate low battery',
            connected ? demo.simulateLowBattery : null,
          ),
          action(
            AppIcons.chats(),
            'Simulate incoming message',
            connected ? demo.simulateIncoming : null,
            subtitle: 'Someone posts in #mesh',
          ),
          action(
            AppIcons.keyChanged,
            'Simulate: Ada gets a new key',
            connected ? demo.simulateKeyChange : null,
            subtitle:
                'As if she reinstalled the app. Message Ada first, '
                'so she is one of your contacts.',
          ),
          action(
            AppIcons.lock,
            'Demo password room',
            null,
            subtitle:
                'Join ${DemoWorld.crewRoom} with password "${DemoWorld.crewPassword}" '
                'to read Kofi and Mia\'s crew chat',
            enabled: true,
          ),
        ],
        section('Design'),
        action(AppIcons.palette, 'Design gallery', () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const GalleryScreen()),
          );
        }, subtitle: 'Every bubble state, empty state and indicator'),
        section('Help'),
        action(
          AppIcons.info,
          'How LoRaChat works',
          () =>
              Navigator.of(context)
                  .push(slideRoute<void>(const HowItWorksScreen())),
          subtitle: 'Rooms, ticks, urgent messages, map, your board',
        ),
        action(
          AppIcons.broadcast,
          'Replay the intro tutorial',
          () => Navigator.of(context).push(
            slideRoute<void>(const TutorialScreen(replay: true)),
          ),
          subtitle: 'The quick tour from the first time you opened the app',
        ),
        section('About'),
        action(
          AppIcons.info,
          'LoRaChat $appVersion',
          null,
          subtitle: demo != null
              ? 'Demo mode: simulated board and people. Messages are end-to-end encrypted.'
              : null,
          enabled: true,
        ),
      ],
    );
  }

  static Future<void> _pickTheme(BuildContext context, AppSettings settings) {
    AppHaptics.selection();
    return showGlassSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: RadioGroup<ThemeChoice>(
          groupValue: settings.theme,
          onChanged: (v) {
            if (v == null) return;
            AppHaptics.selection();
            Navigator.of(sheet).pop();
            settings.theme = v;
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final t in ThemeChoice.values)
                RadioListTile<ThemeChoice>(value: t, title: Text(t.label)),
            ],
          ),
        ),
      ),
    );
  }

  static Future<void> _editNickname(
    BuildContext context,
    AppSettings settings,
  ) => showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _NicknameSheet(settings: settings),
  );
}

/// Owns its text field, so the field lives until the sheet has closed.
class _NicknameSheet extends StatefulWidget {
  const _NicknameSheet({required this.settings});
  final AppSettings settings;

  @override
  State<_NicknameSheet> createState() => _NicknameSheetState();
}

class _NicknameSheetState extends State<_NicknameSheet> {
  late final _name = TextEditingController(text: widget.settings.nickname);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return;
    Navigator.of(context).pop();
    AppHaptics.selection();
    await widget.settings.setNickname(_name.text);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      AppSizes.pagePadding,
      0,
      AppSizes.pagePadding,
      AppSizes.pagePadding + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Your nickname', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: AppSizes.gapLarge),
        NicknameField(
          controller: _name,
          autofocus: true,
          onSubmitted: (_) => _save(),
        ),
        const SizedBox(height: AppSizes.gapLarge),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    ),
  );
}

/// Saved map areas: how much is stored, and a button to delete it.
Future<void> _addWidget(BuildContext context, HomeWidgetKind kind) async {
  final messenger = ScaffoldMessenger.of(context);
  AppHaptics.selection();
  if (await HomeWidgets.add(kind)) return; // Android asks where to put it
  messenger.showSnackBar(
    const SnackBar(
      content: Text(
        'Press and hold an empty spot on your Home Screen, tap Widgets, and '
        'look for LoRaChat.',
      ),
    ),
  );
}

/// Android 14+ only: shows while SOS alerts may not cover the lock screen.
class _SosPermissionTile extends StatefulWidget {
  const _SosPermissionTile();

  @override
  State<_SosPermissionTile> createState() => _SosPermissionTileState();
}

class _SosPermissionTileState extends State<_SosPermissionTile>
    with WidgetsBindingObserver {
  bool _allowed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check(); // back from settings
  }

  Future<void> _check() async {
    final ok = await SosPermission.allowed;
    if (mounted && ok != _allowed) setState(() => _allowed = ok);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_allowed) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    return ListTile(
      leading: Icon(
        AppIcons.sos,
        size: AppSizes.icon,
        color: AppColors.warning,
      ),
      title: Text('Let an SOS cover the lock screen', style: text.bodyLarge),
      subtitle: Text(
        "Android is blocking full-screen alerts, so a friend's SOS would "
        'only show as a notification. Tap to allow it.',
        style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
      ),
      onTap: SosPermission.openSettings,
    );
  }
}

class _OfflineMapsTile extends StatefulWidget {
  @override
  State<_OfflineMapsTile> createState() => _OfflineMapsTileState();
}

class _OfflineMapsTileState extends State<_OfflineMapsTile> {
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final tiles = context.read<TileStore>();
    final n = tiles.savedTiles;
    final mb = (tiles.savedBytes / (1024 * 1024)).toStringAsFixed(1);
    return ListTile(
      leading: Icon(AppIcons.map(), size: AppSizes.icon),
      title: Text('Offline maps', style: text.bodyLarge),
      subtitle: Text(
        !tiles.canDownload
            ? 'Not available in the web preview'
            : n == 0
            ? 'None saved. On the Map tab, tap the download button while online.'
            : '$n map tiles saved ($mb MB)',
        style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
      ),
      trailing: n == 0
          ? null
          : IconButton(
              tooltip: 'Delete offline maps',
              onPressed: () async {
                AppHaptics.selection();
                await tiles.clear();
                if (mounted) setState(() {});
              },
              icon: Icon(AppIcons.delete, size: AppSizes.icon),
            ),
    );
  }
}

/// How long shared positions stay on this phone (DECISIONS #66).
class _LocationHistoryTile extends StatelessWidget {
  const _LocationHistoryTile();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final loc = context.watch<LocationService>();
    return ListTile(
      leading: Icon(AppIcons.timer, size: AppSizes.icon),
      title: Text('Location history', style: text.bodyLarge),
      subtitle: Text(
        loc.history == LocationHistory.forever
            ? 'Shared positions are kept'
            : 'Positions are deleted from this phone after '
                  '${loc.history.label}. Running shares and SOS are kept.',
        style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
      ),
      trailing: Text(loc.history.label, style: text.labelLarge),
      onTap: () => _pick(context, loc),
    );
  }

  Future<void> _pick(BuildContext context, LocationService loc) {
    AppHaptics.selection();
    return showGlassSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: RadioGroup<LocationHistory>(
          groupValue: loc.history,
          onChanged: (v) {
            if (v == null) return;
            AppHaptics.selection();
            loc.setHistory(v);
            Navigator.of(sheet).pop();
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final h in LocationHistory.values)
                RadioListTile<LocationHistory>(
                  value: h,
                  title: Text(
                    h == LocationHistory.forever ? 'Keep them' : h.label,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
