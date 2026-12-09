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
import 'feedback/feedback_service.dart';
import 'link/ble_node_link.dart';
import 'link/ble_transport.dart';
import 'link/node_link.dart';
import 'link/switchable_node_link.dart';
import 'location/location_service.dart';
import 'location/position_source.dart';
import 'map/tile_store.dart';
import 'notify/message_notifier.dart';
import 'notify/notification_sink.dart';
import 'settings/app_settings.dart';
import 'storage/chat_repository.dart';
import 'storage/database_key.dart';
import 'storage/secret_store.dart';
import 'storage/sqlite_chat_repository.dart';
import 'link/auto_reconnect.dart';
import 'link/background_keeper.dart';
import 'link/background_service.dart';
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
    required this.location,
    required this.tiles,
    required this.auto,
    required this.keeper,
    required this.feedback,
  });
  final NodeLink link;
  final ChatStore store;
  final ChatService service;
  final AppSettings settings;
  final KeyRing keys;
  final MessageNotifier notifier;
  final LocationService location;
  final TileStore tiles;
  final AutoReconnect auto;
  final BackgroundKeeper keeper;
  final FeedbackService feedback;

  void dispose() {
    feedback.dispose();
    keeper.dispose();
    auto.dispose();
    location.dispose();
    notifier.dispose();
    service.dispose();
    link.dispose();
  }
}

/// Builds the services. On the phone: secure storage + SQLite.
/// In the web preview: memory only (fresh identity per page load; DECISIONS #28).
/// Tests pass memory stores and their own link.
Future<AppServices> createServices({
  NodeLink? link,
  ChatRepository? repo,
  SecretStore? secrets,
  List<Duration> ackWaits = ChatService.defaultAckWaits,
  Random? random,
  NotificationSink? notifications,
  PositionSource? positions,
  HeadingSource? headings,
  TileStore? tiles,
  bool removeOldDemoData = false,
  bool? autoReconnect,
  BackgroundService? background,
  FeedbackPost? feedbackPost,
  String? feedbackUrl,
}) async {
  final secretStore =
      secrets ?? (kIsWeb ? MemorySecretStore() : SecureSecretStore());
  final chatRepo =
      repo ??
      (kIsWeb
          ? MemoryChatRepository()
          : await SqliteChatRepository.openEncrypted(
              await DatabaseKey.loadOrCreate(secretStore),
            ));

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

  final world = link == null ? await DemoWorld.create() : null;
  // Phones always use the real board over Bluetooth: demo mode is gone from
  // phones (DECISIONS #68). The web preview has no Bluetooth, so it runs on
  // the demo board (DECISIONS #63).
  final nodeLink =
      link ??
      SwitchableNodeLink(
        real: BleNodeLink(transport: BleTransport()),
        demo: FakeNodeLink(world: world!, demoLocations: true),
        demoOnly: kIsWeb,
      );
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
  if (removeOldDemoData && !kIsWeb) {
    await _removeOldDemoData(store, service, chatRepo, data.settings);
  }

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
  final location = LocationService(
    service: service,
    store: store,
    positions: positions ?? GeolocatorPositionSource(),
    headings: headings ?? PlatformHeadingSource(),
    now: nodeLink.now,
    // Demo mode without GPS: stand in the demo venue (DECISIONS #59).
    demoPosition: world != null || nodeLink.isDemo
        ? DemoWorld.defaultAnchor
        : null,
    history: LocationHistory.parse(data.settings[LocationHistory.settingKey]),
  );
  // Old positions are deleted from the phone (DECISIONS #66).
  location.startHistoryCleanup();
  if (world != null) {
    // The demo people gather around your real position once GPS has one.
    var anchored = false;
    location.addListener(() {
      final f = location.fix;
      if (anchored || f == null || location.usingDemoPosition) return;
      anchored = true;
      world.anchor = f.point;
    });
  }
  // An SOS that was on when the app closed keeps going (DECISIONS #57).
  unawaited(location.resumeSos());
  // Phase 7 (DECISIONS #72–#73): reconnect to your board by itself, and keep
  // the link alive in the background. Tests pass their own link and get
  // neither unless they ask.
  final auto = AutoReconnect(
    link: nodeLink,
    repo: chatRepo,
    saved: data.settings,
    waitForBoard: !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS,
  );
  if (autoReconnect ?? link == null) auto.start();
  final keeper = BackgroundKeeper(
    link: nodeLink,
    auto: auto,
    service:
        background ??
        (link == null ? BackgroundService.platform() : FakeBackgroundService()),
  );
  // Feedback waits on the phone until there's internet (DECISIONS #76).
  final feedbackService = FeedbackService(
    repo: chatRepo,
    saved: data.settings,
    post: feedbackPost,
    endpoint: feedbackUrl,
  );
  if (link == null) feedbackService.start();
  final tileStore = tiles ?? TileStore();
  // Not awaited: the plugin's first call can be slow and the UI shouldn't wait.
  unawaited(notifier.start());
  unawaited(tileStore.init());
  return AppServices(
    link: nodeLink,
    store: store,
    service: service,
    settings: settings,
    keys: keys,
    notifier: notifier,
    location: location,
    auto: auto,
    keeper: keeper,
    tiles: tileStore,
    feedback: feedbackService,
  );
}

/// Older builds had a demo mode that saved simulated people (Ada, Kofi, Mia,
/// Sam), their messages and the demo #crew room. Clear them once
/// (DECISIONS #68).
Future<void> _removeOldDemoData(
  ChatStore store,
  ChatService service,
  ChatRepository repo,
  Map<String, String> settings,
) async {
  const flag = 'demo_data_removed';
  if (settings[flag] == '1') return;
  store.removeUsers(await DemoWorld.allDemoUserIds());
  final crew = store.conversation(ChatService.roomId(DemoWorld.crewRoom));
  if (crew != null && crew.roomTag == await DemoWorld.crewRoomTag()) {
    await service.leaveRoom(crew.id);
  }
  await repo.setSetting(AppSettings.demoModeKey, 'false');
  await repo.setSetting(flag, '1');
}

Widget buildApp(AppServices s) => MultiProvider(
  providers: [
    ChangeNotifierProvider<NodeLink>.value(value: s.link),
    ChangeNotifierProvider<ChatStore>.value(value: s.store),
    Provider<ChatService>.value(value: s.service),
    Provider<KeyRing>.value(value: s.keys),
    ChangeNotifierProvider<AppSettings>.value(value: s.settings),
    Provider<MessageNotifier>.value(value: s.notifier),
    ChangeNotifierProvider<LocationService>.value(value: s.location),
    Provider<TileStore>.value(value: s.tiles),
    ChangeNotifierProvider<AutoReconnect>.value(value: s.auto),
    ChangeNotifierProvider<FeedbackService>.value(value: s.feedback),
  ],
  child: const LoRaChatApp(),
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Plain dark screen while keys and history load (the #mesh key takes ~1 s once).
  runApp(const ColoredBox(color: AppColors.background));
  await AppHaptics.init();
  final services = await createServices(removeOldDemoData: true);
  // Back in the foreground: re-announce, so people who joined while the app
  // was in the background can find us (DECISIONS #68). The binding holds the
  // listener, so it lives as long as the app.
  AppLifecycleListener(
    onResume: () {
      services.service.announceIfStale();
      services.feedback.flush();
    },
  );
  runApp(buildApp(services));
}
