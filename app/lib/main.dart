import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'chat/chat_service.dart';
import 'chat/chat_store.dart';
import 'chat/models.dart';
import 'crypto/identity.dart';
import 'crypto/key_ring.dart';
import 'crypto/mesh_cipher.dart';
import 'demo/demo_world.dart';
import 'demo/fake_node_link.dart';
import 'link/ble_factory.dart';
import 'link/node_link.dart';
import 'notify/message_notifier.dart';
import 'notify/notification_sink.dart';
import 'settings/app_settings.dart';
import 'storage/chat_repository.dart';
import 'storage/secret_store.dart';
import 'storage/sqlite_chat_repository.dart';
import 'theme/app_colors.dart';
import 'theme/app_haptics.dart';

/// Everything the app needs, created once at startup.
class AppServices {
  AppServices({
    required this.link,
    required this.store,
    required this.service,
    required this.settings,
    required this.keys,
    required this.notifier,
  });
  final NodeLink link;
  final ChatStore store;
  final ChatService service;
  final AppSettings settings;
  final KeyRing keys;
  final MessageNotifier notifier;

  void dispose() {
    notifier.dispose();
    service.dispose();
    link.dispose();
  }
}

/// Builds the services. On the phone: secure storage + SQLite.
/// In the web preview: memory only (fresh identity per page load; DECISIONS #28).
/// Tests pass memory stores and their own link.
///
/// [useBle]: talk to a real board over Bluetooth, unless the user turned on
/// demo mode in Settings. Only `main()` sets it, so tests keep the demo board.
Future<AppServices> createServices({
  NodeLink? link,
  bool useBle = false,
  ChatRepository? repo,
  SecretStore? secrets,
  List<Duration> ackWaits = ChatService.defaultAckWaits,
  Random? random,
  NotificationSink? notifications,
}) async {
  final secretStore =
      secrets ?? (kIsWeb ? MemorySecretStore() : SecureSecretStore());
  final chatRepo =
      repo ??
      (kIsWeb ? MemoryChatRepository() : await SqliteChatRepository.open());

  final identity = await IdentityStore(secretStore)
      .loadOrCreate(random: random);
  final data = await chatRepo.load();
  final store = ChatStore(
    me: LocalUser(
      userId: identity.userId,
      nickname: data.settings['nickname'] ?? '',
    ),
    repo: chatRepo,
  )..hydrate(data);

  final keys = KeyRing(identity, secretStore);
  await keys.loadRooms(
    store.allConversations
        .where((c) => c.kind == ConversationKind.room)
        .map((c) => c.title),
  );

  // Real board over Bluetooth on phones (Phase 4); the demo board in the web
  // preview, in tests, and when the user picks demo mode (DECISIONS #56).
  final wantBle = useBle && !AppSettings.savedDemoMode(data.settings);
  final nodeLink =
      link ??
      (wantBle ? createBleNodeLink() : null) ??
      FakeNodeLink(world: await DemoWorld.create());
  final service = ChatService(
    link: nodeLink,
    store: store,
    cipher: MeshCipher(
      keys,
      peerPublicKey: (uid) => store.peer(uid)?.publicKey,
    ),
    keys: keys,
    ackWaits: ackWaits,
    random: random,
  );
  await service.ensureMeshRoom();

  final notifier = MessageNotifier(
    store: store,
    service: service,
    sink:
        notifications ??
        (kIsWeb ? NoNotifications() : PluginNotificationSink()),
  );
  final settings = AppSettings(
    repo: chatRepo,
    store: store,
    service: service,
    notifier: notifier,
  )..load(data.settings);
  // Not awaited: the plugin's first call can be slow and the UI shouldn't wait.
  unawaited(notifier.start());
  return AppServices(
    link: nodeLink,
    store: store,
    service: service,
    settings: settings,
    keys: keys,
    notifier: notifier,
  );
}

Widget buildApp(AppServices s) => MultiProvider(
  providers: [
    ChangeNotifierProvider<NodeLink>.value(value: s.link),
    ChangeNotifierProvider<ChatStore>.value(value: s.store),
    Provider<ChatService>.value(value: s.service),
    Provider<KeyRing>.value(value: s.keys),
    ChangeNotifierProvider<AppSettings>.value(value: s.settings),
    Provider<MessageNotifier>.value(value: s.notifier),
  ],
  child: const LoRaChatApp(),
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Plain dark screen while keys and history load (the #mesh key takes ~1 s once).
  runApp(const ColoredBox(color: AppColors.background));
  await AppHaptics.init();
  runApp(buildApp(await createServices(useBle: !kIsWeb)));
}
