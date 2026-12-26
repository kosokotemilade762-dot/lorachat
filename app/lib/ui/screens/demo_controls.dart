import 'package:flutter/widgets.dart';

import '../../demo/demo_world.dart';
import '../../demo/fake_node_link.dart';
import '../../theme/app_icons.dart';
import '../widgets/settings_rows.dart';

/// Settings rows that make the demo board act (demo mode only). They work
/// while it's [connected].
List<Widget> demoControls(FakeNodeLink demo, {required bool connected}) => [
  const SettingsHeading('Demo controls'),
  SettingsAction(
    AppIcons.sos,
    demo.sosRunning ? 'Simulate: Mia is safe' : 'Simulate: Mia sends an SOS',
    connected
        ? (demo.sosRunning ? demo.simulateSosSafe : demo.simulateSos)
        : null,
    subtitle:
        'A red banner appears on every tab; tap it to find her. '
        'Kofi shares a pin and Ada her live location by themselves.',
  ),
  SettingsAction(
    AppIcons.sos,
    'Simulate: Kofi sends a private SOS',
    connected ? demo.simulateCrewSos : null,
    subtitle:
        'Join the room #crew first (password: backstage). He is safe '
        'again after 40 s.',
  ),
  SettingsAction(
    AppIcons.notification,
    'Simulate: Ada messages you in 6 s',
    connected ? demo.simulateDmLater : null,
    subtitle:
        'Lock the phone or open another chat to see the notification, '
        'then reply from it',
  ),
  SettingsAction(
    AppIcons.image,
    'Simulate: Ada sends you a thumbnail',
    connected ? demo.simulateImageLater : null,
    subtitle:
        'Open your chat with Ada and tap it to load (some chunks get '
        'lost on purpose, so you see it ask again)',
  ),
  SettingsAction(
    AppIcons.bluetoothOff,
    'Simulate signal loss',
    connected ? demo.simulateSignalLoss : null,
    subtitle: 'Board walks out of Bluetooth range',
  ),
  SettingsAction(
    AppIcons.battery(5),
    'Simulate low battery',
    connected ? demo.simulateLowBattery : null,
  ),
  SettingsAction(
    AppIcons.chats(),
    'Simulate incoming message',
    connected ? demo.simulateIncoming : null,
    subtitle: 'Someone posts in #mesh',
  ),
  SettingsAction(
    AppIcons.keyChanged,
    'Simulate: Ada gets a new key',
    connected ? demo.simulateKeyChange : null,
    subtitle:
        'As if she reinstalled the app. Message Ada first, '
        'so she is one of your contacts.',
  ),
  SettingsAction(
    AppIcons.lock,
    'Demo password room',
    null,
    subtitle:
        'Join ${DemoWorld.crewRoom} with password "${DemoWorld.crewPassword}" '
        'to read Kofi and Mia\'s crew chat',
    enabled: true,
  ),
];
