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
import 'link/background_keeper.dart';
import 'link/background_service.dart';
import 'link/ble_node_link.dart';
import 'link/board_memory.dart';
import 'link/ble_transport.dart';
import 'link/couriers.dart';
import 'link/helped.dart';
import 'link/node_link.dart';
import 'link/phone_mesh_link.dart';
import 'link/phone_offer.dart';
import 'link/phone_transport.dart';
import 'link/switchable_node_link.dart';
import 'location/location_service.dart';
import 'location/position_source.dart';
import 'map/tile_store.dart';
import 'net/internet_link.dart';
import 'net/relay_socket.dart';
import 'notify/message_notifier.dart';
import 'notify/notification_sink.dart';
import 'home_widgets/home_widgets.dart';
import 'profile/profile_service.dart';
import 'settings/app_settings.dart';
import 'storage/chat_repository.dart';
import 'storage/database_key.dart';
import 'storage/secret_store.dart';
import 'storage/sqlite_chat_repository.dart';
import 'ui/screens/startup_error.dart';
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
    required this.profiles,
    required this.phoneOffer,
    this.internet,
    this.keeper,
  });
  final NodeLink link;
  final ChatStore store;
  final ChatService service;
  final AppSettings settings;
  final KeyRing keys;
  final MessageNotifier notifier;
  final LocationService location;
  final TileStore tiles;
  final ProfileService profiles;
  final PhoneOffer phoneOffer;

  /// Null where there is none (the web preview).
  final InternetLink? internet;

  /// Android, with a real board.
  final BackgroundKeeper? keeper;

  void dispose() {
    keeper?.dispose();
    phoneOffer.dispose();
    profiles.dispose();
    location.dispose();
    notifier.dispose();
    service.dispose();
    internet?.dispose();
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
  BackgroundService? background,
  Future<RelaySocket> Function(String url)? relays,
  SignEvent? signNotes,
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

  // Demo mode only until the BLE link lands (Phase 4).
  final world = link == null ? await DemoWorld.create() : null;
  // The real board over Bluetooth, with the demo board one switch away
  // (Board tab). The web preview has no Bluetooth: demo only (DECISIONS #63).
  final bluetooth = BleTransport();
  final nodeLink =
      link ??
      SwitchableNodeLink(
        real: BleNodeLink(
          transport: bluetooth,
          waitForBoard:
              !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS,
        ),
        phones: kIsWeb
            ? null
            : PhoneMeshLink(
                bluetooth: bluetooth,
                transport: PhoneTransport(),
                userId: identity.userId,
              ),
        demo: FakeNodeLink(world: world!, demoLocations: true),
        useDemo: data.settings[AppSettings.demoModeKey] == 'true',
        demoOnly: kIsWeb,
      );
  if (nodeLink is SwitchableNodeLink) {
    nodeLink.phones?.knows = (user) {
      final p = store.peer(user);
      return p != null && !p.blocked && store.isContact(p);
    };
  }
  // Before the board comes back: whether this phone helps others, and their
  // sealed DMs it was carrying (DECISIONS #118).
  final bridge = nodeLink is SwitchableNodeLink ? nodeLink.bridge : null;
  if (bridge != null) {
    bridge.enabled = data.settings[AppSettings.helpNearbyKey] != 'false';
    final old = DateTime.now().subtract(Couriers.keepFor);
    void save(Future<void> write) => unawaited(
      write.catchError((Object e) => debugPrint('Couriers: not saved: $e')),
    );
    // Switched off: nothing may be left, also if deleting it failed then.
    final all = DateTime.now().add(const Duration(days: 3650));
    save(chatRepo.forgetCarriedBefore(bridge.enabled ? old : all));
    bridge.couriers
      ..onKept = ((c) =>
          save(chatRepo.saveCarried(c.key, c.saved)))
      ..onDropped = ((key) => save(chatRepo.removeCarried(key)))
      ..restore([
        for (final c in data.carried)
          if (bridge.enabled && c.at.isAfter(old)) c,
      ]);
  }
  // Come back to the last board by itself (fix 3).
  if (nodeLink is SwitchableNodeLink && !nodeLink.demoOnly) {
    BoardMemory(
      link: nodeLink.real,
      repo: chatRepo,
      savedId: data.settings[BoardMemory.idKey],
    ).start(data.settings, resume: !nodeLink.usingDemo);
  }
  final cipher = MeshCipher(keys, peerPublicKey: store.publicKeyOf);
  final service = ChatService(
    link: nodeLink,
    store: store,
    cipher: cipher,
    keys: keys,
    ackWaits: ackWaits,
    random: random,
  );
  bridge?.helped
    ?..restore(data.settings[Helped.settingKey])
    ..onChanged = ((saved) => store.saveSetting(Helped.settingKey, saved));
  await service.ensureMeshRoom();
  if (nodeLink case SwitchableNodeLink(:final phones?)) {
    service.syncHistory(phones);
  }
  // Tests bring their own relays, or none.
  final open = relays ?? (link == null ? RelaySocket.opener : null);
  final internet = open == null
      ? null
      : InternetLink(
          cipher: cipher,
          userId: identity.userId,
          open: open,
          sign: signNotes,
          now: nodeLink.now,
        );
  if (internet != null) {
    internet
      ..restoreRead(data.settings[InternetLink.readKey])
      ..onRead = ((saved) =>
          // After the messages it covers, which are written one by one.
          store.saveSetting(InternetLink.readKey, saved));
    service.useInternet(internet);
  }

  final profiles = ProfileService(
    store: store,
    service: service,
    random: random,
  )..load(data.settings);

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
    positions:
        positions ??
        (kIsWeb ? NoPositionSource() : GeolocatorPositionSource()),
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
  store
    ..forgetOldDeletions(nodeLink.now())
    ..forgetOldRecent(nodeLink.now());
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
  final tileStore = tiles ?? TileStore();
  // Not awaited: the plugin's first call can be slow and the UI shouldn't wait.
  unawaited(notifier.start());
  unawaited(tileStore.init());
  settings.blocksBoardSwitch = () => location.blocksBoardSwitch;
  // Tests bring their own link, and get this only if they ask.
  final keepAlive =
      background ??
      (link == null && AndroidBackgroundService.supported
          ? AndroidBackgroundService()
          : null);
  final keeper = keepAlive != null && nodeLink is SwitchableNodeLink
      ? BackgroundKeeper(
          link: nodeLink.real,
          service: keepAlive,
          enabled: data.settings[AppSettings.keepConnectedKey] != 'false',
        )
      : null;
  settings.keeper = keeper;
  final offer = PhoneOffer(nodeLink);
  // Nothing may come between you and an SOS that's running.
  void ask() => notifier.offerPhones(offer.asking && !location.sosRunning);
  offer.addListener(ask);
  location.addListener(ask);

  return AppServices(
    link: nodeLink,
    store: store,
    service: service,
    settings: settings,
    keys: keys,
    notifier: notifier,
    location: location,
    tiles: tileStore,
    profiles: profiles,
    phoneOffer: offer,
    internet: internet,
    keeper: keeper,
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
    ChangeNotifierProvider<LocationService>.value(value: s.location),
    Provider<TileStore>.value(value: s.tiles),
    ChangeNotifierProvider<ProfileService>.value(value: s.profiles),
    ChangeNotifierProvider<PhoneOffer>.value(value: s.phoneOffer),
    ChangeNotifierProvider<InternetLink?>.value(value: s.internet),
  ],
  child: const LoRaChatApp(),
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Plain dark screen while keys and history load (the #mesh key takes ~1 s once).
  runApp(ColoredBox(color: AppColors.background));
  await AppHaptics.init();
  await _start();
}

/// Starts the app, or says what went wrong and lets you try again. Nothing is
/// deleted: your key and chats stay as they are.
Future<void> _start() async {
  final AppServices services;
  try {
    services = await createServices();
  } catch (e, st) {
    debugPrint('Start-up failed: $e\n$st');
    runApp(StartupErrorApp(error: '$e', onRetry: _start));
    return;
  }
  if (HomeWidgets.supported) {
    HomeWidgets(
      store: services.store,
      link: services.link,
      settings: services.settings,
      location: services.location,
    ).start();
  }
  runApp(buildApp(services));
}
