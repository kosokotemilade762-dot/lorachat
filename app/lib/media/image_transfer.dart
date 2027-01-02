import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/payload_cipher.dart';
import '../crypto/mesh_crypto.dart';
import '../protocol/ble_message.dart';
import '../protocol/frame.dart';
import '../protocol/image_payloads.dart';
import '../protocol/payloads.dart';
import 'image_chunks.dart';
import 'image_shrink.dart';

/// Moving thumbnails between two phones (PROTOCOL.md §3.8.5).
///
/// Sender: [newOffer] encrypts the chunks once and keeps them; ChatService
/// sends the offer like a DM; [onRequest] answers IMG_REQ by sending the asked
/// chunks, one or two at a time (each waits for the board's TX_DONE).
///
/// Receiver: [onOffer] remembers the offer; [load] (the user tapped) asks for
/// every missing chunk; [onChunk] collects them; when chunks stop arriving it
/// asks again for what's still missing, for up to [giveUpAfter].
///
/// The E220 has no acknowledgements, so these bitmap requests are the only
/// way lost chunks come back.

enum IncomingImageState {
  /// Offer received; shows "Tap to load".
  offered,

  /// Asking for chunks.
  loading,

  /// All chunks in and the hash matched.
  complete,

  /// Gave up after [ImageTransfers.giveUpAfter]; the user can tap to try again.
  incomplete,

  /// All chunks in but the hash didn't match (shouldn't happen).
  failed,
}

/// An image someone is sending us.
class IncomingImage {
  IncomingImage._({
    required this.peerUserId,
    required this.peerNodeId,
    required this.offerMsgId,
    required this.offer,
    required this.imageKey,
    required this.near,
  }) : assembly = ImageAssembly(
         size: offer.size,
         hash8: offer.hash8,
         chunk0: offer.chunk0,
       );

  /// It came phone to phone, so the rest does too.
  final bool near;

  final int peerUserId;
  int peerNodeId;

  /// msg_id of the IMG_OFFER frame; also the chat bubble's id.
  final int offerMsgId;
  final ImageOfferInner offer;

  /// This image's key (PROTOCOL.md §3.8.1). Stays in RAM only.
  final Uint8List imageKey;
  final ImageAssembly assembly;

  IncomingImageState state = IncomingImageState.offered;
  DateTime? loadStartedAt;
  int requestsSent = 0;
  Uint8List? bytes; // the finished image (state complete)

  Timer? _stallTimer;
  Timer? _giveUpTimer;

  String get key => ImageTransfers.keyOf(peerUserId, offerMsgId);
  int get received => assembly.received;
  int get chunks => assembly.chunks;
  double get progress => received / chunks;
  bool get isDone =>
      state == IncomingImageState.complete ||
      state == IncomingImageState.failed;

  void _cancelTimers() {
    _stallTimer?.cancel();
    _giveUpTimer?.cancel();
    _stallTimer = null;
    _giveUpTimer = null;
  }
}

/// An image we're sending, kept so we can answer requests.
class OutgoingImage {
  OutgoingImage._({
    required this.peerUserId,
    required this.peerNodeId,
    required this.offerMsgId,
    required this.imgId,
    required this.sealed,
    required this.lastActivity,
    required this.near,
  });

  /// Offered phone to phone: only answered there.
  final bool near;

  final int peerUserId;
  int peerNodeId;
  final int offerMsgId;
  final int imgId;

  /// Encrypted chunks 1…n-1 (index 0 is null: chunk 0 rides in the offer).
  final List<Uint8List?> sealed;
  DateTime lastActivity;

  /// Chunk frames the board has transmitted so far (incl. resends).
  int chunksSent = 0;

  /// The receiver told us it has everything (or gave up).
  bool finished = false;

  int get chunks => sealed.length;
}

class _QueuedChunk {
  _QueuedChunk(this.image, this.idx);
  final OutgoingImage image;
  final int idx;
  Timer? timeout;
}

class ImageTransfers {
  ImageTransfers({
    required this.cipher,
    required this.send,
    required this.myUserId,
    required this.now,
    Random? random,
    this.ttl = 3,
    this.cacheFor = const Duration(minutes: 10),
    this.giveUpAfter = const Duration(minutes: 2),
    this.requestSlack = const Duration(seconds: 6),
    this.maxInFlight = 2,
  }) : _rng = random ?? Random.secure();

  final PayloadCipher cipher;

  /// Hands one BLE message to the board.
  final Future<void> Function(BleSend) send;

  /// The same to phones nearby, for pictures offered there.
  Future<void> Function(BleSend)? sendNear;

  Future<void> _out(BleSend m, {required bool near}) async =>
      near ? await sendNear?.call(m) : await send(m);
  final int Function() myUserId;
  final DateTime Function() now;
  final Random _rng;
  int ttl;

  /// Sender keeps an image this long after the last request (PROTOCOL §3.8.5).
  final Duration cacheFor;

  /// Receiver stops asking this long after the tap.
  final Duration giveUpAfter;

  /// Extra wait on top of the expected chunk time before asking again
  /// (covers relays and the board's queue).
  final Duration requestSlack;

  /// Our chunk frames handed to the board but not yet TX_DONE.
  final int maxInFlight;

  /// Called when an incoming image changes (new chunk, state) and when an
  /// outgoing image sends a chunk or finishes.
  void Function(IncomingImage)? onIncomingChanged;
  void Function(OutgoingImage)? onOutgoingChanged;

  final Map<String, IncomingImage> _incoming = {};
  final Map<String, OutgoingImage> _outgoing = {};

  /// (person, image id) of offers still being encrypted.
  final Set<(int, int)> _reserved = {};
  bool _disposed = false;
  final List<_QueuedChunk> _queue = [];
  final Map<int, _QueuedChunk> _inFlight = {}; // frame msg_id -> chunk
  Timer? _retryPump;
  DateTime? _pauseUntil; // after QUEUE_FULL / RATE_LIMITED
  Timer? _sweep;

  /// Last STATUS from the board (null until one arrives).
  BleStatus? status;

  static String keyOf(int peerUserId, int offerMsgId) =>
      '$peerUserId:$offerMsgId';

  IncomingImage? incoming(int peerUserId, int offerMsgId) =>
      _incoming[keyOf(peerUserId, offerMsgId)];
  OutgoingImage? outgoing(int peerUserId, int offerMsgId) =>
      _outgoing[keyOf(peerUserId, offerMsgId)];

  /// How long one full frame takes at the board's current rate, including
  /// the UART hand-off (~210 ms at 9600 baud). 2.4 kbps until STATUS says.
  Duration get frameTime =>
      Duration(milliseconds: (status?.airtimeMs ?? 700) + 250);

  /// The board sends at most one image frame per two frame-times (one text
  /// slot in between, PROTOCOL.md §6.2).
  Duration get chunkGap => frameTime * 2;

  /// Rough time to send an image of [size] bytes: offer + chunks, paced.
  Duration estimateSendTime(int size) =>
      frameTime + chunkGap * (imageChunkCount(size) - 1);

  // ---------------------------------------------------------------- sender

  /// Prepares an image for [peerUserId]. Returns the offer plaintext that
  /// ChatService encrypts and sends as the IMG_OFFER with [offerMsgId], or
  /// null if there's no key for this contact.
  Future<ImageOfferInner?> newOffer({
    required Thumbnail thumb,
    required int peerUserId,
    required int peerNodeId,
    required int offerMsgId,
    required int sentAt,
    int mime = imageMimeWebp,
    bool near = false,
  }) async {
    final keySalt = Uint8List.fromList(
      List.generate(imageKeySaltLength, (_) => _rng.nextInt(256)),
    );
    final imageKey = await cipher.imageKey('dm:$peerUserId', keySalt);
    if (imageKey == null) return null;
    // Unique among the images this person can still ask for, or a request
    // could be answered with another image's chunks.
    int imgId;
    do {
      imgId = _rng.nextInt(0x10000);
    } while (_reserved.contains((peerUserId, imgId)) ||
        _outgoing.values.any(
          (o) => o.peerUserId == peerUserId && o.imgId == imgId,
        ));
    _reserved.add((peerUserId, imgId));
    final parts = splitImage(thumb.bytes);
    final sealed = <Uint8List?>[null];
    try {
      for (var i = 1; i < parts.length; i++) {
        sealed.add(
          await MeshCrypto.sealImageChunk(imageKey, imgId, i, parts[i]),
        );
      }
    } finally {
      _reserved.remove((peerUserId, imgId));
    }
    if (_disposed) return null;
    _outgoing[keyOf(peerUserId, offerMsgId)] = OutgoingImage._(
      peerUserId: peerUserId,
      peerNodeId: peerNodeId,
      offerMsgId: offerMsgId,
      imgId: imgId,
      sealed: sealed,
      lastActivity: now(),
      near: near,
    );
    _armSweep();
    return ImageOfferInner(
      sender: myUserId(),
      sentAt: sentAt,
      imgId: imgId,
      keySalt: keySalt,
      size: thumb.size,
      hash8: imageHash8(thumb.bytes),
      mime: mime,
      width: thumb.width,
      height: thumb.height,
      chunk0: parts[0],
    );
  }

  /// An IMG_REQ frame arrived (already checked to be type 8).
  Future<void> onRequest(Frame f, {bool near = false}) async {
    final ImgReqPayload req;
    try {
      req = ImgReqPayload.decode(f.payload);
    } on PayloadFormatException {
      return;
    }
    if (req.toUser != myUserId()) return;
    for (final o in _outgoing.values.toList()) {
      if (o.imgId != req.imgId || o.near != near) continue;
      if (req.bitmap.length != imageBitmapLength(o.chunks)) continue;
      final mac = await cipher.imageReqMac(
        'dm:${o.peerUserId}',
        req.imgId,
        req.bitmap,
      );
      if (mac == null || !_equal(mac, req.mac)) continue;
      o.lastActivity = now();
      o.peerNodeId = f.src; // the receiver may have switched boards
      if (req.isDone) {
        o.finished = true;
        _queue.removeWhere((q) => q.image == o);
        _outgoing.remove(keyOf(o.peerUserId, o.offerMsgId));
        onOutgoingChanged?.call(o);
        return;
      }
      // Indexes come out lowest first (PROTOCOL.md §3.8.5). Chunks already
      // queued or on their way aren't queued twice.
      for (final idx in imageBitmapIndexes(req.bitmap, o.chunks)) {
        final queued =
            _queue.any((q) => q.image == o && q.idx == idx) ||
            _inFlight.values.any((q) => q.image == o && q.idx == idx);
        if (!queued) _queue.add(_QueuedChunk(o, idx));
      }
      _pump();
      return;
    }
  }

  void _pump() {
    if (_disposed) return;
    final pause = _pauseUntil;
    if (pause != null && now().isBefore(pause)) return;
    _pauseUntil = null;
    while (_inFlight.length < maxInFlight && _queue.isNotEmpty) {
      // The board already holds image frames: let it drain first.
      if (!_queue.first.image.near &&
          (status?.imgQueued ?? 0) >= maxInFlight &&
          _inFlight.isNotEmpty) {
        return;
      }
      final q = _queue.removeAt(0);
      final msgId = _rng.nextInt(0xFFFFFFFF) + 1;
      _inFlight[msgId] = q;
      // No TX_DONE (link trouble): stop waiting and carry on.
      q.timeout = Timer(frameTime * 8 + const Duration(seconds: 5), () {
        if (_inFlight.remove(msgId) != null) _pump();
      });
      final payload = ImgChunkPayload(
        imgId: q.image.imgId,
        idx: q.idx,
        ciphertext: q.image.sealed[q.idx]!,
      ).encode();
      _out(
        BleSend(
          type: FrameType.imgChunk,
          dst: q.image.peerNodeId,
          ttl: ttl,
          msgId: msgId,
          payload: payload,
        ),
        near: q.image.near,
      );
    }
  }

  /// TX_DONE from the board. Returns true if it was one of our chunk frames.
  bool onTxDone(BleTxDone t) {
    final q = _inFlight.remove(t.msgId);
    if (q == null) return false;
    q.timeout?.cancel();
    if (t.status == TxStatus.queueFull || t.status == TxStatus.rateLimited) {
      // Board busy with other traffic (or our image budget is used up for
      // now, PROTOCOL.md §6.2): try this chunk again shortly.
      _queue.insert(0, q);
      final wait = t.status == TxStatus.rateLimited
          ? const Duration(seconds: 5)
          : const Duration(seconds: 1);
      _pauseUntil = now().add(wait);
      _retryPump?.cancel();
      _retryPump = Timer(wait, _pump);
      return true;
    }
    if (t.status == TxStatus.sent) {
      q.image.chunksSent++;
      q.image.lastActivity = now();
      onOutgoingChanged?.call(q.image);
    }
    _pump();
    return true;
  }

  void onStatus(BleStatus s) {
    status = s;
    _pump();
  }

  /// Board gone: chunks waiting for it are dropped (the receiver will ask again).
  void onLinkLost() {
    for (final q in _inFlight.values) {
      q.timeout?.cancel();
    }
    _inFlight.clear();
    _queue.clear();
  }

  void _armSweep() {
    _sweep ??= Timer.periodic(const Duration(minutes: 1), (_) {
      final cutoff = now().subtract(cacheFor);
      _outgoing.removeWhere((_, o) => o.lastActivity.isBefore(cutoff));
      if (_outgoing.isEmpty) {
        _sweep?.cancel();
        _sweep = null;
      }
    });
  }

  // ---------------------------------------------------------------- receiver

  /// A decrypted offer from [peerUserId]. Returns the image (the same one again
  /// for a retried offer), or null if there's no key for this contact.
  Future<IncomingImage?> onOffer({
    required int peerUserId,
    required int peerNodeId,
    required int offerMsgId,
    required ImageOfferInner offer,
    bool near = false,
  }) async {
    final existing = incoming(peerUserId, offerMsgId);
    if (existing != null) {
      existing.peerNodeId = peerNodeId;
      return existing;
    }
    final imageKey = await cipher.imageKey('dm:$peerUserId', offer.keySalt);
    if (imageKey == null || _disposed) return null;
    // Another copy of this offer was handled during that wait.
    final raced = incoming(peerUserId, offerMsgId);
    if (raced != null) return raced;
    final img = IncomingImage._(
      peerUserId: peerUserId,
      peerNodeId: peerNodeId,
      offerMsgId: offerMsgId,
      offer: offer,
      imageKey: imageKey,
      near: near,
    );
    _incoming[img.key] = img;
    // A tiny image arrives whole inside the offer.
    if (img.assembly.isComplete) await _finish(img);
    return img;
  }

  /// The user tapped "load" (or "try again").
  Future<void> load(int peerUserId, int offerMsgId) async {
    final img = incoming(peerUserId, offerMsgId);
    if (img == null || img.isDone || img.state == IncomingImageState.loading) {
      return;
    }
    img.state = IncomingImageState.loading;
    img.loadStartedAt = now();
    img._giveUpTimer = Timer(giveUpAfter, () => _giveUp(img));
    onIncomingChanged?.call(img);
    await _request(img);
  }

  /// An IMG_CHUNK frame arrived (already checked to be type 7).
  Future<void> onChunk(Frame f, {bool near = false}) async {
    final ImgChunkPayload p;
    try {
      p = ImgChunkPayload.decode(f.payload);
    } on PayloadFormatException {
      return;
    }
    for (final img in _incoming.values.toList()) {
      if (img.isDone || img.offer.imgId != p.imgId || img.near != near) {
        continue;
      }
      if (p.idx >= img.chunks || img.assembly.has(p.idx)) continue;
      final data = await MeshCrypto.openImageChunk(
        img.imageKey,
        p.imgId,
        p.idx,
        p.ciphertext,
      );
      if (_disposed) return;
      if (data == null) continue; // another image with the same id
      if (img.isDone) return;
      if (!img.assembly.add(p.idx, data)) return;
      img.peerNodeId = f.src;
      if (img.assembly.isComplete) {
        await _finish(img);
      } else {
        onIncomingChanged?.call(img);
        if (img.state == IncomingImageState.loading) _armStall(img);
      }
      return;
    }
  }

  /// Asks for every chunk still missing.
  Future<void> _request(IncomingImage img) async {
    final missing = img.assembly.missing;
    await _sendRequest(img, imageBitmap(missing, img.chunks));
    img.requestsSent++;
    _armStall(img);
  }

  /// If no new chunk arrives in time, ask again. The wait is the time the
  /// sender needs for the chunks still missing, plus slack.
  void _armStall(IncomingImage img) {
    img._stallTimer?.cancel();
    if (_disposed || img.state != IncomingImageState.loading) return;
    final wait = chunkGap * img.assembly.missing.length + requestSlack;
    img._stallTimer = Timer(wait, () {
      if (img.state == IncomingImageState.loading) _request(img);
    });
  }

  Future<void> _giveUp(IncomingImage img) async {
    if (img.state != IncomingImageState.loading) return;
    img._cancelTimers();
    img.state = IncomingImageState.incomplete;
    onIncomingChanged?.call(img);
  }

  Future<void> _finish(IncomingImage img) async {
    img._cancelTimers();
    var bytes = img.assembly.bytes;
    // 900 bytes can describe a picture of 16 000 × 16 000: showing that would
    // crash the phone.
    if (bytes != null && !isSmallImage(bytes)) bytes = null;
    img.bytes = bytes;
    img.state = bytes == null
        ? IncomingImageState.failed
        : IncomingImageState.complete;
    onIncomingChanged?.call(img);
    // Tell the sender it can forget the image ("done" = all-zero bitmap).
    if (img.chunks > 1) {
      await _sendRequest(img, Uint8List(imageBitmapLength(img.chunks)));
    }
  }

  Future<void> _sendRequest(IncomingImage img, Uint8List bitmap) async {
    final mac = await cipher.imageReqMac(
      'dm:${img.peerUserId}',
      img.offer.imgId,
      bitmap,
    );
    if (mac == null) return;
    await _out(
      near: img.near,
      BleSend(
        type: FrameType.imgReq,
        dst: img.peerNodeId,
        ttl: ttl,
        msgId: _rng.nextInt(0xFFFFFFFF) + 1,
        payload: ImgReqPayload(
          toUser: img.peerUserId,
          imgId: img.offer.imgId,
          bitmap: bitmap,
          mac: mac,
        ).encode(),
      ),
    );
  }

  /// Stops loading images of kind [mime] from someone: a newer one replaces
  /// them.
  void forgetIncoming(int peerUserId, int mime) {
    _incoming.removeWhere((_, img) {
      if (img.peerUserId != peerUserId || img.offer.mime != mime) return false;
      img
        .._cancelTimers()
        ..state = IncomingImageState.failed;
      return true;
    });
  }

  /// Restores an incoming image saved before an app restart (chunks received
  /// earlier are lost; the user taps to load again).
  Future<IncomingImage?> restoreIncoming({
    required int peerUserId,
    required int peerNodeId,
    required int offerMsgId,
    required ImageOfferInner offer,
    bool near = false,
  }) => onOffer(
    near: near,
    peerUserId: peerUserId,
    peerNodeId: peerNodeId,
    offerMsgId: offerMsgId,
    offer: offer,
  );

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  void dispose() {
    _disposed = true;
    for (final img in _incoming.values) {
      img._cancelTimers();
    }
    for (final q in _inFlight.values) {
      q.timeout?.cancel();
    }
    _retryPump?.cancel();
    _sweep?.cancel();
  }
}
