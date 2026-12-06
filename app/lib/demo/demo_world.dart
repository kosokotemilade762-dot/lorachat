import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/mesh_crypto.dart';
import '../geo/geo.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';

/// A simulated person (their phone + board) somewhere in the venue, with a
/// real X25519 identity so the app's real encryption is exercised end to end.
class DemoPeer {
  DemoPeer._(this.nickname, this.nodeId, this.inRange);

  static Future<DemoPeer> create(
    String nickname,
    int nodeId, {
    bool inRange = true,
  }) async {
    final p = DemoPeer._(nickname, nodeId, inRange);
    await p._setKey('demo-peer:$nickname');
    return p;
  }

  final String nickname;
  final int nodeId;
  late Uint8List privateKey;
  late Uint8List publicKey;
  late int userId;
  int _generation = 0;

  Future<void> _setKey(String seedText) async {
    final (priv, pub) = await MeshCrypto.newIdentityFromSeed(
      MeshCrypto.sha256(utf8.encode(seedText)),
    );
    privateKey = priv;
    publicKey = pub;
    userId = MeshCrypto.userId(pub);
  }

  /// Simulates reinstalling the app: same nickname and board, new key.
  Future<void> newKey() async {
    _generation++;
    await _setKey('demo-peer:$nickname:$_generation');
  }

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
  DemoWorld._(this.peers, this._rooms, this._rng, this.ackLossRate);

  /// Demo password room, so joining with a password can be tried without hardware.
  static const crewRoom = '#crew';
  static const crewPassword = 'backstage';

  static const _nicknames = ['Ada', 'Kofi', 'Mia', 'Sam'];

  /// User ids of every simulated person, including the new keys from
  /// "Simulate: … gets a new key" (up to 10 per person). Phones use this to
  /// delete demo data saved by older builds.
  static Future<Set<int>> allDemoUserIds() async {
    final ids = <int>{};
    for (final name in _nicknames) {
      final p = await DemoPeer.create(name, 0);
      ids.add(p.userId);
      for (var i = 0; i < 10; i++) {
        await p.newKey();
        ids.add(p.userId);
      }
    }
    return ids;
  }

  /// Room tag of the demo #crew room (its password is public, so it's demo-only).
  static Future<int> crewRoomTag() async =>
      MeshCrypto.roomTag(await MeshCrypto.roomKey(crewRoom, crewPassword));

  /// [ackLossRate]: chance that the ACK for a DM's first transmission is
  /// "lost on the air", so the app's retry (PLAN.md §7.2) can be seen working.
  static Future<DemoWorld> create({
    Random? random,
    double ackLossRate = 0.25,
  }) async {
    final peers = [
      await DemoPeer.create(_nicknames[0], 0x2E11),
      await DemoPeer.create(_nicknames[1], 0x5A0C),
      await DemoPeer.create(_nicknames[2], 0x7B42),
      await DemoPeer.create(_nicknames[3], 0x91F3, inRange: false),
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
    return DemoWorld._(peers, rooms, random ?? Random(), ackLossRate);
  }

  final double ackLossRate;

  /// Where the venue is. The app moves it to your real position once GPS
  /// has a fix, so the demo people are around you and the compass can be
  /// tried by actually walking (DECISIONS #59).
  GeoPoint anchor = defaultAnchor;

  /// A park, used until GPS has a fix (and in the web preview).
  static const defaultAnchor = GeoPoint(51.5079, -0.1657);

  /// Where each demo person stands, in metres (north, east) from [anchor].
  static const _offsets = {
    'Ada': (140.0, 110.0),
    'Kofi': (-260.0, 60.0),
    'Mia': (30.0, -95.0),
    'Sam': (900.0, -700.0),
  };

  /// Ada walks towards you over this many live updates.
  static const adaWalkSteps = 30;

  /// [p]'s position; Ada's comes closer with each [step] of her live share.
  GeoFix positionOf(DemoPeer p, {int step = 0}) {
    final (n, e) = _offsets[p.nickname] ?? (0.0, 0.0);
    final k = p.nickname == 'Ada'
        ? 1 - 0.8 * (step.clamp(0, adaWalkSteps) / adaWalkSteps)
        : 1.0;
    return GeoFix(
      Geo.offset(anchor, northM: n * k, eastM: e * k),
      accuracyM: 6 + _rng.nextInt(6).toDouble(),
      at: DateTime.now(),
    );
  }

  /// [p] drops a pin in #mesh.
  Future<Frame> pinFrame(DemoPeer p) => _roomFrameInner(
    _rooms[0],
    p,
    _locationInner(p, positionOf(p), LocationMode.pin, 0),
  );

  /// One update of Ada-style live sharing, sent to you by DM ([end]: the
  /// share stops). Null until your phone has announced itself.
  Future<Frame?> liveFrame(
    DemoPeer p,
    int phoneNode,
    int step, {
    bool end = false,
  }) async {
    final phone = _phones[phoneNode];
    if (phone == null) return null;
    final (phoneUser, phonePub) = phone;
    final key = await MeshCrypto.dmKey(
      p.privateKey,
      phonePub,
      p.userId,
      phoneUser,
    );
    final left = (adaWalkSteps - step).clamp(1, 255);
    return _dmFrame(
      p,
      phoneNode,
      key,
      phoneUser,
      _locationInner(
        p,
        positionOf(p, step: step),
        end ? LocationMode.liveEnd : LocationMode.live,
        end ? 0 : left,
      ),
    );
  }

  /// [p] sends (or cancels) an SOS in #mesh.
  Future<Frame> sosFrame(DemoPeer p, {required bool active}) {
    final f = positionOf(p);
    return _roomFrameInner(
      _rooms[0],
      p,
      InnerPlaintext.sos(
        sender: p.userId,
        sentAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        sos: SosBody(
          latE7: f.point.latE7,
          lonE7: f.point.lonE7,
          accuracy: f.accuracyByte,
          active: active,
        ),
        note: active ? 'twisted my ankle by the food trucks' : '',
      ).encode(),
    );
  }

  Uint8List _locationInner(
    DemoPeer p,
    GeoFix f,
    LocationMode mode,
    int minutes,
  ) => InnerPlaintext.location(
    sender: p.userId,
    sentAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    location: LocationBody(
      latE7: f.point.latE7,
      lonE7: f.point.lonE7,
      accuracy: f.accuracyByte,
      mode: mode,
      minutesLeft: minutes,
    ),
  ).encode();

  /// SOS msg senders we've already answered (one "on my way" per SOS).
  final Set<int> _sosAnswered = {};

  /// DM msg_ids each peer has already received (a retry reuses the msg_id).
  final Map<String, Set<int>> _dmsReceived = {};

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
        final payload = RoomMsgPayload.decode(sent.payload);
        final room = _rooms.where((r) => r.tag == payload.roomTag).firstOrNull;
        if (room == null) return const [];
        final plain = await MeshCrypto.open(
          room.key,
          payload.nonce,
          payload.ciphertext,
          sent.associatedData(),
        );
        if (plain == null) return const [];
        final InnerPlaintext got;
        try {
          got = InnerPlaintext.decode(plain);
        } on PayloadFormatException {
          return const [];
        }
        if (got.isReaction) return const [];
        final sos = got.sos;
        if (sos != null) {
          // Someone nearby answers your SOS once.
          if (!sos.active || !_sosAnswered.add(got.sender)) return const [];
          final kofi = _named('Kofi');
          return [
            (
              delay: Duration(milliseconds: 3000 + _rng.nextInt(2000)),
              frame: await _roomFrame(room, kofi, 'saw your SOS, on my way!'),
            ),
          ];
        }
        // Live updates are background noise; nobody replies to them.
        if (got.location != null && got.location!.mode != LocationMode.pin) {
          return const [];
        }
        DemoPeer member() =>
            _named(room.members[_rng.nextInt(room.members.length)]);
        final out = <DemoReaction>[];
        if (_rng.nextDouble() < reactRate) {
          final fan = member();
          out.add((
            delay: Duration(milliseconds: 2000 + _rng.nextInt(3000)),
            frame: await _roomFrameInner(room, fan, _reaction(fan, sent.msgId)),
          ));
        }
        if (_rng.nextDouble() < 0.35) {
          final p = member();
          final lines = room.name == crewRoom ? crewLines : roomLines;
          final quote = _rng.nextDouble() < quoteRate ? sent.msgId : null;
          out.add((
            delay: Duration(milliseconds: 4000 + _rng.nextInt(4000)),
            frame: await _roomFrameInner(
              room,
              p,
              _inner(p, lines[_rng.nextInt(lines.length)], replyTo: quote),
            ),
          ));
        }
        return out;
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
    if (plain == null) return const [];
    final InnerPlaintext got;
    try {
      got = InnerPlaintext.decode(plain);
    } on PayloadFormatException {
      return const [];
    }
    if (got.sender != phoneUser) return const [];

    final firstCopy = (_dmsReceived[peer.nickname] ??= {}).add(sent.msgId);
    final mac = await MeshCrypto.ackMac(key, sent.msgId);
    final reactions = <DemoReaction>[];
    // Lost ACK: they got the message, but our board never hears the ACK.
    final ackLost = firstCopy && _rng.nextDouble() < ackLossRate;
    if (!ackLost) {
      reactions.add((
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
      ));
    }
    // Your reactions and live updates get an ACK and nothing else.
    final quiet =
        got.isReaction ||
        (got.location != null && got.location!.mode != LocationMode.pin);
    if (!firstCopy || quiet) return reactions;
    final roll = _rng.nextDouble();
    if (roll < reactRate) {
      // They tap a reaction on your message (PROTOCOL.md §3.6.1).
      reactions.add((
        delay: Duration(milliseconds: 2500 + _rng.nextInt(2000)),
        frame: await _dmFrame(
          peer,
          sent.src,
          key,
          phoneUser,
          _reaction(peer, sent.msgId),
        ),
      ));
    }
    if (_rng.nextDouble() < 0.6) {
      final text = dmReplies[_rng.nextInt(dmReplies.length)];
      // Sometimes they swipe-reply, quoting what you said.
      final quote = _rng.nextDouble() < quoteRate ? sent.msgId : null;
      reactions.add((
        delay: Duration(milliseconds: 4000 + _rng.nextInt(3000)),
        frame: await _dmFrame(
          peer,
          sent.src,
          key,
          phoneUser,
          _inner(peer, text, replyTo: quote),
        ),
      ));
    }
    return reactions;
  }

  /// Chance that someone reacts to / quotes a message of yours.
  static const reactRate = 0.35;
  static const quoteRate = 0.4;

  /// A DM from [peer] to the phone on [phoneNode], or null if that phone
  /// hasn't announced itself yet (demo control "Ada messages you").
  Future<Frame?> dmToPhone(DemoPeer peer, int phoneNode, String text) async {
    final phone = _phones[phoneNode];
    if (phone == null) return null;
    final (phoneUser, phonePub) = phone;
    final key = await MeshCrypto.dmKey(
      peer.privateKey,
      phonePub,
      peer.userId,
      phoneUser,
    );
    return _dmFrame(peer, phoneNode, key, phoneUser, _inner(peer, text));
  }

  Future<Frame> _dmFrame(
    DemoPeer peer,
    int phoneNode,
    Uint8List key,
    int phoneUser,
    Uint8List inner,
  ) async {
    final nonce = _nonce();
    final shell = Frame(
      type: FrameType.dm,
      ttl: _rng.nextInt(3),
      src: peer.nodeId,
      dst: phoneNode,
      msgId: randomMsgId(),
      payload: Uint8List(4 + nonceLength + inner.length + macTagLength),
    );
    final ct = await MeshCrypto.seal(key, nonce, inner, shell.associatedData());
    return _withPayload(
      shell,
      DmPayload(toUser: phoneUser, nonce: nonce, ciphertext: ct).encode(),
    );
  }

  Future<Frame> _roomFrame(_DemoRoom room, DemoPeer p, String text) =>
      _roomFrameInner(room, p, _inner(p, text));

  Future<Frame> _roomFrameInner(
    _DemoRoom room,
    DemoPeer p,
    Uint8List inner,
  ) async {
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

  Uint8List _inner(DemoPeer p, String text, {int? replyTo}) => InnerPlaintext(
    sender: p.userId,
    sentAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    text: text,
    replyTo: replyTo,
  ).encode();

  /// Mostly hearts and thumbs up, like real people.
  Uint8List _reaction(DemoPeer p, int msgId) => InnerPlaintext.reaction(
    sender: p.userId,
    sentAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    reactsTo: msgId,
    reaction: const [1, 1, 2, 2, 4, 5][_rng.nextInt(6)],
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
