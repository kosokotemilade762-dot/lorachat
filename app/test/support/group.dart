// The demo group #crew, for tests that just need some group.
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:lorachat/chat/chat_service.dart';
import 'package:lorachat/crypto/mesh_crypto.dart';
import 'package:lorachat/demo/demo_world.dart';

const testGroup = 'room:${DemoWorld.crewRoom}';

/// Also call it once outside fake time: working out the key is slow, and
/// it's remembered.
Future<Uint8List> groupKey() =>
    MeshCrypto.roomKey(DemoWorld.crewRoom, DemoWorld.crewPassword);

/// [quiet]: waits until the first question about places is over, for tests
/// that count what goes out (PROTOCOL.md §3.6.5).
void joinGroup(FakeAsync fake, ChatService service, {bool quiet = false}) {
  service.joinRoom(DemoWorld.crewRoom, DemoWorld.crewPassword);
  fake.flushMicrotasks();
  if (quiet) fake.elapse(const Duration(seconds: 21));
}
