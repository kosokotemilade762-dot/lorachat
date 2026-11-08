import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'chat/chat_service.dart';
import 'chat/chat_store.dart';
import 'chat/models.dart';
import 'chat/payload_cipher.dart';
import 'demo/demo_world.dart';
import 'demo/fake_node_link.dart';
import 'link/node_link.dart';
import 'settings/app_settings.dart';
import 'theme/app_haptics.dart';

/// #mesh room tag in demo mode. The real tag comes from the room key (PLAN.md §7.3).
const demoMeshRoomTag = 0x6D73;

/// Builds the app's object graph. Demo mode only until the BLE link lands (Phase 4).
Widget buildApp({NodeLink? link, ChatStore? store, Duration? ackTimeout}) {
  final nodeLink =
      link ?? FakeNodeLink(world: DemoWorld(meshRoomTag: demoMeshRoomTag));
  final chatStore =
      store ??
      ChatStore(
        me: LocalUser(
          userId: Random.secure().nextInt(0xFFFFFFFF) + 1,
          nickname: 'You',
        ),
      );
  final service = ChatService(
    link: nodeLink,
    store: chatStore,
    // The demo cipher is only ever paired with the demo board (DECISIONS #19).
    cipher: const InsecureDemoCipher(),
    meshRoomTag: demoMeshRoomTag,
    ackTimeout: ackTimeout ?? const Duration(seconds: 12),
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<NodeLink>.value(value: nodeLink),
      ChangeNotifierProvider<ChatStore>.value(value: chatStore),
      Provider<ChatService>.value(value: service),
      ChangeNotifierProvider(create: (_) => AppSettings()),
    ],
    child: const LoRaChatApp(),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppHaptics.init();
  runApp(buildApp());
}
