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
    this.onCaughtUp = _nobody,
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

  /// A relay that left before it was done is waited for this long.
  static const waitForRest = Duration(minutes: 10);
  static final _isNote = RegExp(r'^\s*\[\s*"EVENT"');

  final Future<RelaySocket> Function(String url) open;
  final void Function(NostrEvent e) onEvent;
  final void Function() onChanged;
  final void Function() onCaughtUp;
  static void _nobody() {}
  final DateTime Function() now;
  final Random _rng;

  final List<_Relay> _relays = [];
  final Map<String, _Filter> _filters = {};
  final _seen = <String>{};
  bool _on = false;

  /// A relay is connected.
  bool get online => _on && _relays.any((r) => r.socket != null);
  /// Everything kept for us until then is here, from every relay. Null: not
  /// yet. A connection can be dead without anybody knowing, so this is when
  /// each was last heard, not now.
  DateTime? get readUntil {
    DateTime? least;
    for (final r in _relays) {
      // Gone halfway: it may have something no other relay has.
      if (r.owesUntil?.isAfter(now()) ?? false) return null;
      if (r.socket == null) continue;
      if (!_filters.keys.every(r.done.contains)) return null;
      if (least == null || r.heardAt.isBefore(least)) least = r.heardAt;
    }
    return least;
  }

  /// Asks every relay for a sign of life.
  void knock() {
    for (final r in _relays) {
      r.ask(_knock, _nothing);
    }
  }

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
      r.reached.clear();
      r.owesUntil = null;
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
      r.ask(_knock, _nothing);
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
    final f = list.isEmpty ? null : _Filter(list, since);
    if (f != null) _filters[name] = f;
    for (final r in _relays) {
      if (f != null) {
        r.ask(name, f.from(f.since));
      } else if (was != null) {
        r.say(['CLOSE', name]);
      }
    }
  }

  /// Whether any relay took it. If all three say no, others get their place,
  /// and are asked too.
  Future<bool> publish(NostrEvent e) async {
    _remember(e); // ours: don't bring it back
    final asked = <_Relay>{};
    final until = now().add(answerWithin * 2);
    while (online || asked.isNotEmpty) {
      final next = _relays
          .where((r) => r.socket != null && !asked.contains(r))
          .toList();
      if (next.isNotEmpty) {
        asked.addAll(next);
        if (await _first([for (final r in next) _put(r, e)])) return true;
        continue;
      }
      final left = until.difference(now());
      if (!_on || left <= Duration.zero || asked.length == _relays.length) {
        break;
      }
      await _joined.future.timeout(left, onTimeout: () {});
    }
    return false;
  }

  /// Completes when another relay is connected.
  Completer<void> _joined = Completer();

  static Future<bool> _first(List<Future<bool>> answers) {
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
    final asked = r.answers[e.id];
    if (asked != null) return asked.future;
    final answer = r.answers[e.id] = Completer<bool>();
    r.say(['EVENT', e.json]);
    return answer.future.timeout(
      answerWithin,
      onTimeout: () {
        r.answers.remove(e.id);
        if (!answer.isCompleted) answer.complete(false); // for everyone asking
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
      ..heardAt = now()
      ..took = false
      ..refused = 0
      ..notes = _Budget(burst, perSecond, now())
      ..others = _Budget(200, perSecond, now());
    r.sub = s.messages.listen(
      (m) => _onMessage(r, m),
      onError: (_) {},
      onDone: () {
        if (r.socket == s) _failed(r);
      },
    );
    for (final MapEntry(:key, value: f) in _filters.entries) {
      // It answered this very question before: only what came since.
      final (asked, until) = r.reached[key] ?? (null, f.since);
      final from = until.subtract(overlap);
      r.ask(
        key,
        f.from(identical(asked, f) && from.isAfter(f.since) ? from : f.since),
      );
    }
    if (!_joined.isCompleted) _joined.complete();
    _joined = Completer();
    onChanged();
  }

  void _failed(_Relay r) {
    if (r.socket != null && !_filters.keys.every(r.done.contains)) {
      r.owesUntil ??= now().add(waitForRest);
    }
    for (final name in r.done) {
      final f = _filters[name];
      if (f != null) r.reached[name] = (f, r.heardAt);
    }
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

  /// By mailbox too: another name on the same note must not hide the real one.
  bool _remember(NostrEvent e) {
    if (!_seen.add('${e.box}${e.content}')) return false;
    if (_seen.length > _maxSeen) _seen.remove(_seen.first);
    return true;
  }

  void _onMessage(_Relay r, String text) {
    r
      ..silent = false
      ..heardAt = now();
    if (text.length > maxMessage) return;
    // Answers have their own budget, so a flood of notes can't hide them.
    final budget = _isNote.hasMatch(text) ? r.notes : r.others;
    if (!budget.take(now())) return;
    final Object? m;
    try {
      m = jsonDecode(text);
    } on FormatException {
      return;
    }
    switch (m) {
      case ['EVENT', final String _, final Object? json]:
        final e = NostrEvent.read(json);
        if (e != null && _remember(e)) onEvent(e);
      case ['OK', final String id, final bool ok, ...]:
        final a = r.answers.remove(id);
        if (a != null && !a.isCompleted) a.complete(ok);
        r.refused = ok ? 0 : r.refused + 1;
        r.took |= ok;
        // One that takes nothing from us is no use. Its other answers first.
        final useless = !r.took || r.refused >= 3;
        if (!ok && useless && r.answers.isEmpty) _failed(r);
      case ['EOSE', final String name] when _filters.containsKey(name):
        r.done.add(name);
        if (_filters.keys.every(r.done.contains)) r.owesUntil = null;
        if (readUntil != null) onCaughtUp();
      case ['CLOSED', final String name, ...] when _filters.containsKey(name):
        // It won't let us read: somebody else gets the place.
        _failed(r);
      default:
        break; // NOTICE, AUTH
    }
  }

  void dispose() => stop();
}

/// So many at once, then a steady pace.
class _Budget {
  _Budget(this.most, this.perSecond, this._at) : _left = most.toDouble();
  final int most;
  final int perSecond;
  double _left;
  DateTime _at;

  bool take(DateTime now) {
    final passed = max(0, now.difference(_at).inMilliseconds);
    _at = now;
    _left = min(most.toDouble(), _left + passed * perSecond / 1000);
    if (_left < 1) return false;
    _left--;
    return true;
  }
}

class _Filter {
  _Filter(this.boxes, this.since);
  final List<String> boxes;
  final DateTime since;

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

  /// How far it had handed out what was asked, when the connection ended.
  final Map<String, (_Filter, DateTime)> reached = {};
  DateTime heardAt = DateTime(0);

  /// It left before it had handed out everything: until when to wait for it.
  DateTime? owesUntil;

  /// Nothing was heard since it was asked for a sign of life.
  bool silent = false;
  Timer? check;
  _Budget notes = _Budget(0, 0, DateTime(0)), others = _Budget(0, 0, DateTime(0));

  /// Questions it has handed out everything for.
  final Set<String> done = {};

  /// It took something on this connection, and refusals since the last time.
  bool took = false;
  int refused = 0;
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
    done.clear();
  }

  void ask(String name, Map<String, Object?> filter) {
    done.remove(name);
    say(['REQ', name, filter]);
  }

  void say(List<Object?> message) {
    try {
      socket?.send(jsonEncode(message));
    } catch (_) {
      // Closed just now: the stream ends, and it is opened again.
    }
  }
}
