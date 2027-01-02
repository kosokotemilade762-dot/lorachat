// Internet relays in memory: they keep what they get and pass it on.
import 'dart:async';
import 'dart:convert';

import 'package:lorachat/net/internet_link.dart';
import 'package:lorachat/net/nostr_event.dart';
import 'package:lorachat/net/relay_pool.dart';
import 'package:lorachat/net/relay_socket.dart';

/// A note without a real signature: making one takes a while, and nobody
/// checks it here.
Future<NostrEvent> fakeSign(EventParts p) async {
  String hex(List<int> b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  final id = hex(p.secret);
  final json = {
    'id': id,
    'pubkey': hex(p.aux),
    'created_at': p.at,
    'kind': netKind,
    'tags': [
      ['t', hex(p.box)],
      ['expiration', '${p.at + p.keepS}'],
    ],
    'content': p.content,
    'sig': '',
  };
  return NostrEvent(id: id, box: hex(p.box), content: p.content, json: json);
}

class FakeRelays {
  final Map<String, FakeRelay> all = {
    for (final url in RelayPool.defaultRelays) url: FakeRelay(url),
  };

  /// Phones (by name) without internet right now.
  final Set<String> offline = {};
  final List<(String, FakeSocket)> _sockets = [];

  Future<RelaySocket> Function(String url) forPhone(String phone) =>
      (url) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final relay = all[url]!;
        if (relay.down || offline.contains(phone)) throw StateError('no way');
        final s = FakeSocket(relay);
        relay.sockets.add(s);
        _sockets.add((phone, s));
        return s;
      };

  void setOnline(String phone, bool on) {
    on ? offline.remove(phone) : offline.add(phone);
    if (on) return;
    for (final (who, s) in _sockets) {
      if (who == phone) s.close();
    }
  }

  /// Every note any relay has, once.
  List<Map<String, Object?>> get notes => {
    for (final r in all.values)
      for (final e in r.events) e['id']: e,
  }.values.toList();
}

class FakeRelay {
  FakeRelay(this.url);
  final String url;
  final List<Map<String, Object?>> events = [];
  final List<FakeSocket> sockets = [];
  bool refuses = false;

  /// Takes connections, and never answers.
  bool silent = false;
  bool _down = false;
  bool get down => _down;
  set down(bool v) {
    _down = v;
    if (v) {
      for (final s in sockets.toList()) {
        s.close();
      }
    }
  }
}

class FakeSocket implements RelaySocket {
  FakeSocket(this.relay);
  final FakeRelay relay;
  final _out = StreamController<String>();
  final Map<String, Map<String, Object?>> filters = {};

  /// Gone without saying so.
  bool deaf = false;

  /// What the phone asked, newest last.
  final List<List<Object?>> said = [];

  @override
  Stream<String> get messages => _out.stream;

  void _say(List<Object?> m) => Timer(const Duration(milliseconds: 100), () {
    if (!_out.isClosed) _out.add(jsonEncode(m));
  });

  static bool _fits(Map<String, Object?> f, Map<String, Object?> e) {
    if (f['since'] == null) return false;
    final boxes = f['#t']! as List;
    return (f['kinds']! as List).contains(e['kind']) &&
        (e['created_at']! as int) >= (f['since']! as int) &&
        (e['tags']! as List).cast<List<Object?>>().any(
          (t) => t[0] == 't' && boxes.contains(t[1]),
        );
  }

  /// A relay that says more than anybody asked for.
  void flood(Map<String, Object?> e) => _say(['EVENT', 'x', e]);

  @override
  void send(String text) {
    if (_out.isClosed) throw StateError('closed');
    if (deaf || relay.silent) return;
    final m = jsonDecode(text) as List;
    said.add(m);
    switch (m) {
      case ['REQ', final String id, final Map<String, Object?> f]:
        filters[id] = f;
        for (final e in relay.events.where((e) => _fits(f, e))) {
          _say(['EVENT', id, e]);
        }
        _say(['EOSE', id]);
      case ['CLOSE', final String id]:
        filters.remove(id);
      case ['EVENT', final Map<String, Object?> e]:
        if (relay.refuses) return _say(['OK', e['id'], false, 'blocked: no']);
        relay.events.add(e);
        _say(['OK', e['id'], true, '']);
        for (final s in relay.sockets) {
          for (final MapEntry(key: id, value: f) in s.filters.entries) {
            if (_fits(f, e)) s._say(['EVENT', id, e]);
          }
        }
    }
  }

  @override
  Future<void> close() async {
    relay.sockets.remove(this);
    if (!_out.isClosed) unawaited(_out.close());
  }
}
