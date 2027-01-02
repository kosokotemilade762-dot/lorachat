import 'dart:async';
import 'dart:convert';
import 'dart:math';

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
  const NetBox.room(this.keyId, [this.tag = 0]) : peer = null;
  const NetBox.dm(int this.peer) : keyId = 'dm:$peer', tag = 0;

  /// This very box, also after a restart.
  String get id => '$keyId#$tag';

  /// As the cipher knows it: `room:#name` or `dm:userId`.
  final String keyId;
  final int? peer;

  /// The room's tag: another password makes it another room.
  final int tag;

  bool get isRoom => peer == null;
  int get keepS => isRoom ? netKeepRoomS : netKeepDmS;

  @override
  bool operator ==(Object other) =>
      other is NetBox && other.keyId == keyId && other.tag == tag;
  @override
  int get hashCode => Object.hash(keyId, tag);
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
      // After the last of them was opened.
      onCaughtUp: () {
        _caughtUp?.cancel();
        _caughtUp = Timer(quiet * 2, _markRead);
      },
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

  /// Notes in these mailboxes were read up to here; saved by the app.
  static const readKey = 'internet_read';
  DateTime? readUntil;
  Set<String> readBoxes = {};
  void Function(String saved)? onRead;

  void restoreRead(String? saved) {
    try {
      if (jsonDecode(saved ?? '') case {
        'at': final int at,
        'boxes': final List<Object?> boxes,
      }) {
        readUntil = DateTime.fromMillisecondsSinceEpoch(at);
        readBoxes = boxes.whereType<String>().toSet();
      }
    } on FormatException {
      return; // never read anything
    }
  }

  /// A little more than that is asked for again: clocks and relays differ.
  static const overlap = RelayPool.overlap;
  static const refreshEvery = Duration(minutes: 5);
  static const _day = 86400;

  /// Older than this it was kept for us. Relays hand those out newest first,
  /// so they wait until no more come, and go on in order.
  static const liveFor = Duration(seconds: 60);
  static const quiet = Duration(milliseconds: 1500);

  final _notes = StreamController<NetNote>.broadcast(sync: true);
  Stream<NetNote> get notes => _notes.stream;

  /// Takes each note. Done when it is stored.
  Future<void> Function(NetNote n)? onNote;

  void _hand(NetNote n) {
    _notes.add(n);
    final job = onNote?.call(n);
    if (job == null) return;
    _reading++;
    unawaited(
      job
          .catchError((Object error) {
            debugPrint('Internet: a note was not stored: $error');
          })
          .whenComplete(() => _reading--),
    );
  }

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
  final List<NetNote> _kept = [];
  Timer? _keptTimer;
  Timer? _caughtUp;
  List<NetBox> _lastBoxes = const [];
  int _lastDays = 0;

  void start() {
    if (_enabled) return;
    _enabled = true;
    _pool.start();
    _refresher = Timer.periodic(refreshEvery, (_) {
      if (online) _markRead();
      _pool.knock();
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
    _keptTimer?.cancel();
    _caughtUp?.cancel();
    _kept.clear();
    _lastBoxes = const [];
    _pool.stop();
    notifyListeners();
  }

  /// The chats or people changed.
  void refresh() {
    if (!_enabled || (_soon?.isActive ?? false)) return;
    _soon = Timer(const Duration(seconds: 1), () => unawaited(_refresh()));
  }

  /// Only once everything they kept is here: what is still on its way would
  /// never be asked for again.
  void _markRead() {
    final until = _pool.readUntil;
    if (until == null || _kept.isNotEmpty || _reading > 0) return;
    final at = readUntil = until;
    readBoxes = {for (final e in _open.values) e.box.id};
    onRead?.call(
      jsonEncode({
        'at': at.millisecondsSinceEpoch,
        'boxes': readBoxes.toList(),
      }),
    );
  }

  /// Notes waiting to be opened, or to be stored by the chat code.
  int _reading = 0;

  bool _wasOnline = false;
  void _onPool() {
    final up = online;
    if (up != _wasOnline) {
      _wasOnline = up;
      setState(up ? LinkState.connected : LinkState.lost);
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
    final all = boxes();
    if (listEquals(all, _lastBoxes) && days.last * 4 + days.length == _lastDays) {
      return;
    }
    _lastBoxes = all;
    _lastDays = days.last * 4 + days.length;
    for (final box in all) {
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
      final was = _asked[kind] ?? const <String>{};
      if (setEquals(names, was)) continue;
      _asked[kind] = names;
      final keep = Duration(seconds: room ? netKeepRoomS : netKeepDmS);
      final first = now().subtract(keep);
      final read = readUntil?.subtract(overlap);
      final since = read != null && read.isAfter(first) ? read : first;
      // A chat that wasn't read until then starts from the beginning.
      final fresh = {
        for (final n in names)
          if (!readBoxes.contains(next[n]!.box.id)) n,
      };
      _pool
        ..listen('$kind-new', since == first ? const [] : fresh, first)
        ..listen(kind, names, since);
    }
  }

  static String _hex(List<int> b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  /// Puts [f] in [box]. Completes with whether a relay has it.
  Future<bool> put(
    NetBox box,
    Frame f, {
    bool fromBoard = false,
    int? keepS,
  }) async {
    if (!online) return false;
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
      keepS: keepS ?? box.keepS,
      secret: _bytes(32),
      aux: _bytes(32),
    ));
    return _pool.publish(event);
  }

  Uint8List _bytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _rng.nextInt(256)));

  void _onEvent(NostrEvent e) {
    _reading++;
    _opening = _opening
        .then((_) => _read(e))
        .catchError((Object error) {
          debugPrint('Internet: a note was not read: $error');
        })
        .whenComplete(() => _reading--);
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
    final note = NetNote(key.box, p);
    if (age <= liveFor.inSeconds) return _hand(note);
    _kept.add(note);
    _keptTimer?.cancel();
    _keptTimer = Timer(quiet, () {
      final all = _kept.toList()
        ..sort((a, b) => a.payload.at.compareTo(b.payload.at));
      _kept.clear();
      all.forEach(_hand);
    });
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
