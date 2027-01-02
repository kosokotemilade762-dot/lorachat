import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../crypto/mesh_crypto.dart';
import '../protocol/payloads.dart';
import '../protocol/phone_message.dart';

/// A photo we still want from somebody.
typedef PhotoWant = ({PhotoInfoBody info, Set<int> blocks});

/// Full photos over one direct phone link (PROTOCOL.md §7.9). The receiver
/// asks for a block of 32 pieces at a time; a finished block is saved, so a
/// photo goes on where it stopped at the next link.
class PhotoExchange {
  PhotoExchange({
    required this.now,
    required this.send,
    required this.keyFor,
    required this.next,
    required this.onLinkedTo,
    required this.onProgress,
    required this.onBlock,
    required this.onDone,
    required this.serve,
    required this.offers,
    required this.onPaused,
    required this.onTaken,
  });

  final DateTime Function() now;

  /// To a linked phone, once nothing more urgent is waiting.
  /// [skip] says at the last moment that it needn't go.
  final Future<bool> Function(int user, PhoneMessage m, {bool Function()? skip})
  send;
  final Future<Uint8List?> Function(int user, Uint8List keySalt) keyFor;

  /// The next photo to fetch from somebody, or null.
  final PhotoWant? Function(int user) next;
  final void Function(int user) onLinkedTo;
  final void Function(int user, int offerMsgId, int pieces) onProgress;

  /// A block is whole: save it. False if the photo isn't wanted any more.
  final Future<bool> Function(int user, int offerMsgId, int block, Uint8List data)
  onBlock;

  /// Every block is in. [took]: how long, if it came in one go.
  final Future<void> Function(int user, int offerMsgId, Duration? took) onDone;

  /// A photo we offered to [user], or null.
  final Future<({Uint8List bytes, Uint8List keySalt})?> Function(
    int user,
    int offerMsgId,
  )
  serve;

  /// Whether that photo is still there for them.
  final bool Function(int user, int offerMsgId) offers;

  /// Nothing came for a while: given up until the next link, or a tap.
  final void Function(int user, int offerMsgId) onPaused;
  final void Function(int user, int offerMsgId) onTaken;

  static const blockPieces = PhotoGet.maxPieces;
  static const blockBytes = blockPieces * photoPieceBytes;
  static const stallAfter = Duration(seconds: 10);
  static const maxStalls = 3;

  final Map<int, _Side> _sides = {}; // linked people

  void onLinked(int user) {
    onClosed(user);
    _sides[user] = _Side();
    onLinkedTo(user);
    poke(user);
  }

  void onClosed(int user) => _sides.remove(user)?.stall?.cancel();

  void dispose() => _sides.keys.toList().forEach(onClosed);

  /// There may be something new to fetch from [user].
  void poke(int user) {
    final s = _sides[user];
    if (s != null) _inOrder(user, s, () => _fetch(user, s));
  }

  /// Deleted here: stop fetching or sending it.
  void forget(int user, int offerMsgId) {
    final s = _sides[user];
    if (s == null) return;
    if (s.served?.offerMsgId == offerMsgId) s.served = null;
    if (s.want?.info.offerMsgId != offerMsgId) return;
    s
      ..stall?.cancel()
      ..want = null;
    poke(user);
  }

  void onMessage(int user, PhoneMessage m) {
    final s = _sides[user];
    if (s == null) return;
    switch (m) {
      case PhotoPiece():
        // Cheap checks first: only what we asked for is opened.
        final w = s.want;
        if (w == null || w.info.offerMsgId != m.offerMsgId) return;
        if (!w.waitsFor(m.index)) return;
        _inOrder(user, s, () => _take(user, s, m));
      case PhotoGet():
        if (s.waiting < 50) _inOrder(user, s, () => _give(user, s, m));
      default:
        break;
    }
  }

  bool _open(int user, _Side s) => identical(_sides[user], s);

  void _inOrder(int user, _Side s, Future<void> Function() f) {
    s.waiting++;
    s.work = s.work
        .then((_) => _open(user, s) ? f() : null)
        .catchError((Object e) => debugPrint('PhotoExchange: $e'))
        .whenComplete(() => s.waiting--);
  }

  // -------------------------------------------------------------- receiving

  Future<void> _fetch(int user, _Side s) async {
    if (s.want != null) return;
    final n = next(user);
    if (n == null) return;
    final key = await keyFor(user, n.info.keySalt);
    if (key == null || !_open(user, s)) return;
    // Deleted meanwhile, or something newer.
    if (next(user)?.info.offerMsgId != n.info.offerMsgId) return _fetch(user, s);
    s
      ..want = _Want(n.info, key, {...n.blocks})
      ..startedAt = n.blocks.isEmpty ? now() : null
      ..stalls = 0;
    await _ask(user, s);
  }

  Future<void> _ask(int user, _Side s) async {
    final w = s.want;
    if (w == null) return;
    if (w.block == null) return _finish(user, s, w);
    final body = PhotoGet.signedPart(w.info.offerMsgId, w.first, w.missingBits);
    final get = PhotoGet(
      offerMsgId: w.info.offerMsgId,
      first: w.first,
      bits: w.missingBits,
      mac: await MeshCrypto.photoGetMac(w.key, body),
    );
    // It may wait long for a free moment: only then does the clock start.
    s.stall?.cancel();
    unawaited(
      send(user, get, skip: () => !identical(s.want, w)).then((_) {
        if (_open(user, s) && identical(s.want, w)) _armStall(user, s);
      }),
    );
  }

  /// Until the next link, or a tap.
  void _giveUp(int user, _Side s) {
    s.stall?.cancel();
    final id = s.want?.info.offerMsgId;
    s.want = null;
    if (id == null) return;
    onPaused(user, id);
    // Another one may do better; not the same again and again.
    if (next(user)?.info.offerMsgId != id) poke(user);
  }

  void _armStall(int user, _Side s) {
    s.stall?.cancel();
    s.stall = Timer(stallAfter, () {
      if (++s.stalls >= maxStalls) {
        _giveUp(user, s);
        return;
      }
      _inOrder(user, s, () => _ask(user, s));
    });
  }

  Future<void> _take(int user, _Side s, PhotoPiece m) async {
    final w = s.want;
    if (w == null || !w.waitsFor(m.index)) return;
    final data = await MeshCrypto.openPhotoPiece(
      w.key,
      m.offerMsgId,
      m.index,
      m.sealed,
    );
    if (data == null || !identical(s.want, w) || !w.add(m.index, data)) return;
    s.stalls = 0;
    _armStall(user, s);
    onProgress(user, m.offerMsgId, w.pieces);
    if (w.missingBits != 0) return;
    final block = w.block!;
    final bool wanted;
    try {
      wanted = await onBlock(user, m.offerMsgId, block, w.wholeBlock());
    } catch (e) {
      debugPrint('PhotoExchange: $e');
      w.again(); // asked for once more after the stall time
      return;
    }
    w.finishBlock(block);
    if (!_open(user, s) || !identical(s.want, w)) return;
    if (!wanted) return _drop(user, s, w);
    await _ask(user, s);
  }

  Future<void> _finish(int user, _Side s, _Want w) async {
    final at = s.startedAt;
    try {
      await onDone(
        user,
        w.info.offerMsgId,
        at == null ? null : now().difference(at),
      );
    } catch (_) {
      if (identical(s.want, w)) _giveUp(user, s);
      rethrow;
    }
    if (!_open(user, s)) return;
    await _drop(user, s, w);
  }

  /// Tells them we need no more of it, and goes on with the next one.
  Future<void> _drop(int user, _Side s, _Want w) async {
    s.stall?.cancel();
    if (identical(s.want, w)) s.want = null;
    final body = PhotoGet.signedPart(w.info.offerMsgId, 0, 0);
    unawaited(
      send(
        user,
        PhotoGet(
          offerMsgId: w.info.offerMsgId,
          first: 0,
          bits: 0,
          mac: await MeshCrypto.photoGetMac(w.key, body),
        ),
      ),
    );
    await _fetch(user, s);
  }

  // ---------------------------------------------------------------- sending

  Future<void> _give(int user, _Side s, PhotoGet m) async {
    if (!offers(user, m.offerMsgId)) return;
    var p = s.served;
    if (p == null || p.offerMsgId != m.offerMsgId) {
      final ours = await serve(user, m.offerMsgId);
      final key = ours == null ? null : await keyFor(user, ours.keySalt);
      if (key == null) return;
      p = _Served(m.offerMsgId, ours!.bytes, key);
    }
    final mac = await MeshCrypto.photoGetMac(
      p.key,
      PhotoGet.signedPart(m.offerMsgId, m.first, m.bits),
    );
    if (!listEquals(mac, m.mac) || !_open(user, s)) return;
    // A new question replaces what was still going out for the last one.
    final turn = ++s.turn;
    if (m.bits == 0) {
      s.served = null;
      onTaken(user, m.offerMsgId);
      return;
    }
    s.served = p;
    unawaited(_sendPieces(user, s, p, m.wanted, turn));
  }

  Future<void> _sendPieces(
    int user,
    _Side s,
    _Served p,
    List<int> wanted,
    int turn,
  ) async {
    for (final i in wanted) {
      bool over() =>
          !_open(user, s) ||
          s.turn != turn ||
          s.served != p ||
          !offers(user, p.offerMsgId);
      if (over()) return;
      final at = i * photoPieceBytes;
      if (at >= p.bytes.length) return;
      final sealed = await MeshCrypto.sealPhotoPiece(
        p.key,
        p.offerMsgId,
        i,
        p.bytes.sublist(at, min(at + photoPieceBytes, p.bytes.length)),
      );
      final ok = await send(
        user,
        PhotoPiece(offerMsgId: p.offerMsgId, index: i, sealed: sealed),
        skip: over,
      );
      if (!ok) return; // they ask again
    }
  }
}

/// One link with one person.
class _Side {
  Future<void> work = Future.value();
  int waiting = 0;

  _Want? want;
  DateTime? startedAt;
  Timer? stall;
  int stalls = 0;

  _Served? served;
  int turn = 0;
}

class _Served {
  _Served(this.offerMsgId, this.bytes, this.key);
  final int offerMsgId;
  final Uint8List bytes;
  final Uint8List key;
}

/// The photo being fetched, one block at a time.
class _Want {
  _Want(this.info, this.key, this.done);
  final PhotoInfoBody info;
  final Uint8List key;
  final Set<int> done;
  final Map<int, Uint8List> _got = {};

  int get total => photoPieces(info.size);

  /// The block to fetch now, or null: all there.
  int? get block {
    for (var b = 0; b * PhotoExchange.blockPieces < total; b++) {
      if (!done.contains(b)) return b;
    }
    return null;
  }

  int get first => block! * PhotoExchange.blockPieces;
  int get _end => min(first + PhotoExchange.blockPieces, total);

  bool waitsFor(int i) =>
      block != null && i >= first && i < _end && !_got.containsKey(i);

  int get missingBits {
    var bits = 0;
    for (var i = first; i < _end; i++) {
      if (!_got.containsKey(i)) bits |= 0x80000000 >> (i - first);
    }
    return bits;
  }

  /// False if it has the wrong length.
  bool add(int i, Uint8List data) {
    final want = min(photoPieceBytes, info.size - i * photoPieceBytes);
    if (data.length != want) return false;
    _got[i] = data;
    return true;
  }

  /// Pieces here, saved ones included.
  int get pieces {
    var n = _got.length;
    for (final b in done) {
      final at = b * PhotoExchange.blockPieces;
      n += min(PhotoExchange.blockPieces, total - at);
    }
    return n;
  }

  Uint8List wholeBlock() {
    final out = BytesBuilder();
    for (var i = first; i < _end; i++) {
      out.add(_got[i]!);
    }
    return out.toBytes();
  }

  /// It is saved.
  void finishBlock(int b) {
    done.add(b);
    _got.clear();
  }

  /// It couldn't be saved: all of it once more.
  void again() => _got.clear();
}
