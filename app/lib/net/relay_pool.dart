import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'nostr_event.dart';
import 'relay_socket.dart';

/// Keeps a few internet relays connected, sends every note to all of them and
/// hands out each note they bring once. Knows nothing of keys or chats.
class RelayPool {
  RelayPool({
    required this.open,
    required this.onEvent,
    required this.onChanged,
    required this.now,
    List<String> relays = defaultRelays,
    Random? random,
  }) : _rng = random ?? Random() {
    _relays.addAll(relays.map(_Relay.new));
  }

  /// Tried on 2027-01-01: they take, return and keep our notes without an
  /// account. Three of five, so two phones always have one in common.
  static const defaultRelays = [
    'wss://nos.lol',
    'wss://relay.primal.net',
    'wss://relay.snort.social',
    'wss://nostr.mom',
    'wss://offchain.pub',
  ];
  static const atOnce = 3;
  static const answerWithin = Duration(seconds: 10);
  static const firstRetry = Duration(seconds: 2);
  static const lastRetry = Duration(minutes: 2);

  /// Asked for once more after a break: clocks and relays differ.
  static const overlap = Duration(minutes: 10);

  /// Longer than any message with one of our notes in it.
  static const maxMessage = 4096;

  /// Notes one relay may bring: what was missed, then a steady pace.
  static const burst = 3000, perSecond = 20;
  static const _maxSeen = 6000;

  final Future<RelaySocket> Function(String url) open;
  final void Function(NostrEvent e) onEvent;
  final void Function() onChanged;
  final DateTime Function() now;
  final Random _rng;

  final List<_Relay> _relays = [];
  final Map<String, _Filter> _filters = {};
  final _seen = <String>{};
  bool _on = false;

  /// A relay is connected.
  bool get online => _on && _relays.any((r) => r.socket != null);
  int get connected => _relays.where((r) => r.socket != null).length;

  void start() {
    if (_on) return;
    _on = true;
    _fill();
  }

  void stop() {
    if (!_on) return;
    _on = false;
    _filters.clear();
    _seen.clear();
    for (final r in _relays) {
      r.retry?.cancel();
      r.fails = 0;
      r.retryAt = null;
      r.leftAt = null;
      r.close();
    }
    onChanged();
  }

  /// The app is in front again: don't wait for the next try, and find out
  /// whether the connections survived.
  void hurry() {
    if (!_on) return;
    for (final r in _relays) {
      r.retryAt = null;
      final s = r.socket;
      if (s == null) continue;
      r.silent = true;
      r.say(['REQ', _knock, _nothing]);
      r.check?.cancel();
      r.check = Timer(const Duration(seconds: 5), () {
        if (r.silent && r.socket == s) _failed(r);
      });
    }
    _fill();
  }

  /// A question whose answer is only "that was all".
  static const _knock = 'knock';
  static final _nothing = {
    'kinds': [netKind],
    '#t': ['0' * 64],
    'limit': 1,
  };

  /// Asks for notes in [boxes] from [since] on, under [name]; replaces what
  /// was asked under it before.
  void listen(String name, Iterable<String> boxes, DateTime since) {
    final list = boxes.toList();
    final was = _filters.remove(name);
    final f = list.isEmpty ? null : _Filter(list, since, now());
    if (f != null) _filters[name] = f;
    for (final r in _relays) {
      if (f != null) {
        r.say(['REQ', name, f.from(f.since)]);
      } else if (was != null) {
        r.say(['CLOSE', name]);
      }
    }
  }

  /// Whether any relay took it.
  Future<bool> publish(NostrEvent e) async {
    _remember(e.content); // ours: don't bring it back
    final answers = [
      for (final r in _relays)
        if (r.socket != null) _put(r, e),
    ];
    if (answers.isEmpty) return false;
    final first = Completer<bool>();
    var left = answers.length;
    for (final a in answers) {
      unawaited(
        a.then((ok) {
          left--;
          if (!first.isCompleted && (ok || left == 0)) first.complete(ok);
        }),
      );
    }
    return first.future;
  }

  Future<bool> _put(_Relay r, NostrEvent e) {
    final answer = r.answers[e.id] = Completer<bool>();
    r.say(['EVENT', e.json]);
    return answer.future.timeout(
      answerWithin,
      onTimeout: () {
        r.answers.remove(e.id);
        return false;
      },
    );
  }

  void _fill() {
    if (!_on) return;
    var busy = _relays.where((r) => r.socket != null || r.opening).length;
    final t = now();
    for (final r in _relays) {
      if (busy >= atOnce) break;
      if (r.socket != null || r.opening) continue;
      final at = r.retryAt;
      if (at != null && at.isAfter(t)) {
        // Whoever is ready first gets the place.
        r.retry?.cancel();
        r.retry = Timer(at.difference(t), _fill);
        continue;
      }
      busy++;
      unawaited(_connect(r));
    }
  }

  Future<void> _connect(_Relay r) async {
    r.opening = true;
    final RelaySocket s;
    try {
      s = await open(r.url);
    } catch (_) {
      r.opening = false;
      _failed(r);
      return;
    }
    r.opening = false;
    if (!_on) {
      unawaited(s.close());
      return;
    }
    r
      ..socket = s
      ..openedAt = now()
      ..tokens = burst.toDouble()
      ..tokensAt = now();
    r.sub = s.messages.listen(
      (m) => _onMessage(r, m),
      onError: (_) {},
      onDone: () {
        if (r.socket == s) _failed(r);
      },
    );
    final left = r.leftAt?.subtract(overlap);
    for (final MapEntry(:key, value: f) in _filters.entries) {
      // Here before with the same question: only what came since.
      final again =
          left != null && left.isAfter(f.since) && !f.askedAt.isAfter(left);
      r.say(['REQ', key, f.from(again ? left : f.since)]);
    }
    onChanged();
  }

  void _failed(_Relay r) {
    if (r.socket != null) r.leftAt = now();
    final up = r.openedAt;
    if (up != null && now().difference(up) > const Duration(minutes: 1)) {
      r.fails = 0;
    }
    r.close();
    if (!_on) return;
    final wait = min(
      lastRetry.inMilliseconds,
      firstRetry.inMilliseconds << min(r.fails++, 10),
    );
    r.retryAt = now().add(
      Duration(milliseconds: wait + _rng.nextInt(wait ~/ 2 + 1)),
    );
    onChanged();
    _fill();
  }

  bool _remember(String content) {
    if (!_seen.add(content)) return false;
    if (_seen.length > _maxSeen) _seen.remove(_seen.first);
    return true;
  }

  void _onMessage(_Relay r, String text) {
    r.silent = false;
    if (text.length > maxMessage) return;
    final t = now();
    final passed = max(0, t.difference(r.tokensAt).inMilliseconds);
    r.tokensAt = t;
    r.tokens = min(burst.toDouble(), r.tokens + passed * perSecond / 1000);
    if (r.tokens < 1) return;
    r.tokens--;
    final Object? m;
    try {
      m = jsonDecode(text);
    } on FormatException {
      return;
    }
    switch (m) {
      case ['EVENT', final String _, final Object? json]:
        final e = NostrEvent.read(json);
        if (e != null && _remember(e.content)) onEvent(e);
      case ['OK', final String id, final bool ok, ...]:
        final a = r.answers.remove(id);
        if (a != null && !a.isCompleted) a.complete(ok);
      case ['CLOSED', final String name, ...] when _filters.containsKey(name):
        // It won't let us read: somebody else gets the place.
        _failed(r);
      default:
        break; // EOSE, NOTICE, AUTH
    }
  }

  void dispose() => stop();
}

class _Filter {
  _Filter(this.boxes, this.since, this.askedAt);
  final List<String> boxes;
  final DateTime since;
  final DateTime askedAt;

  Map<String, Object?> from(DateTime t) => {
    'kinds': [netKind],
    '#t': boxes,
    'since': t.millisecondsSinceEpoch ~/ 1000,
  };
}

class _Relay {
  _Relay(this.url);
  final String url;
  RelaySocket? socket;
  StreamSubscription<String>? sub;
  bool opening = false;
  int fails = 0;
  DateTime? openedAt;
  DateTime? retryAt;
  Timer? retry;

  /// When the last connection ended.
  DateTime? leftAt;

  /// Nothing was heard since it was asked for a sign of life.
  bool silent = false;
  Timer? check;
  double tokens = 0;
  DateTime tokensAt = DateTime(0);
  final Map<String, Completer<bool>> answers = {};

  void close() {
    final s = socket;
    check?.cancel();
    socket = null;
    openedAt = null;
    unawaited(sub?.cancel());
    sub = null;
    if (s != null) unawaited(s.close().catchError((_) {}));
    for (final a in answers.values.toList()) {
      if (!a.isCompleted) a.complete(false);
    }
    answers.clear();
  }

  void say(List<Object?> message) {
    try {
      socket?.send(jsonEncode(message));
    } catch (_) {
      // Closed just now: the stream ends, and it is opened again.
    }
  }
}
