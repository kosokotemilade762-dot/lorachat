import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../crypto/key_ring.dart';
import '../../home_widgets/home_widgets.dart';
import '../../link/switchable_node_link.dart';
import '../../map/tile_store.dart';
import '../../link/node_link.dart';
import '../../location/location_service.dart';
import '../../notify/screen_privacy.dart';
import '../../notify/sos_permission.dart';
import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../widgets/nickname_field.dart';
import '../widgets/settings_rows.dart';
import '../routes.dart';
import 'blocked_screen.dart';
import 'chat_style_screen.dart';
import 'demo_controls.dart';
import 'gallery_screen.dart';
import 'how_it_works_screen.dart';
import 'phone_mode_help_screen.dart';
import 'tutorial_screen.dart';
import 'my_code_screen.dart';
import 'my_profile_screen.dart';

const appVersion = '0.7.0';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    final link = context.watch<NodeLink>();
    final text = Theme.of(context).textTheme;

    final demo = demoLinkOf(link);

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
        ..._you(context, settings),
        ..._appearance(context, settings),
        ..._haptics(context, settings),
        ..._notifications(context, settings),
        if (settings.canUseInternet) ..._internet(context, settings),
        ..._privacy(context, settings),
        if (HomeWidgets.supported) ..._homeWidgets(context, settings),
        const SettingsHeading('Map'),
        _OfflineMapsTile(),
        const _LocationHistoryTile(),
        if (demo != null)
          ...demoControls(demo, connected: link.state == LinkState.connected),
        ..._help(context, isDemo: demo != null),
      ],
    );
  }

  List<Widget> _you(BuildContext context, AppSettings settings) {
    return [
      const SettingsHeading('You'),
      SettingsAction(
        AppIcons.user,
        settings.nickname,
        () => _editNickname(context, settings),
        subtitle: 'Your nickname · tap to change',
      ),
      SettingsAction(
        AppIcons.profile,
        'My profile',
        () =>
            Navigator.of(context)
                .push(slideRoute<void>(const MyProfileScreen())),
        subtitle: 'Avatar, picture and bio',
      ),
      SettingsAction(
        AppIcons.qrCode,
        'My code',
        () =>
            Navigator.of(context).push(slideRoute<void>(const MyCodeScreen())),
        subtitle:
            'Fingerprint ${context.read<KeyRing>().identity.fingerprintText(groups: 4)} …',
      ),
    ];
  }

  List<Widget> _appearance(BuildContext context, AppSettings settings) {
    final text = Theme.of(context).textTheme;
    return [
      const SettingsHeading('Appearance'),
      SettingsAction(
        settings.theme == ThemeChoice.light
            ? AppIcons.lightMode
            : AppIcons.darkMode,
        'Dark and light mode',
        () => _pickTheme(context, settings),
        subtitle: settings.theme.label,
      ),
      SettingsAction(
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
    ];
  }

  List<Widget> _haptics(BuildContext context, AppSettings settings) {
    final text = Theme.of(context).textTheme;
    return [
      const SettingsHeading('Haptics'),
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
    ];
  }

  List<Widget> _notifications(BuildContext context, AppSettings settings) {
    final text = Theme.of(context).textTheme;
    return [
      const SettingsHeading('Notifications'),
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
        secondary: Icon(AppIcons.hide, size: AppSizes.icon),
        title: Text('Hide message text', style: text.bodyLarge),
        subtitle: Text(
          'Notifications say who wrote, not what. An SOS always shows.',
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        value: settings.hideNotificationText,
        onChanged: settings.notifications
            ? (v) {
                settings.hideNotificationText = v;
                AppHaptics.selection();
              }
            : null,
      ),
      if (settings.keeper != null)
        SwitchListTile(
          secondary: Icon(AppIcons.bluetoothConnected, size: AppSizes.icon),
          title: Text('Stay connected in the background', style: text.bodyLarge),
          subtitle: Text(
            'Messages and SOS arrive with the screen off. Android shows a '
            'small notification meanwhile, and it uses some battery.',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          value: settings.keepConnected,
          onChanged: (v) {
            settings.keepConnected = v;
            AppHaptics.selection();
          },
        ),
      if (settings.canHelpNearby)
        SwitchListTile(
          secondary: Icon(AppIcons.broadcast, size: AppSizes.icon),
          title: Text('Help nearby phones reach LoRa', style: text.bodyLarge),
          subtitle: Text(
            'People near you without a board can message through yours. You '
            "can't read their private messages. It uses a little battery.",
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          value: settings.helpNearby,
          onChanged: (v) {
            settings.helpNearby = v;
            AppHaptics.selection();
          },
        ),
      const _SosPermissionTile(),
    ];
  }

  List<Widget> _internet(BuildContext context, AppSettings settings) {
    final text = Theme.of(context).textTheme;
    return [
      const SettingsHeading('Internet'),
      SwitchListTile(
        secondary: Icon(AppIcons.internet, size: AppSizes.icon),
        title: Text('Use the internet', style: text.bodyLarge),
        subtitle: Text(
          'Messages also go over the internet when there is any, so friends '
          "far away get them. The public relays they pass can't read them, but "
          'see your IP address and when you send. Off: radio and Bluetooth '
          'only.',
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        value: settings.internet,
        onChanged: (v) {
          settings.internet = v;
          AppHaptics.selection();
        },
      ),
      SwitchListTile(
        secondary: Icon(AppIcons.people, size: AppSizes.icon),
        title: Text('Help friends without signal', style: text.bodyLarge),
        subtitle: Text(
          'With a board and internet, your phone passes messages of your '
          'groups between the two. It uses some battery and data.',
          style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
        value: settings.helpFriends,
        onChanged: settings.internet
            ? (v) {
                settings.helpFriends = v;
                AppHaptics.selection();
              }
            : null,
      ),
    ];
  }

  List<Widget> _privacy(BuildContext context, AppSettings settings) {
    final text = Theme.of(context).textTheme;
    final dim = text.bodyMedium?.copyWith(color: AppColors.textSecondary);
    return [
      const SettingsHeading('Privacy'),
      if (settings.repo.plaintextOnDisk)
        ListTile(
          leading: Icon(
            AppIcons.warning,
            size: AppSizes.icon,
            color: AppColors.warning,
          ),
          title: Text("Chats aren't encrypted here yet", style: text.bodyLarge),
          subtitle: Text(
            "Encrypting your older chats on this phone didn't work. LoRaChat "
            'tries again each time it starts: free some storage, then close '
            'and reopen it. Messages over the radio are still encrypted.',
            style: dim,
          ),
        ),
      if (ScreenPrivacy.supported)
        SwitchListTile(
          secondary: Icon(AppIcons.lock, size: AppSizes.icon),
          title: Text('Block screenshots', style: text.bodyLarge),
          subtitle: Text(
            'Also hides your chats in the app switcher',
            style: dim,
          ),
          value: settings.privateScreen,
          onChanged: (v) {
            settings.privateScreen = v;
            AppHaptics.selection();
          },
        ),
      SettingsAction(
        AppIcons.block,
        'Blocked people',
        () =>
            Navigator.of(context).push(slideRoute<void>(const BlockedScreen())),
        subtitle: switch (context.watch<ChatStore>().blockedPeers.length) {
          0 => 'Nobody',
          1 => '1 person',
          final n => '$n people',
        },
      ),
    ];
  }

  List<Widget> _homeWidgets(BuildContext context, AppSettings settings) {
    final text = Theme.of(context).textTheme;
    return [
      const SettingsHeading('Home Screen widgets'),
      for (final k in HomeWidgetKind.values)
        SettingsAction(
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
    ];
  }

  List<Widget> _help(BuildContext context, {required bool isDemo}) {
    return [
      const SettingsHeading('Design'),
      SettingsAction(AppIcons.palette, 'Design gallery', () {
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const GalleryScreen()));
      }, subtitle: 'Every bubble state, empty state and indicator'),
      const SettingsHeading('Help'),
      SettingsAction(
        AppIcons.info,
        'How LoRaChat works',
        () =>
            Navigator.of(context)
                .push(slideRoute<void>(const HowItWorksScreen())),
        subtitle: 'Rooms, ticks, urgent messages, map, your board',
      ),
      SettingsAction(
        AppIcons.bluetooth,
        'How Bluetooth mode works',
        () =>
            Navigator.of(context)
                .push(slideRoute<void>(const PhoneModeHelpScreen())),
        subtitle: 'Messaging phones nearby when your board is off',
      ),
      SettingsAction(
        AppIcons.broadcast,
        'Replay the intro tutorial',
        () =>
            Navigator.of(context)
                .push(slideRoute<void>(const TutorialScreen(replay: true))),
        subtitle: 'The quick tour from the first time you opened the app',
      ),
      const SettingsHeading('About'),
      SettingsAction(
        AppIcons.info,
        'LoRaChat $appVersion',
        null,
        subtitle: isDemo
            ? 'Demo mode: simulated board and people. Messages are end-to-end encrypted.'
            : null,
        enabled: true,
      ),
    ];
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

/// Saved map areas: how much is stored, and a button to delete it.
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
