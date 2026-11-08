import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/mesh_crypto.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';

/// A simulated person (their phone + board) somewhere in the venue, with a
/// real X25519 identity so the app's real encryption is exercised end to end.
class DemoPeer {
  DemoPeer._(
    this.nickname,
    this.nodeId,
    this.inRange,
    this.privateKey,
    this.publicKey,
  ) : userId = MeshCrypto.userId(publicKey);

  static Future<DemoPeer> create(
    String nickname,
    int nodeId, {
    bool inRange = true,
  }) async {
    final seed = MeshCrypto.sha256(utf8.encode('demo-peer:$nickname'));
    final (priv, pub) = await MeshCrypto.newIdentityFromSeed(seed);
    return DemoPeer._(nickname, nodeId, inRange, priv, pub);
  }

  final String nickname;
  final int nodeId;
  final Uint8List privateKey;
  final Uint8List publicKey;
  final int userId;

  /// Out-of-range peers were heard once (they show in the peer list) but never ACK.
  final bool inRange;
}

/// A scheduled frame the demo board will "hear" after [delay].
typedef DemoReaction = ({Duration delay, Frame frame});

class _DemoRoom {
  _DemoRoom(this.name, this.key, this.members) : tag = MeshCrypto.roomTag(key);
  final String name;
  final Uint8List key;
  final int tag;
  final List<String> members;
}

/// Simulated remote phones for demo mode. They play the *other* ends of
/// conversations with their own keys; the demo board itself never reads payloads.
class DemoWorld {
  DemoWorld._(this.peers, this._rooms, this._rng);

  /// Demo password room, so joining with a password can be tried without hardware.
  static const crewRoom = '#crew';
  static const crewPassword = 'backstage';

  static Future<DemoWorld> create({Random? random}) async {
    final peers = [
      await DemoPeer.create('Ada', 0x2E11),
      await DemoPeer.create('Kofi', 0x5A0C),
      await DemoPeer.create('Mia', 0x7B42),
      await DemoPeer.create('Sam', 0x91F3, inRange: false),
    ];
    final rooms = [
      _DemoRoom(
        MeshCrypto.meshRoomName,
        await MeshCrypto.roomKey(MeshCrypto.meshRoomName, ''),
        ['Ada', 'Kofi', 'Mia'],
      ),
      _DemoRoom(crewRoom, await MeshCrypto.roomKey(crewRoom, crewPassword), [
        'Kofi',
        'Mia',
      ]),
    ];
    return DemoWorld._(peers, rooms, random ?? Random());
  }

  final List<DemoPeer> peers;
  final List<_DemoRoom> _rooms;
  final Random _rng;

  /// Phones we've heard ANNOUNCE from: board node id -> (user id, public key).
  final Map<int, (int, Uint8List)> _phones = {};

  static const roomLines = [
    'anyone near the sound desk?',
    'water station by gate C has no queue',
    'meet at the left bar after this song',
    'lost my friend in a red hat, stage left?',
    'merch tent is closing in 10 min',
    'this opener is so good',
    'heading to the front, who is in?',
    'phone at 9%, radio still going strong',
  ];

  static const crewLines = [
    'crew: setlist change, encore moved up',
    'crew: meet at the van at 23:30',
    'crew: who has the spare batteries?',
  ];

  static const dmReplies = [
    'on my way!',
    'got it, see you there',
    'cant hear a thing lol, texting is better',
    'where exactly?',
    'yes!! give me 5 min',
  ];

  List<DemoPeer> get inRangePeers => peers.where((p) => p.inRange).toList();

  DemoPeer? peerOnNode(int nodeId) {
    for (final p in peers) {
      if (p.nodeId == nodeId) return p;
    }
    return null;
  }

  DemoPeer _named(String n) => peers.firstWhere((p) => p.nickname == n);

  int randomMsgId() => _rng.nextInt(0xFFFFFFFF) + 1;

  Frame announceFrame(DemoPeer p) => Frame(
    type: FrameType.announce,
    ttl: _rng.nextInt(3),
    src: p.nodeId,
    dst: broadcastId,
    msgId: randomMsgId(),
    payload: AnnouncePayload(
      publicKey: p.publicKey,
      nickname: p.nickname,
    ).encode(),
  );

  /// Someone says something: usually in #mesh, sometimes in #crew.
  Future<Frame> chatterFrame() async {
    final crew = _rng.nextDouble() < 0.3;
    final room = _rooms[crew ? 1 : 0];
    final p = _named(room.members[_rng.nextInt(room.members.length)]);
    final lines = crew ? crewLines : roomLines;
    return _roomFrame(room, p, lines[_rng.nextInt(lines.length)]);
  }

  /// What the venue does after our board transmits [sent].
  Future<List<DemoReaction>> reactTo(Frame sent) async {
    switch (sent.type) {
      case FrameType.announce:
        final a = AnnouncePayload.decode(sent.payload);
        _phones[sent.src] = (MeshCrypto.userId(a.publicKey), a.publicKey);
        return const [];
      case FrameType.dm:
        return _reactToDm(sent);
      case FrameType.roomMsg:
        final tag = RoomMsgPayload.decode(sent.payload).roomTag;
        final room = _rooms.where((r) => r.tag == tag).firstOrNull;
        if (room == null || _rng.nextDouble() >= 0.35) return const [];
        final p = _named(room.members[_rng.nextInt(room.members.length)]);
        final lines = room.name == crewRoom ? crewLines : roomLines;
        return [
          (
            delay: Duration(milliseconds: 4000 + _rng.nextInt(4000)),
            frame: await _roomFrame(room, p, lines[_rng.nextInt(lines.length)]),
          ),
        ];
      default:
        return const [];
    }
  }

  Future<List<DemoReaction>> _reactToDm(Frame sent) async {
    final peer = peerOnNode(sent.dst);
    final phone = _phones[sent.src];
    if (peer == null || !peer.inRange || phone == null) return const [];
    final (phoneUser, phonePub) = phone;
    final dm = DmPayload.decode(sent.payload);
    if (dm.toUser != peer.userId) return const [];
    final key = await MeshCrypto.dmKey(
      peer.privateKey,
      phonePub,
      peer.userId,
      phoneUser,
    );
    final plain = await MeshCrypto.open(
      key,
      dm.nonce,
      dm.ciphertext,
      sent.associatedData(),
    );
    if (plain == null || InnerPlaintext.decode(plain).sender != phoneUser) {
      return const [];
    }

    final mac = await MeshCrypto.ackMac(key, sent.msgId);
    final reactions = <DemoReaction>[
      (
        delay: Duration(milliseconds: 1200 + _rng.nextInt(1400)),
        frame: Frame(
          type: FrameType.dmAck,
          ttl: _rng.nextInt(3),
          src: peer.nodeId,
          dst: sent.src,
          msgId: randomMsgId(),
          payload: DmAckPayload(
            toUser: phoneUser,
            ackedMsgId: sent.msgId,
            mac: mac,
          ).encode(),
        ),
      ),
    ];
    if (_rng.nextDouble() < 0.6) {
      final text = dmReplies[_rng.nextInt(dmReplies.length)];
      final inner = _inner(peer, text);
      final nonce = _nonce();
      final shell = Frame(
        type: FrameType.dm,
        ttl: _rng.nextInt(3),
        src: peer.nodeId,
        dst: sent.src,
        msgId: randomMsgId(),
        payload: Uint8List(4 + nonceLength + inner.length + macTagLength),
      );
      final ct = await MeshCrypto.seal(
        key,
        nonce,
        inner,
        shell.associatedData(),
      );
      reactions.add((
        delay: Duration(milliseconds: 4000 + _rng.nextInt(3000)),
        frame: _withPayload(
          shell,
          DmPayload(toUser: phoneUser, nonce: nonce, ciphertext: ct).encode(),
        ),
      ));
    }
    return reactions;
  }

  Future<Frame> _roomFrame(_DemoRoom room, DemoPeer p, String text) async {
    final inner = _inner(p, text);
    final nonce = _nonce();
    final shell = Frame(
      type: FrameType.roomMsg,
      ttl: _rng.nextInt(3),
      src: p.nodeId,
      dst: broadcastId,
      msgId: randomMsgId(),
      payload: Uint8List(2 + nonceLength + inner.length + macTagLength),
    );
    final ct = await MeshCrypto.seal(
      room.key,
      nonce,
      inner,
      shell.associatedData(),
    );
    return _withPayload(
      shell,
      RoomMsgPayload(roomTag: room.tag, nonce: nonce, ciphertext: ct).encode(),
    );
  }

  Uint8List _inner(DemoPeer p, String text) => InnerPlaintext(
    sender: p.userId,
    sentAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    text: text,
  ).encode();

  Uint8List _nonce() =>
      Uint8List.fromList(List.generate(nonceLength, (_) => _rng.nextInt(256)));

  static Frame _withPayload(Frame f, Uint8List payload) => Frame(
    type: f.type,
    ttl: f.ttl,
    flags: f.flags,
    src: f.src,
    dst: f.dst,
    msgId: f.msgId,
    payload: payload,
  );
}
