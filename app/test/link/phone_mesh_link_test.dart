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
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';
import 'package:lorachat/demo/fake_node_link.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_mesh_link.dart';
import 'package:lorachat/link/phone_transport.dart';
import 'package:lorachat/link/switchable_node_link.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/phone_message.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/format.dart';

import 'ble_node_link_test.dart' show FakeTransport;

/// Phones in range of each other. Writes land in order after a short delay;
/// like real GATT, only the side that connected can close a link.
class FakeAir {
  final phones = <FakePhone>[];
  final links = <(FakePhone, FakePhone)>{}; // who connected, to whom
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
  bool stuckWrites = false;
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
        if (p != this && p.up && inRange) _events.add(PhoneFound(p.name, -60));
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
    if (!p.up || !up) throw StateError('out of range');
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
    if (stuckWrites) return Completer<void>().future;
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
    );
    final keys = KeyRing(id, MemorySecretStore());
    store = ChatStore(
      me: LocalUser(userId: id.userId, nickname: name),
    );
    chat = ChatService(
      link: link,
      store: store,
      cipher: MeshCipher(keys, peerPublicKey: (u) => store.peer(u)?.publicKey),
      keys: keys,
      random: Random(name.hashCode + 1),
    );
    chat.ensureMeshRoom();
    fake.flushMicrotasks();
  }
  late final FakePhone radio;
  late final FakeTransport board;
  late final PhoneMeshLink phones;
  late final SwitchableNodeLink link;
  late final ChatStore store;
  late final ChatService chat;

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
    await MeshCrypto.roomKey(MeshCrypto.meshRoomName, '');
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

      a.chat.sendText(ChatService.meshRoomId, 'anyone here?');
      fake.elapse(const Duration(seconds: 5));
      final room = b.store.conversation(ChatService.meshRoomId)!;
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

  test('out of range: the DM fails, then goes out when they are back', () {
    fakeAsync((fake) {
      final [ada, kofi, _] = linked(fake, people: 3);
      final chat = ada.dm(kofi);
      kofi.radio.walkAway();
      fake.elapse(const Duration(seconds: 1));
      expect(ada.phones.nearby, 1);
      ada.chat.sendText(chat, 'where are you?');
      fake.elapse(const Duration(seconds: 1));
      expect(ada.withApp(kofi).single.status, DeliveryStatus.failed);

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
      expect(kofi.phones.nearby, 0); // Ada said goodbye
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

  test('Bluetooth off and on again; pictures are refused with a reason', () {
    fakeAsync((fake) {
      final [ada, kofi] = linked(fake);
      ada.board.statusCtrl.add(BleRadioStatus.off);
      fake.elapse(const Duration(seconds: 1));
      expect(ada.phones.problem, BleProblem.bluetoothOff);
      expect(ada.link.state, LinkState.lost);
      ada.board.statusCtrl.add(BleRadioStatus.ready);
      fake.elapse(settle);
      expect(ada.phones.nearby, 1);

      String? error;
      ada.chat
          .sendImage(
            ada.dm(kofi),
            Thumbnail(bytes: Uint8List(10), width: 1, height: 1),
          )
          .then((e) => error = e);
      fake.flushMicrotasks();
      expect(error, contains('Bluetooth mode'));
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

  test('turning it off works even if the goodbye gets stuck', () {
    fakeAsync((fake) {
      final [ada, _] = linked(fake);
      ada.radio.stuckWrites = true;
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
}
