import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../crypto/mesh_crypto.dart';
import '../crypto/payload_cipher.dart';
import '../link/node_link.dart';
import '../protocol/ble_message.dart';
import '../protocol/frame.dart';
import '../protocol/net_payload.dart';
import '../protocol/payloads.dart';
import '../protocol/phone_message.dart' show phoneIdOf;
import 'nostr_event.dart';
import 'relay_pool.dart';
import 'relay_socket.dart';

/// A mailbox on the internet: a group's, or the one two people share.
@immutable
class NetBox {
  const NetBox.room(this.keyId) : peer = null;
  const NetBox.dm(int this.peer) : keyId = 'dm:$peer';

  /// As the cipher knows it: `room:#name` or `dm:userId`.
  final String keyId;
  final int? peer;

  bool get isRoom => peer == null;
  int get keepS => isRoom ? netKeepRoomS : netKeepDmS;

  @override
  bool operator ==(Object other) => other is NetBox && other.keyId == keyId;
  @override
  int get hashCode => keyId.hashCode;
}

/// A frame that came over the internet.
class NetNote {
  const NetNote(this.box, this.payload);
  final NetBox box;
  final NetPayload payload;
  Frame get frame => payload.frame;
}

typedef SignEvent = Future<NostrEvent> Function(EventParts p);
typedef EventParts = ({
  Uint8List box,
  String content,
  int at,
  int keepS,
  Uint8List secret,
  Uint8List aux,
});

NostrEvent signEvent(EventParts p) => NostrEvent.make(
  box: p.box,
  content: p.content,
  at: p.at,
  keepS: p.keepS,
  secret: p.secret,
  aux: p.aux,
);

/// The way over the internet (PROTOCOL.md §8): mailboxes on public relays.
/// Addresses are phone IDs, as over Bluetooth. Which chats may use it, and
/// what to do with a note, is up to the chat code.
class InternetLink extends NodeLink {
  InternetLink({
    required this.cipher,
    required this.userId,
    required Future<RelaySocket> Function(String url) open,
    SignEvent? sign,
    List<String> relays = RelayPool.defaultRelays,
    Random? random,
    super.now,
  }) : _rng = random ?? Random.secure(),
       // Off the main thread: it takes a tenth of a second.
       _sign = sign ?? ((p) => compute(signEvent, p)),
       _info = BleNodeInfo(
         nodeId: phoneIdOf(userId),
         protoVer: protocolVersion,
         defaultTtl: 0,
         queueDepth: 0,
         batteryMv: 0,
         fwVersion: 'internet',
       ) {
    _pool = RelayPool(
      open: open,
      now: now,
      relays: relays,
      random: random,
      onEvent: _onEvent,
      onChanged: _onPool,
    );
  }

  final PayloadCipher cipher;
  final int userId;
  final Random _rng;
  final SignEvent _sign;
  final BleNodeInfo _info;
  late final RelayPool _pool;

  /// What to listen to. Asked again every now and then, and by [refresh].
  List<NetBox> Function() boxes = () => const [];

  /// Online since a moment ago, or not any more.
  void Function(bool online)? onOnline;

  /// Notes were read up to here the last time; saved by the app.
  DateTime? readUntil;
  void Function(DateTime at)? onRead;

  /// A little more than that is asked for again: clocks and relays differ.
  static const overlap = Duration(minutes: 10);
  static const refreshEvery = Duration(minutes: 5);
  static const _day = 86400;

  /// Written with nobody online to take it: sent if that changes this soon.
  static const waitFor = Duration(minutes: 10);
  static const _maxWaiting = 50;

  final _notes = StreamController<NetNote>.broadcast(sync: true);
  Stream<NetNote> get notes => _notes.stream;

  bool _enabled = false;
  bool get enabled => _enabled;
  bool get online => _pool.online;
  int get relays => _pool.connected;

  Timer? _refresher;
  Timer? _soon;

  /// Mailbox name -> what opens it.
  Map<String, ({NetBox box, Uint8List name, Uint8List seal})> _open = {};
  final Map<String, Set<String>> _asked = {};

  /// Notes are opened one after the other, in the order they came.
  Future<void> _opening = Future.value();
  final List<({DateTime at, Completer<void> go})> _waiting = [];

  void start() {
    if (_enabled) return;
    _enabled = true;
    _pool.start();
    _refresher = Timer.periodic(refreshEvery, (_) {
      if (online) _markRead();
      unawaited(_refresh());
    });
    unawaited(_refresh());
    notifyListeners();
  }

  void stop() {
    if (!_enabled) return;
    if (online) _markRead();
    _enabled = false;
    _refresher?.cancel();
    _soon?.cancel();
    _open = {};
    _asked.clear();
    for (final w in _waiting) {
      w.go.complete();
    }
    _waiting.clear();
    _pool.stop();
    notifyListeners();
  }

  /// The chats or people changed.
  void refresh() {
    if (!_enabled || (_soon?.isActive ?? false)) return;
    _soon = Timer(const Duration(seconds: 1), () => unawaited(_refresh()));
  }

  void _markRead() => onRead?.call(readUntil = now());

  bool _wasOnline = false;
  void _onPool() {
    final up = online;
    if (up != _wasOnline) {
      _wasOnline = up;
      setState(up ? LinkState.connected : LinkState.lost);
      if (up) {
        final since = now().subtract(waitFor);
        for (final w in _waiting.toList()) {
          if (!w.at.isBefore(since)) w.go.complete();
        }
        _waiting.removeWhere((w) => w.go.isCompleted);
      }
      onOnline?.call(up);
    }
    notifyListeners();
  }

  int _nowS() => now().millisecondsSinceEpoch ~/ 1000;

  Future<void>? _refreshing;
  Future<void> _refresh() => _refreshing ??= _look().whenComplete(
    () => _refreshing = null,
  );

  Future<void> _look() async {
    final t = _nowS();
    final today = t ~/ _day;
    final days = [
      today - 1,
      today,
      // Somebody's clock may be a little ahead.
      if (t % _day >= _day - 3600) today + 1,
    ];
    final next = <String, ({NetBox box, Uint8List name, Uint8List seal})>{};
    for (final box in boxes()) {
      final keys = await cipher.netKeys(box.keyId);
      if (keys == null) continue;
      for (final day in days) {
        final name = await MeshCrypto.netBox(
          keys.box,
          box.isRoom ? 0 : userId,
          day,
        );
        next[_hex(name)] = (box: box, name: name, seal: keys.seal);
      }
    }
    if (!_enabled) return;
    _open = next;
    for (final (kind, room) in [('groups', true), ('people', false)]) {
      final names = {
        for (final e in next.entries)
          if (e.value.box.isRoom == room) e.key,
      };
      final was = _asked[kind] ?? const {};
      if (setEquals(names, was)) continue;
      _asked[kind] = names;
      final keep = Duration(seconds: room ? netKeepRoomS : netKeepDmS);
      var since = now().subtract(keep);
      final read = readUntil?.subtract(overlap);
      // A chat that is new here starts from the beginning.
      final fresh = was.isNotEmpty && !was.containsAll(names);
      if (read != null && read.isAfter(since) && !fresh) since = read;
      _pool.listen(kind, names, since);
    }
  }

  static String _hex(List<int> b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  /// Puts [f] in [box]. Completes with whether a relay has it. Without
  /// internet it waits for a while.
  Future<bool> put(
    NetBox box,
    Frame f, {
    bool fromBoard = false,
  }) async {
    if (!_enabled) return false;
    final at = _nowS();
    final keys = await cipher.netKeys(box.keyId);
    if (keys == null) return false;
    final name = await MeshCrypto.netBox(
      keys.box,
      box.peer ?? 0,
      at ~/ _day,
    );
    final nonce = _bytes(nonceLength);
    final sealed = await MeshCrypto.seal(
      keys.seal,
      nonce,
      NetPayload(at: at, frame: f, fromBoard: fromBoard).encode(),
      name,
    );
    final event = await _sign((
      box: name,
      content: base64Encode([...nonce, ...sealed]),
      at: at,
      keepS: box.keepS,
      secret: _bytes(32),
      aux: _bytes(32),
    ));
    for (var tries = 0; tries < 3; tries++) {
      if (!_enabled) return false;
      if (!online) {
        final w = (at: now(), go: Completer<void>());
        _waiting.add(w);
        if (_waiting.length > _maxWaiting) _waiting.removeAt(0).go.complete();
        await w.go.future.timeout(waitFor, onTimeout: () {});
        _waiting.remove(w);
        if (!_enabled || !online) return false;
      }
      if (await _pool.publish(event)) return true;
    }
    return false;
  }

  Uint8List _bytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _rng.nextInt(256)));

  void _onEvent(NostrEvent e) {
    _opening = _opening.then((_) => _read(e)).catchError((Object error) {
      debugPrint('Internet: a note was not read: $error');
    });
  }

  Future<void> _read(NostrEvent e) async {
    final key = _open[e.box];
    if (key == null) return;
    final Uint8List raw;
    try {
      raw = base64Decode(e.content);
    } on FormatException {
      return;
    }
    final plain = await MeshCrypto.open(
      key.seal,
      raw.sublist(0, nonceLength),
      raw.sublist(nonceLength),
      key.name,
    );
    if (plain == null || !_enabled) return;
    final NetPayload p;
    try {
      p = NetPayload.decode(plain);
    } on PayloadFormatException {
      return;
    }
    final age = _nowS() - p.at;
    if (age > key.box.keepS || age < -netAheadS) return;
    _notes.add(NetNote(key.box, p));
  }

  @override
  BleNodeInfo? get nodeInfo => _info;
  @override
  bool get isDemo => false;
  @override
  String get notReadyText => 'No internet';
  @override
  void onAppResumed() => _pool.hurry();

  // The chat code uses [put]: what this link needs to know isn't in a frame.
  @override
  Future<bool> submit(BleMessage message) async => false;
  @override
  Future<void> send(BleMessage message) async {}
  @override
  Future<void> writeBytes(Uint8List bytes) async {}
  @override
  Future<void> startScan() async {}
  @override
  Future<void> stopScan() async {}
  @override
  Future<void> connect(DiscoveredBoard board) async {}
  @override
  Future<void> disconnect() async {}

  @override
  void dispose() {
    stop();
    _notes.close();
    super.dispose();
  }
}
