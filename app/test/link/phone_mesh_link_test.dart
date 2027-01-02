import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/chat/chat_store.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/crypto/identity.dart';
import 'package:lorachat/crypto/key_ring.dart';
import 'package:lorachat/crypto/mesh_cipher.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_mesh_link.dart';
import 'package:lorachat/link/phone_transport.dart';
import 'package:lorachat/link/switchable_node_link.dart';
import 'package:lorachat/location/location_service.dart';
import 'package:lorachat/location/position_source.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/net/internet_link.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/image_payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/format.dart';

import '../chat/location_test.dart' show FakePositions;
import '../support/fake_relays.dart';
import '../support/group.dart';
import 'ble_node_link_test.dart' show FakeTransport;

/// Phones in range of each other. Writes land in order after a short delay;
/// like real GATT, only the side that connected can close a link.
class FakeAir {
  final phones = <FakePhone>[];
  final links = <(FakePhone, FakePhone)>{}; // who connected, to whom
  final tooFar = <Set<String>>[]; // pairs of names out of range

  bool hears(FakePhone a, FakePhone b) =>
      a.up &&
      b.up &&
      !tooFar.any((p) => p.contains(a.name) && p.contains(b.name));

  /// These two walk out of each other's range, and [meet] again.
  void part(String a, String b) {
    tooFar.add({a, b});
    for (final l in links.toList()) {
      if ({l.$1.name, l.$2.name}.containsAll({a, b})) l.$1._cut(l);
    }
  }

  void meet(String a, String b) =>
      tooFar.removeWhere((p) => p.containsAll({a, b}));
}

class FakePhone implements PhoneTransport {
  FakePhone(this.air, this.name, {this.chunk = 182}) {
    air.phones.add(this);
  }
  final FakeAir air;
  final String name;
  final int chunk;
  final _events = StreamController<PhoneEvent>.broadcast();
  Timer? _scan;
  bool inRange = true;
  Completer<void>? stuck;
  final slow = <String>{}; // whose writes get stuck, if not everyone's
  bool failWrites = false;
  final deaf = <String>{}; // phones whose writes fail
  bool get up => _scan != null && inRange;

  @override
  Stream<PhoneEvent> get events => _events.stream;
  @override
  Future<BlePermission> ensureAdvertisePermission() async =>
      BlePermission.granted;

  @override
  Future<void> start() async {
    _scan = Timer.periodic(const Duration(milliseconds: 500), (_) {
      for (final p in air.phones) {
        if (p != this && air.hears(this, p)) _events.add(PhoneFound(p.name, -60));
      }
    });
  }

  @override
  Future<void> stop() async {
    _scan?.cancel();
    _scan = null;
    for (final l in air.links.where((l) => l.$1 == this).toList()) {
      _cut(l);
    }
  }

  @override
  Future<void> connect(String deviceId) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final p = air.phones.firstWhere((p) => p.name == deviceId);
    if (!air.hears(this, p)) throw StateError('out of range');
    air.links.add((this, p));
    p._events.add(PhoneOpened('in:$name', name, outgoing: false));
    _events.add(PhoneOpened('out:$deviceId', deviceId, outgoing: true));
  }

  void _cut((FakePhone, FakePhone) l) {
    if (!air.links.remove(l)) return;
    l.$1._events.add(PhoneClosed('out:${l.$2.name}'));
    l.$2._events.add(PhoneClosed('in:${l.$1.name}'));
  }

  void walkAway() {
    inRange = false;
    for (final l in air.links.toList()) {
      if (l.$1 == this || l.$2 == this) _cut(l);
    }
  }

  @override
  Future<void> close(String linkId) async {
    for (final l in air.links.toList()) {
      if (l.$1 == this && linkId == 'out:${l.$2.name}') _cut(l);
    }
  }

  @override
  Future<int> maxChunk(String linkId) async => chunk;

  @override
  Future<void> write(String linkId, Uint8List data) async {
    final stucks = slow.isEmpty || slow.any((d) => linkId.endsWith(':$d'));
    if (stuck != null && stucks) await stuck!.future;
    if (failWrites || deaf.any((d) => linkId.endsWith(':$d'))) throw StateError('write failed');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    if (data.length > chunk) throw StateError('piece too long');
    final l = air.links.where(
      (l) => linkId.startsWith('out:')
          ? l.$1 == this && linkId == 'out:${l.$2.name}'
          : l.$2 == this && linkId == 'in:${l.$1.name}',
    );
    if (l.isEmpty) throw StateError('no link');
    final to = linkId.startsWith('out:') ? l.first.$2 : l.first.$1;
    final id = linkId.startsWith('out:') ? 'in:$name' : 'out:$name';
    to._events.add(PhoneData(id, data));
  }
}

/// One phone running the chat code, with a (fake) board it may connect to.
class App {
  App(
    FakeAsync fake,
    FakeAir air,
    String name,
    Identity id,
    DemoWorld world, {
    int chunk = 182,
    ChatRepository? repo,
    FakeRelays? net,
  }) {
    final now = fake.getClock(DateTime(2026, 12, 24, 20)).now;
    radio = FakePhone(air, name, chunk: chunk);
    board = FakeTransport();
    phones = PhoneMeshLink(
      bluetooth: board,
      transport: radio,
      userId: id.userId,
      now: now,
      random: Random(name.hashCode),
    );
    link = SwitchableNodeLink(
      real: BleNodeLink(transport: board, now: now),
      demo: FakeNodeLink(world: world, now: now),
      phones: phones,
      random: Random(name.hashCode + 2),
    );
    final keys = KeyRing(id, MemorySecretStore());
    store = ChatStore(
      me: LocalUser(userId: id.userId, nickname: name),
      repo: repo,
    );
    final cipher = MeshCipher(keys, peerPublicKey: store.publicKeyOf);
    chat = ChatService(
      link: link,
      store: store,
      cipher: cipher,
      keys: keys,
      random: Random(name.hashCode + 1),
    );
    chat.ensureMeshRoom();
    chat.syncHistory(phones);
    internet = net == null
        ? null
        : InternetLink(
            cipher: cipher,
            userId: id.userId,
            open: net.forPhone(name),
            sign: fakeSign,
            random: Random(name.hashCode + 3),
            now: now,
          );
    if (internet case final i?) {
      chat.useInternet(i);
      i.start();
    }
    fake.flushMicrotasks();
  }
  late final FakePhone radio;
  late final FakeTransport board;
  late final PhoneMeshLink phones;
  late final SwitchableNodeLink link;
  late final ChatStore store;
  late final ChatService chat;

  /// Only with relays to talk to.
  late final InternetLink? internet;

  int get userId => store.me.userId;
  String dm(App other) => chat.openDirect(store.peer(other.userId)!);
  List<ChatMessage> withApp(App other) =>
      store.conversation('dm:${other.userId}')?.messages ?? const [];
}

void main() {
  late DemoWorld world;
  late List<Identity> ids;

  setUpAll(() async {
    world = await DemoWorld.create(random: Random(1), ackLossRate: 0);
    ids = [
      for (var i = 0; i < 3; i++)
        await IdentityStore(MemorySecretStore())
            .loadOrCreate(random: Random(20 + i)),
    ];
    await groupKey();
  });

  const settle = Duration(seconds: 30);

  /// Ada and Kofi (and Mia), all in Bluetooth mode and linked.
  List<App> linked(FakeAsync fake, {int people = 2, int chunk = 182}) {
    final air = FakeAir();
    final apps = [
      for (final (i, n) in ['Ada', 'Kofi', 'Mia'].take(people).indexed)
        App(fake, air, n, ids[i], world, chunk: chunk),
    ];
    for (final a in apps) {
      a.link.setUsePhones(true);
    }
    fake.elapse(settle);
    return apps;
  }

  for (final chunk in [20, 182]) {
    test('50 DMs each way arrive once, in $chunk-byte pieces', () {
      fakeAsync((fake) {
        final [ada, kofi] = linked(fake, chunk: chunk);
        for (var i = 0; i < 50; i++) {
          ada.chat.sendText(ada.dm(kofi), 'to Kofi $i ${'x' * 100}');
          kofi.chat.sendText(kofi.dm(ada), 'to Ada $i');
          fake.elapse(const Duration(seconds: 2));
        }
        for (final (me, other) in [(ada, kofi), (kofi, ada)]) {
          final all = me.withApp(other);
          final out = all.where((m) => m.outgoing);
          expect(out, hasLength(50));
          expect(
            out.every((m) => m.status == DeliveryStatus.delivered),
            isTrue,
          );
          final got = all.where((m) => !m.outgoing).map((m) => m.text);
          expect(got, hasLength(50));
          expect(got.toSet(), hasLength(50));
        }
      });
    });
  }

  test('phones that both connect keep one link; rooms work too', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final a = App(fake, air, 'Ada', ids[0], world);
      final b = App(fake, air, 'Kofi', ids[1], world);
      joinGroup(fake, a.chat);
      joinGroup(fake, b.chat);
      a.link.setUsePhones(true);
      b.link.setUsePhones(true);
      fake.flushMicrotasks();
      a.radio.connect('Kofi');
      b.radio.connect('Ada');
      fake.elapse(const Duration(milliseconds: 201));
      expect(air.links, hasLength(2));
      fake.elapse(settle);
      expect(air.links, hasLength(1));
      expect((a.phones.nearby, b.phones.nearby), (1, 1));

      a.chat.sendText(testGroup, 'anyone here?');
      fake.elapse(const Duration(seconds: 5));
      final room = b.store.conversation(testGroup)!;
      expect(room.messages.map((m) => m.text), ['anyone here?']);
    });
  });

  test('someone who joins later is introduced to everyone', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      final mia = App(fake, ada.radio.air, 'Mia', ids[2], world);
      mia.link.setUsePhones(true);
      fake.elapse(settle);
      expect(mia.store.peers.map((p) => p.nickname), hasLength(2));
      for (final a in [ada, kofi]) {
        expect(a.phones.nearby, 2);
        expect(a.store.peer(mia.userId)?.nickname, 'Mia');
      }
    });
  });

  test('out of range: a friend carries the DM; it arrives when they are back',
      () {
    fakeAsync((fake) {
      final [ada, kofi, _] = linked(fake, people: 3);
      final chat = ada.dm(kofi);
      kofi.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      expect(ada.phones.nearby, 1);
      ada.chat.sendText(chat, 'where are you?');
      // The third phone might know the way, so it is tried a few times.
      fake.elapse(const Duration(minutes: 4));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.transmitted);
      expect(ada.withApp(kofi).single.carriedBy, 1);

      kofi.radio.inRange = true;
      fake.elapse(settle);
      expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);
      expect(kofi.withApp(ada).single.text, 'where are you?');
    });
  });

  test('the board coming back ends Bluetooth mode, same chat', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.chat.sendText(ada.dm(kofi), 'over Bluetooth');
      fake.elapse(const Duration(seconds: 5));
      expect(ada.store.peer(kofi.userId)!.nodeId, noBoardId);

      ada.link.real.connect(
        const DiscoveredBoard(id: 'b', name: 'LoRaChat-1A2B', rssi: -50),
      );
      fake.elapse(const Duration(seconds: 2));
      expect(ada.link.usingPhones, isFalse);
      expect(ada.link.state, LinkState.connected);
      expect(ada.link.nodeInfo?.nodeId, 0x1A2B);
      // Ada still listens, so Kofi, who has no board, can reach her.
      expect(kofi.phones.nearby, 1);
      // The chat code started over on the board: it announced itself.
      expect(ada.board.writes.length, greaterThan(1));
      expect(ada.withApp(kofi).single.text, 'over Bluetooth');
    });
  });

  test("Bluetooth mode doesn't forget someone's board", () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.store.peer(kofi.userId)!.nodeId = 0x2E11; // heard over LoRa before
      kofi.chat.announceNow();
      fake.elapse(const Duration(seconds: 1));
      expect(ada.store.peer(kofi.userId)!.nodeId, 0x2E11);
      // ... and messages still reach the phone.
      ada.chat.sendText(ada.dm(kofi), 'hi');
      fake.elapse(const Duration(seconds: 5));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);
    });
  });

  test('Bluetooth off and on again; pictures work there too', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.board.statusCtrl.add(BleRadioStatus.off);
      fake.elapse(const Duration(seconds: 1));
      expect(ada.phones.problem, BleProblem.bluetoothOff);
      expect(ada.link.state, LinkState.lost);
      ada.board.statusCtrl.add(BleRadioStatus.ready);
      fake.elapse(settle);
      expect(ada.phones.nearby, 1);

      ada.chat.sendImage(
        ada.dm(kofi),
        Thumbnail(bytes: Uint8List(10), width: 1, height: 1),
      );
      fake.elapse(const Duration(seconds: 5));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);
      expect(kofi.withApp(ada).single.image, isNotNull);
    });
  });

  const myBoard = DiscoveredBoard(id: 'b', name: 'LoRaChat-1A2B', rssi: -50);

  test("a board that won't say who it is doesn't end Bluetooth mode", () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.board.noInfo = true;
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(seconds: 2));
      expect(ada.link.real.state, LinkState.connected);
      expect(ada.link.usingPhones, isTrue);
      ada.chat.sendText(ada.dm(kofi), 'still here');
      fake.elapse(const Duration(seconds: 5));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.delivered);

      // What the board kept for us comes before its name, and isn't lost.
      final got = <BleMessage>[];
      ada.link.messages.listen(got.add);
      final kept = Frame(
        type: FrameType.ping,
        ttl: 0,
        src: 1,
        dst: broadcastId,
        msgId: 7,
        payload: Uint8List(0),
      ).encode();
      ada.board
        ..toPhone(BleStored(rssi: -90, ageS: 60, frame: kept))
        ..noInfo = false;
      fake.elapse(settle);
      expect(ada.link.usingPhones, isFalse);
      expect(got.whereType<BleStored>().single.frame, kept);
    });
  });

  test('a receipt never crosses to the other network', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.board.noInfo = true;
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(seconds: 2));
      // Bluetooth mode ends while the DM is being decrypted.
      ada.link.messages.listen((m) {
        if (m is BleRecv) ada.link.setUsePhones(false);
      });
      kofi.chat.sendText(kofi.dm(ada), 'hi');
      fake.elapse(const Duration(seconds: 2));
      expect(ada.withApp(kofi).single.text, 'hi');
      final overLora = ada.board.writes.whereType<BleSend>();
      expect(overLora.where((m) => m.type == FrameType.dmAck), isEmpty);
    });
  });

  test('a picture waiting for its receipt is not sent to a phone', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(seconds: 2));
      ada.store.peer(kofi.userId)!.nodeId = 0x2E11;
      ada.radio.air.part('Ada', 'Kofi'); // or it would go straight to him
      fake.elapse(const Duration(seconds: 1));
      ada.chat.sendImage(
        ada.dm(kofi),
        Thumbnail(bytes: Uint8List(10), width: 1, height: 1),
      );
      fake.elapse(const Duration(seconds: 1));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.transmitted);

      final types = <int>[];
      kofi.phones.messages.listen((m) {
        if (m is BleRecv) types.add(Frame.decode(m.frame).type);
      });
      ada.radio.air.meet('Ada', 'Kofi');
      ada.board.drop();
      ada.board.failConnect = true;
      fake.elapse(const Duration(milliseconds: 100));
      ada.link.setUsePhones(true);
      fake.elapse(const Duration(minutes: 2));
      expect(ada.phones.nearby, 1);
      expect(types, isNot(contains(FrameType.imgOffer)));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.failed);
    });
  });

  test("over LoRa, a DM waits until the person's board is known", () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.link.real.connect(myBoard);
      kofi.radio.walkAway();
      fake.elapse(const Duration(seconds: 2));
      expect(boardLabel(ada.store.peer(kofi.userId)!.nodeId), 'No board heard');

      String? error;
      ada.chat.sendText(ada.dm(kofi), 'hi').then((e) => error = e);
      fake.elapse(const Duration(seconds: 1));
      expect(error, contains('Kofi'));
      expect(ada.withApp(kofi), isEmpty);

      ada.store.peer(kofi.userId)!.nodeId = 0; // a real board's id
      expect(boardLabel(0), 'Board 0000');
      ada.chat.sendText(ada.dm(kofi), 'hi').then((e) => error = e);
      fake.elapse(const Duration(seconds: 1));
      expect(error, isNull);
      expect(ada.board.writes.whereType<BleSend>().last.dst, 0);
    });
  });

  /// What Ada's board was asked to send, by frame type.
  Iterable<BleSend> overLora(App a, int type) =>
      a.board.writes.whereType<BleSend>().where((m) => m.type == type);

  test("I'm safe still goes out over LoRa when the SOS did", () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(seconds: 2));
      final loc = LocationService(
        service: ada.chat,
        store: ada.store,
        positions: FakePositions(),
        headings: NoHeadingSource(),
        now: ada.link.now,
      );
      loc.startSos();
      fake.elapse(const Duration(seconds: 2));
      expect(overLora(ada, FrameType.roomMsg), hasLength(1));

      ada.board.drop();
      ada.board.failConnect = true;
      fake.elapse(const Duration(milliseconds: 100));
      ada.link.setUsePhones(true);
      fake.elapse(const Duration(seconds: 70)); // the SOS repeats
      loc.cancelSos();
      fake.elapse(const Duration(minutes: 2));
      final sos = kofi.store
          .conversation(ChatService.meshRoomId)!
          .messages
          .last
          .location!;
      expect(sos.ended, isTrue, reason: 'phones nearby are told too');
      expect(loc.safeWaiting(null), isTrue, reason: 'LoRa was not told');
      expect(loc.safeProblem(null), contains('LoRa'));

      ada.board.failConnect = false;
      fake.elapse(const Duration(minutes: 2));
      expect(ada.link.usingPhones, isFalse);
      expect(loc.safeWaiting(null), isFalse);
      expect(overLora(ada, FrameType.roomMsg), hasLength(3));
      loc.dispose();
    });
  });

  test('an SOS the board took during the switch still counts as LoRa', () {
    fakeAsync((fake) {
      final [ada, _] = linked(fake);
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(seconds: 2));
      final loc = LocationService(
        service: ada.chat,
        store: ada.store,
        positions: FakePositions(),
        headings: NoHeadingSource(),
        now: ada.link.now,
      );
      final slow = ada.board.slowWrites = Completer();
      loc.startSos();
      fake.elapse(const Duration(seconds: 1));
      ada.board.drop();
      ada.board.failConnect = true;
      fake.elapse(const Duration(milliseconds: 100));
      ada.link.setUsePhones(true);
      fake.flushMicrotasks();
      slow.complete();
      fake.elapse(settle);
      expect(overLora(ada, FrameType.roomMsg), hasLength(1));
      loc.cancelSos();
      fake.elapse(const Duration(minutes: 2));
      expect(loc.safeWaiting(null), isTrue, reason: 'LoRa was not told');
      loc.dispose();
    });
  });

  test('a room message is not repeated on the other network', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      for (final a in [ada, kofi]) {
        joinGroup(fake, a.chat, quiet: true);
      }
      ada.chat.sendText(testGroup, 'only to phones nearby');
      fake.elapse(const Duration(milliseconds: 100));
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(minutes: 2));
      expect(ada.link.usingPhones, isFalse);
      expect(overLora(ada, FrameType.roomMsg), isEmpty);
    });
  });

  test('a room receipt never crosses to the other network', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      for (final a in [ada, kofi]) {
        joinGroup(fake, a.chat, quiet: true);
      }
      ada.board.noInfo = true;
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(seconds: 2));
      ada.link.messages.listen((m) {
        if (m is BleRecv) ada.link.setUsePhones(false);
      });
      kofi.chat.sendText(testGroup, 'hi all');
      fake.elapse(const Duration(seconds: 5));
      final room = ada.store.conversation(testGroup)!;
      expect(room.messages.single.text, 'hi all');
      expect(overLora(ada, FrameType.roomAck), isEmpty);
    });
  });

  test("a phone can't touch a picture offered over LoRa", () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.link.real.connect(myBoard);
      fake.elapse(const Duration(seconds: 2));
      ada.store.peer(kofi.userId)!.nodeId = 0x2E11;
      ada.radio.air.part('Ada', 'Kofi'); // or it would go straight to him
      fake.elapse(const Duration(seconds: 1));
      ada.chat.sendImage(
        ada.dm(kofi),
        Thumbnail(bytes: Uint8List(600), width: 1, height: 1),
      );
      fake.elapse(const Duration(seconds: 1));
      final msg = ada.withApp(kofi).single;
      final offer = ImageOfferInner.decode(msg.image!.offer);
      bool kept() => ada.chat.images.outgoing(kofi.userId, msg.msgId) != null;
      expect(kept(), isTrue);

      ada.radio.air.meet('Ada', 'Kofi');
      ada.board.drop();
      ada.board.failConnect = true;
      fake.elapse(const Duration(milliseconds: 100));
      ada.link.setUsePhones(true);
      fake.elapse(settle);
      final done = Uint8List(imageBitmapLength(msg.image!.chunks));
      kofi.chat.cipher.imageReqMac('dm:${ada.userId}', offer.imgId, done).then((
        mac,
      ) {
        kofi.link.send(
          BleSend(
            type: FrameType.imgReq,
            dst: ada.phones.phoneId,
            ttl: 3,
            msgId: 99,
            payload: ImgReqPayload(
              toUser: ada.userId,
              imgId: offer.imgId,
              bitmap: done,
              mac: mac!,
            ).encode(),
          ),
        );
      });
      fake.elapse(const Duration(seconds: 2));
      expect(kept(), isTrue);

      // Nor does the picture code get to write to phones.
      final types = <int>[];
      kofi.phones.messages.listen((m) {
        if (m is BleRecv) types.add(Frame.decode(m.frame).type);
      });
      ada.chat.images.send(
        BleSend(
          type: FrameType.imgChunk,
          dst: kofi.phones.phoneId,
          ttl: 3,
          msgId: 100,
          payload: Uint8List(30),
        ),
      );
      fake.elapse(const Duration(seconds: 2));
      expect(types, isNot(contains(FrameType.imgChunk)));
    });
  });

  test('a message no phone took counts as not sent', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.radio.failWrites = true;
      bool? sent;
      ada.link
          .submit(
            BleSend(
              type: FrameType.dm,
              dst: kofi.phones.phoneId,
              ttl: 3,
              msgId: 5,
              payload: Uint8List(30),
            ),
          )
          .then((v) => sent = v);
      ada.chat.sendText(ada.dm(kofi), 'hi');
      fake.elapse(const Duration(seconds: 1));
      expect(sent, isFalse);
      expect(ada.withApp(kofi).single.status, DeliveryStatus.failed);
    });
  });

  test("a stuck write from before can't break the next connection", () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      final adaConnected = ada.radio.air.links.single.$1 == ada.radio;
      final stuck = ada.radio.stuck = Completer();
      // The goodbye has to wait behind this one.
      ada.chat.sendText(ada.dm(kofi), 'stuck');
      fake.flushMicrotasks();
      ada.link.setUsePhones(false);
      fake.elapse(const Duration(seconds: 5));
      ada.radio.stuck = null;
      ada.link.setUsePhones(true);
      fake.flushMicrotasks();
      // The same way round, so the new link has the old one's name.
      adaConnected ? ada.radio.connect('Kofi') : kofi.radio.connect('Ada');
      fake.elapse(settle);
      expect(kofi.phones.nearby, 1);
      ada.chat.sendText(ada.dm(kofi), 'hi');
      stuck.complete();
      fake.elapse(const Duration(seconds: 1));
      expect(kofi.phones.nearby, 1);
      expect(ada.withApp(kofi).last.status, DeliveryStatus.delivered);
    });
  });

  test('turning it off works even if the goodbye gets stuck', () {
    fakeAsync((fake) {
      final [ada, _] = linked(fake);
      ada.radio.stuck = Completer();
      ada.link.setUsePhones(false);
      fake.elapse(const Duration(seconds: 5));
      expect(ada.radio.up, isFalse);
    });
  });

  test('a phone that never says who it is gets dropped', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final a = App(fake, air, 'Ada', ids[0], world);
      a.link.setUsePhones(true);
      fake.flushMicrotasks();
      final silent = FakePhone(air, 'silent')..start();
      silent.connect('Ada');
      fake.elapse(const Duration(seconds: 2));
      expect(a.phones.nearby, 0);
      final got = <PhoneMessage?>[];
      final joiner = PhoneJoiner();
      silent.events.listen((e) {
        if (e is! PhoneData) return;
        final whole = joiner.add(e.chunk);
        if (whole != null) got.add(PhoneMessage.decode(whole));
      });
      fake.elapse(PhoneMeshLink.helloTimeout);
      expect(got.last, isA<PhoneBye>());
      silent.stop();
    });
  });

  test('a lost piece drops that message only', () {
    final split = PhoneSplitter();
    final join = PhoneJoiner();
    final frame = PhoneFrame(Uint8List(60)).encode();
    final first = split.split(frame, 20)..removeAt(1);
    expect(first.map(join.add), everyElement(isNull));
    expect(split.split(frame, 20).map(join.add).toList().last, frame);
  });

  test('a phone that links while the last session ends is not kept', () {
    fakeAsync((fake) {
      final air = FakeAir();
      final radio = FakePhone(air, 'me');
      final mesh = PhoneMeshLink(
        bluetooth: FakeTransport(),
        transport: radio,
        userId: 1,
      );
      final hello = PhoneSplitter().split(const PhoneHello(9).encode(), 182);
      void link(String id) {
        radio._events
          ..add(PhoneOpened('in:$id', id, outgoing: false))
          ..add(PhoneData('in:$id', hello.single));
        fake.flushMicrotasks();
      }

      mesh.startScan();
      fake.elapse(const Duration(seconds: 1));
      radio.stuck = Completer(); // so saying goodbye takes a while
      link('first');
      expect(mesh.near, {9});
      mesh.disconnect();
      mesh.startScan();
      fake.flushMicrotasks();
      link('late');
      fake.elapse(const Duration(seconds: 5));
      expect(mesh.near, isEmpty);
      link('new');
      expect(mesh.near, {9});
      mesh.dispose();
      fake.elapse(const Duration(seconds: 20));
    });
  });
}
