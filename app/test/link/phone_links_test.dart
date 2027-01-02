// What a phone nearby with a changed app can do to the links and the bridge
// (DECISIONS #120). HELLO isn't proven, so these are limits, not locks.
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/link/ble_node_link.dart';
import 'package:lorachat/link/ble_transport.dart';
import 'package:lorachat/link/mesh_bridge.dart';
import 'package:lorachat/link/node_link.dart';
import 'package:lorachat/link/phone_mesh_link.dart';
import 'package:lorachat/link/phone_transport.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/bridge_payload.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';

import 'ble_node_link_test.dart' show FakeTransport;

/// Phones that connect to us and say whatever the test wants.
class ScriptedPhones implements PhoneTransport {
  final _events = StreamController<PhoneEvent>.broadcast();
  final _said = <String, PhoneSplitter>{};
  final _heard = <String, PhoneJoiner>{};

  /// What we sent, by link.
  final got = <String, List<PhoneMessage>>{};

  void open(String id, {int? user}) {
    _said[id] = PhoneSplitter();
    _heard[id] = PhoneJoiner();
    got[id] = [];
    _events.add(PhoneOpened(id, id, outgoing: false));
    if (user != null) say(id, PhoneHello(user));
  }

  void say(String id, PhoneMessage m) {
    for (final chunk in _said[id]!.split(m.encode(), 182)) {
      _events.add(PhoneData(id, chunk));
    }
  }

  void drop(String id) => _events.add(PhoneClosed(id));

  bool toldToGo(String id) => got[id]!.any((m) => m is PhoneBye);

  @override
  Stream<PhoneEvent> get events => _events.stream;
  @override
  Future<BlePermission> ensureAdvertisePermission() async =>
      BlePermission.granted;
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> connect(String deviceId) async {}
  @override
  Future<void> close(String linkId) async {} // incoming: only they can
  @override
  Future<int> maxChunk(String linkId) async => 182;
  @override
  Future<void> write(String linkId, Uint8List chunk) async {
    final whole = _heard[linkId]!.add(chunk);
    final m = whole == null ? null : PhoneMessage.decode(whole);
    if (m != null) got[linkId]!.add(m);
  }
}

const me = 0x50000001;
int user(int i) => (0x1000 + i) * 0x10000;

void main() {
  late ScriptedPhones radio;
  late PhoneMeshLink phones;
  late FakeTransport board;
  late DateTime Function() now;

  void linkTest(String name, void Function(FakeAsync fake) body) => test(
    name,
    () => fakeAsync((fake) {
      now = fake.getClock(DateTime(2026, 12, 28, 20)).now;
      radio = ScriptedPhones();
      board = FakeTransport();
      phones = PhoneMeshLink(
        bluetooth: board,
        transport: radio,
        userId: me,
        now: now,
        random: Random(1),
      )..startScan();
      fake.flushMicrotasks();
      body(fake);
    }),
  );

  linkTest('one person cannot hold several places', (fake) {
    for (final id in ['a', 'b', 'c', 'd']) {
      radio.open(id, user: user(1));
      fake.elapse(const Duration(seconds: 1));
    }
    fake.elapse(PhoneMeshLink.twinTimeout * 2);
    expect(phones.nearby, 1);
    expect(['a', 'b', 'c', 'd'].where(radio.toldToGo), hasLength(3));
  });

  linkTest('of two links the one still in use stays', (fake) {
    radio.open('dead', user: user(1));
    fake.elapse(const Duration(minutes: 1));
    radio.open('alive', user: user(1));
    fake.elapse(PhoneMeshLink.twinTimeout * 2);
    expect(phones.near, {user(1)});
    expect(radio.toldToGo('alive'), isFalse);
    expect(radio.toldToGo('dead'), isTrue);
  });

  linkTest('strangers in every place make room for a contact', (fake) {
    final ada = user(9);
    phones.knows = (u) => u == ada;
    for (var i = 1; i <= PhoneMeshLink.maxLinks; i++) {
      radio.open('$i', user: user(i));
      fake.elapse(const Duration(seconds: 1));
    }
    radio.open('late', user: user(8));
    fake.elapse(const Duration(seconds: 1));
    expect(radio.toldToGo('late'), isTrue);
    expect(phones.near, isNot(contains(user(8))));

    radio.open('ada', user: ada);
    fake.elapse(const Duration(seconds: 1));
    expect(phones.near, {ada, user(2), user(3), user(4)});
    expect(radio.toldToGo('1'), isTrue, reason: 'not heard for longest');
    expect(radio.got['ada']!.whereType<PhoneHello>(), hasLength(1));

    // Saying it twice doesn't push out more of them.
    radio.open('again', user: ada);
    fake.elapse(const Duration(seconds: 1));
    expect(phones.nearby, PhoneMeshLink.maxLinks);
    expect(phones.near, contains(user(2)));
  });

  linkTest('made-up people cause few welcomes, and a bounded count', (fake) {
    final real = BleNodeLink(transport: board, now: now)
      ..connect(const DiscoveredBoard(id: 'b', name: 'x', rssi: -50));
    fake.elapse(const Duration(seconds: 2));
    final bridge = MeshBridge(
      board: real,
      phones: phones,
      userId: me,
      now: now,
      random: Random(2),
    );
    radio.open('evil', user: user(1));
    fake.elapse(const Duration(seconds: 1));
    for (var i = 0; i < 10; i++) {
      bridge.onBoardMessage(
        BleRecv(
          rssi: -90,
          frame: Frame(
            type: FrameType.announce,
            ttl: 2,
            src: 0x0200 + i,
            dst: broadcastId,
            msgId: 1 + i,
            payload: AnnouncePayload(
              publicKey: Uint8List(32)..[0] = i,
              nickname: 'P$i',
            ).encode(),
          ).encode(),
        ),
      );
    }
    int introduced() => radio.got['evil']!
        .whereType<PhoneFrame>()
        .map((f) => Frame.decode(f.raw))
        .where((f) => f.type == FrameType.bridged)
        .where((f) => BridgedPayload.decode(f.payload).fromBoard)
        .length;
    void marked(int src, int msgId) => radio.say(
      'evil',
      PhoneFrame(
        Frame(
          type: FrameType.roomMsg,
          flags: FrameFlags.needsLora,
          ttl: 6,
          src: src,
          dst: broadcastId,
          msgId: msgId,
          payload: Uint8List(40),
        ).encode(),
      ),
    );
    // Someone who really is linked, then 100 who don't exist, in 10 s.
    marked(phoneIdOf(user(1)), 999);
    for (var i = 0; i < 100; i++) {
      marked(0x3000 + i, 1000 + i);
      fake.elapse(const Duration(milliseconds: 100));
    }
    expect(introduced(), 10);
    expect(bridge.guests, MeshBridge.maxGuests);
    expect(bridge.isGuest(phoneIdOf(user(1))), isTrue);
    // Whoever came meanwhile is told a little later, once for all.
    fake.elapse(MeshBridge.welcomeGap);
    expect(introduced(), 20);
    fake.elapse(const Duration(minutes: 1));
    expect(introduced(), 20);

    // Bob is new right after that, and gone before his welcome: he gets it
    // when he is back.
    marked(0x4000, 3000);
    fake.elapse(const Duration(seconds: 1));
    expect(introduced(), 30);
    radio.open('bob', user: user(2));
    fake.elapse(const Duration(seconds: 1));
    void fromBob(int msgId) => radio.say(
      'bob',
      PhoneFrame(
        Frame(
          type: FrameType.roomMsg,
          flags: FrameFlags.needsLora,
          ttl: 7,
          src: phoneIdOf(user(2)),
          dst: broadcastId,
          msgId: msgId,
          payload: Uint8List(40),
        ).encode(),
      ),
    );
    fromBob(3001);
    fake.elapse(const Duration(seconds: 1));
    radio.drop('bob');
    fake.elapse(MeshBridge.welcomeGap);
    final before = introduced();
    radio.open('bob', user: user(2));
    fake.elapse(const Duration(seconds: 1));
    fromBob(3002);
    fake.elapse(MeshBridge.welcomeGap);
    expect(introduced(), before + 10);
    bridge.dispose();
  });
}
