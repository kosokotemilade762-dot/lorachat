import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';

import '../chat/payload_cipher.dart';
import '../chat/user_id.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';

/// A simulated person (their phone + board) somewhere in the venue.
class DemoPeer {
  factory DemoPeer(String nickname, int nodeId, {bool inRange = true}) {
    // Stand-in public key: deterministic per nickname (real keys arrive in Phase 5).
    final key = Uint8List.fromList(
      const DartSha256().hashSync(utf8.encode('demo-peer:$nickname')).bytes,
    );
    return DemoPeer._(nickname, nodeId, key, userIdFromPublicKey(key), inRange);
  }
  DemoPeer._(
    this.nickname,
    this.nodeId,
    this.publicKey,
    this.userId,
    this.inRange,
  );

  final String nickname;
  final int nodeId;
  final Uint8List publicKey;
  final int userId;

  /// Out-of-range peers were heard once (they show in the peer list) but never ACK.
  final bool inRange;
}

/// A scheduled frame the demo board will "hear" after [delay].
typedef DemoReaction = ({Duration delay, Frame frame});

/// Simulated remote phones for demo mode. They play the *other* ends of
/// conversations, so they may read demo payloads; the demo board itself never does.
class DemoWorld {
  DemoWorld({required this.meshRoomTag, Random? random, PayloadCipher? cipher})
    : _rng = random ?? Random(),
      _cipher = cipher ?? const InsecureDemoCipher();

  final int meshRoomTag;
  final Random _rng;
  final PayloadCipher _cipher;

  final List<DemoPeer> peers = [
    DemoPeer('Ada', 0x2E11),
    DemoPeer('Kofi', 0x5A0C),
    DemoPeer('Mia', 0x7B42),
    DemoPeer('Sam', 0x91F3, inRange: false),
  ];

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

  /// A random in-range peer says something in #mesh.
  Future<Frame> chatterFrame() async {
    final p = inRangePeers[_rng.nextInt(inRangePeers.length)];
    return _roomFrame(p, roomLines[_rng.nextInt(roomLines.length)]);
  }

  /// What the venue does after our board transmits [sent].
  Future<List<DemoReaction>> reactTo(Frame sent) async {
    switch (sent.type) {
      case FrameType.dm:
        final peer = peerOnNode(sent.dst);
        if (peer == null || !peer.inRange) return const [];
        final dm = DmPayload.decode(sent.payload);
        if (dm.toUser != peer.userId) return const [];
        final plain = await _cipher.open(
          'dm:${peer.userId}',
          dm.ciphertext,
          nonce: dm.nonce,
          ad: sent.associatedData(),
        );
        if (plain == null) return const [];
        final phoneUser = InnerPlaintext.decode(plain).sender;
        final mac = await _cipher.ackMac('dm:${peer.userId}', sent.msgId);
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
          reactions.add((
            delay: Duration(milliseconds: 4000 + _rng.nextInt(3000)),
            frame: await _dmFrame(
              peer,
              sent.src,
              phoneUser,
              dmReplies[_rng.nextInt(dmReplies.length)],
            ),
          ));
        }
        return reactions;
      case FrameType.roomMsg:
        if (_rng.nextDouble() >= 0.35) return const [];
        return [
          (
            delay: Duration(milliseconds: 4000 + _rng.nextInt(4000)),
            frame: await chatterFrame(),
          ),
        ];
      default:
        return const [];
    }
  }

  Future<Frame> _roomFrame(DemoPeer p, String text) async {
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
    final ct = await _cipher.seal(
      'room:mesh',
      inner,
      nonce: nonce,
      ad: shell.associatedData(),
    );
    return _withPayload(
      shell,
      RoomMsgPayload(
        roomTag: meshRoomTag,
        nonce: nonce,
        ciphertext: ct,
      ).encode(),
    );
  }

  Future<Frame> _dmFrame(
    DemoPeer p,
    int dstNode,
    int toUser,
    String text,
  ) async {
    final inner = _inner(p, text);
    final nonce = _nonce();
    final shell = Frame(
      type: FrameType.dm,
      ttl: _rng.nextInt(3),
      src: p.nodeId,
      dst: dstNode,
      msgId: randomMsgId(),
      payload: Uint8List(4 + nonceLength + inner.length + macTagLength),
    );
    final ct = await _cipher.seal(
      'dm:${p.userId}',
      inner,
      nonce: nonce,
      ad: shell.associatedData(),
    );
    return _withPayload(
      shell,
      DmPayload(toUser: toUser, nonce: nonce, ciphertext: ct).encode(),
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
