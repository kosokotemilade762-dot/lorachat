import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../demo/fake_node_link.dart';
import '../../link/node_link.dart';
import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import 'gallery_screen.dart';

const appVersion = '0.2.0';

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
    }) => ListTile(
      minTileHeight: 60,
      enabled: onTap != null,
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

    final demo = link is FakeNodeLink ? link : null;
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
        if (demo != null) ...[
          section('Demo controls'),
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
        ],
        section('Design'),
        action(AppIcons.palette, 'Design gallery', () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const GalleryScreen()),
          );
        }, subtitle: 'Every bubble state, empty state and indicator'),
        section('About'),
        action(
          AppIcons.info,
          'LoRaChat $appVersion',
          null,
          subtitle: demo != null
              ? 'Demo mode: no real radio, and messages are not encrypted yet.'
              : null,
        ),
      ],
    );
  }
}
