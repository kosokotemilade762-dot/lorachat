import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/mesh_crypto.dart';
import '../geo/geo.dart';
import '../media/image_chunks.dart';
import '../protocol/frame.dart';
import '../protocol/image_payloads.dart';
import '../protocol/payloads.dart';
import 'demo_image.dart';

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

  /// In their QR code; gets you their profile.
  final Uint8List profileCode = Uint8List.fromList(
    List.generate(profileCodeLength, (i) => 0x40 + i),
  );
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
  DemoWorld._(
    this.peers,
    this._rooms,
    this._rng,
    this.ackLossRate,
    this.imageLossRate,
  );

  /// Demo password room, so joining with a password can be tried without hardware.
  static const crewRoom = '#crew';
  static const crewPassword = 'backstage';

  /// [ackLossRate]: chance that the ACK for a DM's first transmission is
  /// "lost on the air", so the app's retry (PLAN.md §7.2) can be seen working.
  /// [imageLossRate]: chance that each thumbnail chunk a demo person sends
  /// you is lost the first time, so re-requests (PROTOCOL.md §3.8.5) show.
  static Future<DemoWorld> create({
    Random? random,
    double ackLossRate = 0.25,
    double imageLossRate = 0.2,
  }) async {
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
    return DemoWorld._(
      peers,
      rooms,
      random ?? Random(),
      ackLossRate,
      imageLossRate,
    );
  }

  /// The demo board's clock, so that votes aren't from another day.
  DateTime Function() now = DateTime.now;

  final double ackLossRate;
  final double imageLossRate;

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
    int? minutesLeft, // 255 = until stopped (DECISIONS #83)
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
    final left = minutesLeft ?? (adaWalkSteps - step).clamp(1, 254);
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

  /// [p] sends (or cancels) a private SOS in #crew. Only shows if you joined.
  Future<Frame> crewSosFrame(DemoPeer p, int sosId, {required bool active}) {
    final f = positionOf(p);
    return _roomFrameInner(
      _rooms[1],
      p,
      _extInner(
        p,
        GroupSosBody(
          sosId: sosId,
          sos: SosBody(
            latE7: f.point.latE7,
            lonE7: f.point.lonE7,
            accuracy: f.accuracyByte,
            active: active,
          ),
          type: 2, // lost
          note: 'by the food trucks',
        ),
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
      case FrameType.imgOffer:
        return _reactToImageOffer(sent);
      case FrameType.imgChunk:
        return _reactToImageChunk(sent);
      case FrameType.imgReq:
        return _reactToImageRequest(sent);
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
        if (got.ext != null) return _reactToExt(room, sent, got.ext!);
        final sos = got.sos;
        if (sos != null) {
          // Someone nearby answers each SOS once.
          if (!sos.active) _sosAnswered.remove(got.sender);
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
        // Up to two members ACK a room text (PROTOCOL.md §5.11); each ACK
        // may get lost like a DM_ACK.
        if (got.location == null) {
          final ackers = room.members.take(2).map(_named).toList();
          for (final a in ackers) {
            if (_rng.nextDouble() < ackLossRate) continue;
            out.add((
              delay: Duration(milliseconds: 1500 + _rng.nextInt(3500)),
              frame: Frame(
                type: FrameType.roomAck,
                ttl: 0, // room ACKs go one hop (PROTOCOL.md §5.11)
                src: a.nodeId,
                dst: broadcastId,
                msgId: randomMsgId(),
                payload: RoomAckPayload(
                  roomTag: room.tag,
                  ackedSrc: sent.src,
                  ackedMsgId: sent.msgId,
                  mac: await MeshCrypto.roomAckMac(
                    room.key,
                    a.nodeId,
                    sent.src,
                    sent.msgId,
                  ),
                ).encode(),
              ),
            ));
          }
        }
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

  final Set<int> _extSeen = {};

  /// Polls get votes, a private SOS gets "I see it"; the rest is quiet.
  Future<List<DemoReaction>> _reactToExt(
    _DemoRoom room,
    Frame sent,
    ExtBody ext,
  ) async {
    final once = switch (ext) {
      PollBody() => sent.msgId,
      GroupSosBody() => ext.sosId,
      _ => null,
    };
    if (once == null || !_extSeen.add(once)) return const [];
    final me = _phones[sent.src]?.$1;
    final out = <DemoReaction>[];
    for (final p in room.members.map(_named)) {
      final answer = switch (ext) {
        PollBody() => VoteBody(
          poll: sent.msgId,
          choice: _rng.nextInt(ext.choices.length),
        ),
        GroupSosBody() when ext.sos.active && me != null => SosSeenBody(
          toUser: me,
          sosId: ext.sosId,
        ),
        _ => null,
      };
      if (answer == null) continue;
      out.add((
        delay: Duration(milliseconds: 2500 + _rng.nextInt(5000)),
        frame: await _roomFrameInner(room, p, _extInner(p, answer)),
      ));
    }
    return out;
  }

  Uint8List _extInner(DemoPeer p, ExtBody ext) => InnerPlaintext.extended(
    sender: p.userId,
    sentAt: now().millisecondsSinceEpoch ~/ 1000,
    ext: ext,
  ).encode();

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
    final ext = got.ext;
    if (firstCopy && ext is ProfileReqBody) {
      reactions.addAll(await _answerProfile(peer, sent.src, key, phoneUser));
    }
    // Your reactions and live updates get an ACK and nothing else.
    final quiet =
        got.isReaction ||
        got.ext != null ||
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

  static const _bios = {
    'Ada': ('Front row or nothing. Ask me about synths.', 0x05000301),
    'Kofi': ('Here for the drums 🥁', 0x04020103),
    'Mia': ('Lost my friends again', 0x03010504),
    'Sam': ('Bar, then stage B', 0x06070606),
  };

  /// You scanned [peer]: their profile, and Ada also has a picture.
  Future<List<DemoReaction>> _answerProfile(
    DemoPeer peer,
    int phoneNode,
    Uint8List key,
    int phoneUser,
  ) async {
    final (bio, avatar) = _bios[peer.nickname]!;
    final hasPicture = peer.nickname == 'Ada';
    final profile = _extInner(
      peer,
      ProfileBody(
        version: 1,
        avatar: avatar,
        pic: hasPicture ? 1 : 0,
        bio: bio,
      ),
    );
    final offer = hasPicture
        ? await imageToPhone(peer, phoneNode, mime: imageMimeProfile)
        : null;
    return [
      (
        delay: const Duration(milliseconds: 2500),
        frame: await _dmFrame(peer, phoneNode, key, phoneUser, profile),
      ),
      if (offer != null)
        (delay: const Duration(milliseconds: 3500), frame: offer),
    ];
  }

  // ---------------------------------------------------------------- thumbnails

  /// Thumbnails you're sending to demo people ("node:imgId").
  final Map<String, _DemoIncoming> _imagesIn = {};

  /// Thumbnails demo people offered you (by img_id).
  final Map<int, _DemoOutgoing> _imagesOut = {};

  /// DM key between [peer] and the phone on [phoneNode] (null if that phone
  /// hasn't announced itself).
  Future<(Uint8List, int)?> _keyWithPhone(DemoPeer peer, int phoneNode) async {
    final phone = _phones[phoneNode];
    if (phone == null) return null;
    final (phoneUser, phonePub) = phone;
    final key = await MeshCrypto.dmKey(
      peer.privateKey,
      phonePub,
      peer.userId,
      phoneUser,
    );
    return (key, phoneUser);
  }

  /// You sent an in-range person a thumbnail: they ACK the offer and ask for
  /// every chunk at once, like the app does when someone taps "load".
  Future<List<DemoReaction>> _reactToImageOffer(Frame sent) async {
    final peer = peerOnNode(sent.dst);
    if (peer == null || !peer.inRange) return const [];
    final k = await _keyWithPhone(peer, sent.src);
    if (k == null) return const [];
    final (key, phoneUser) = k;
    final ImgOfferPayload p;
    final ImageOfferInner offer;
    try {
      p = ImgOfferPayload.decode(sent.payload);
      if (p.toUser != peer.userId) return const [];
      final plain = await MeshCrypto.open(
        key,
        p.nonce,
        p.ciphertext,
        sent.associatedData(),
      );
      if (plain == null) return const [];
      offer = ImageOfferInner.decode(plain);
    } on PayloadFormatException {
      return const [];
    }
    if (offer.sender != phoneUser) return const [];
    final out = <DemoReaction>[
      (
        delay: Duration(milliseconds: 1200 + _rng.nextInt(1000)),
        frame: Frame(
          type: FrameType.dmAck,
          ttl: _rng.nextInt(3),
          src: peer.nodeId,
          dst: sent.src,
          msgId: randomMsgId(),
          payload: DmAckPayload(
            toUser: phoneUser,
            ackedMsgId: sent.msgId,
            mac: await MeshCrypto.ackMac(key, sent.msgId),
          ).encode(),
        ),
      ),
    ];
    final id = '${peer.nodeId}:${offer.imgId}';
    if (_imagesIn.containsKey(id)) return out; // a retried offer
    final img = _DemoIncoming(
      peer: peer,
      phoneNode: sent.src,
      phoneUser: phoneUser,
      dmKey: key,
      imageKey: await MeshCrypto.imageKey(key, offer.keySalt),
      offer: offer,
    );
    _imagesIn[id] = img;
    if (img.assembly.isComplete) return out;
    out.add((
      delay: Duration(milliseconds: 2500 + _rng.nextInt(1500)),
      frame: await _imageRequest(img, img.assembly.missing),
    ));
    return out;
  }

  Future<Frame> _imageRequest(_DemoIncoming img, List<int> want) async {
    final bitmap = imageBitmap(want, img.assembly.chunks);
    return Frame(
      type: FrameType.imgReq,
      ttl: _rng.nextInt(3),
      src: img.peer.nodeId,
      dst: img.phoneNode,
      msgId: randomMsgId(),
      payload: ImgReqPayload(
        toUser: img.phoneUser,
        imgId: img.offer.imgId,
        bitmap: bitmap,
        mac: await MeshCrypto.imageReqMac(img.dmKey, img.offer.imgId, bitmap),
      ).encode(),
    );
  }

  /// A chunk of your thumbnail reached them. Once it's whole they say
  /// "done" and sometimes reply.
  Future<List<DemoReaction>> _reactToImageChunk(Frame sent) async {
    final peer = peerOnNode(sent.dst);
    if (peer == null) return const [];
    final ImgChunkPayload c;
    try {
      c = ImgChunkPayload.decode(sent.payload);
    } on PayloadFormatException {
      return const [];
    }
    final img = _imagesIn['${peer.nodeId}:${c.imgId}'];
    if (img == null || img.done || c.idx >= img.assembly.chunks) {
      return const [];
    }
    final data = await MeshCrypto.openImageChunk(
      img.imageKey,
      c.imgId,
      c.idx,
      c.ciphertext,
    );
    if (data == null || !img.assembly.add(c.idx, data)) return const [];
    if (!img.assembly.isComplete) return const [];
    img.done = true;
    final out = <DemoReaction>[
      (
        delay: Duration(milliseconds: 1500 + _rng.nextInt(1000)),
        frame: await _imageRequest(img, const []), // "done"
      ),
    ];
    if (_rng.nextDouble() < 0.7) {
      const replies = ['cute!', 'nice pic', 'ha, love it', 'where is that?'];
      out.add((
        delay: Duration(milliseconds: 5000 + _rng.nextInt(3000)),
        frame: await _dmFrame(
          peer,
          img.phoneNode,
          img.dmKey,
          img.phoneUser,
          _inner(peer, replies[_rng.nextInt(replies.length)]),
        ),
      ));
    }
    return out;
  }

  /// A thumbnail offer from [peer] to the phone on [phoneNode] (demo control
  /// "Ada sends a thumbnail"), or null if that phone hasn't announced itself.
  Future<Frame?> imageToPhone(
    DemoPeer peer,
    int phoneNode, {
    int mime = imageMimeWebp,
  }) async {
    final k = await _keyWithPhone(peer, phoneNode);
    if (k == null) return null;
    final (key, phoneUser) = k;
    final keySalt = Uint8List.fromList(
      List.generate(imageKeySaltLength, (_) => _rng.nextInt(256)),
    );
    final imageKey = await MeshCrypto.imageKey(key, keySalt);
    var imgId = _rng.nextInt(0x10000);
    while (_imagesOut.containsKey(imgId)) {
      imgId = (imgId + 1) & 0xFFFF;
    }
    final parts = splitImage(demoThumbnail);
    final sealed = <Uint8List?>[null];
    for (var i = 1; i < parts.length; i++) {
      sealed.add(await MeshCrypto.sealImageChunk(imageKey, imgId, i, parts[i]));
    }
    _imagesOut[imgId] = _DemoOutgoing(
      peer: peer,
      phoneNode: phoneNode,
      phoneUser: phoneUser,
      dmKey: key,
      sealed: sealed,
    );
    final inner = ImageOfferInner(
      sender: peer.userId,
      sentAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      imgId: imgId,
      keySalt: keySalt,
      size: demoThumbnail.length,
      hash8: imageHash8(demoThumbnail),
      width: demoThumbnailWidth,
      height: demoThumbnailHeight,
      chunk0: parts[0],
      mime: mime,
    ).encode();
    final nonce = _nonce();
    final shell = Frame(
      type: FrameType.imgOffer,
      ttl: _rng.nextInt(3),
      src: peer.nodeId,
      dst: phoneNode,
      msgId: randomMsgId(),
      payload: Uint8List(4 + nonceLength + inner.length + macTagLength),
    );
    final ct = await MeshCrypto.seal(key, nonce, inner, shell.associatedData());
    return _withPayload(
      shell,
      ImgOfferPayload(toUser: phoneUser, nonce: nonce, ciphertext: ct).encode(),
    );
  }

  /// You tapped one of their thumbnails: they send the chunks you asked for,
  /// a little over a second apart. Some get "lost" the first time.
  Future<List<DemoReaction>> _reactToImageRequest(Frame sent) async {
    final ImgReqPayload req;
    try {
      req = ImgReqPayload.decode(sent.payload);
    } on PayloadFormatException {
      return const [];
    }
    final img = _imagesOut[req.imgId];
    if (img == null || img.peer.nodeId != sent.dst) return const [];
    if (req.toUser != img.peer.userId) return const [];
    if (req.bitmap.length != imageBitmapLength(img.sealed.length)) {
      return const [];
    }
    final mac = await MeshCrypto.imageReqMac(img.dmKey, req.imgId, req.bitmap);
    if (!_sameBytes(mac, req.mac)) return const [];
    if (req.isDone) {
      _imagesOut.remove(req.imgId);
      return const [];
    }
    final out = <DemoReaction>[];
    var t = 800;
    for (final idx in imageBitmapIndexes(req.bitmap, img.sealed.length)) {
      t += 900 + _rng.nextInt(600);
      final firstTime = img.sentOnce.add(idx);
      if (firstTime && _rng.nextDouble() < imageLossRate) continue; // lost
      out.add((
        delay: Duration(milliseconds: t),
        frame: Frame(
          type: FrameType.imgChunk,
          ttl: _rng.nextInt(3),
          src: img.peer.nodeId,
          dst: img.phoneNode,
          msgId: randomMsgId(),
          payload: ImgChunkPayload(
            imgId: req.imgId,
            idx: idx,
            ciphertext: img.sealed[idx]!,
          ).encode(),
        ),
      ));
    }
    return out;
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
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

/// A thumbnail the phone is sending to a demo person.
class _DemoIncoming {
  _DemoIncoming({
    required this.peer,
    required this.phoneNode,
    required this.phoneUser,
    required this.dmKey,
    required this.imageKey,
    required this.offer,
  }) : assembly = ImageAssembly(
         size: offer.size,
         hash8: offer.hash8,
         chunk0: offer.chunk0,
       );
  final DemoPeer peer;
  final int phoneNode;
  final int phoneUser;
  final Uint8List dmKey;
  final Uint8List imageKey;
  final ImageOfferInner offer;
  final ImageAssembly assembly;
  bool done = false;
}

/// A thumbnail a demo person offered the phone.
class _DemoOutgoing {
  _DemoOutgoing({
    required this.peer,
    required this.phoneNode,
    required this.phoneUser,
    required this.dmKey,
    required this.sealed,
  });
  final DemoPeer peer;
  final int phoneNode;
  final int phoneUser;
  final Uint8List dmKey;
  final List<Uint8List?> sealed;
  final Set<int> sentOnce = {};
}
