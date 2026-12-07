import 'dart:async';

import 'package:flutter/foundation.dart';

import '../storage/chat_repository.dart';
import 'node_link.dart';

/// Keeps the phone connected to *its* board (Phase 7, DECISIONS #72).
///
/// - Remembers the last board you connected to (saved, so it survives
///   restarts) and connects to it again on start-up.
/// - When the link drops (out of range, board restarted), it keeps trying with
///   growing pauses: 2 s, 5 s, 10 s, 20 s, then every 30 s.
/// - Tapping **Disconnect** stops it until you pair a board again, so it never
///   fights you.
class AutoReconnect extends ChangeNotifier {
  AutoReconnect({
    required this.link,
    required this.repo,
    Map<String, String> saved = const {},
    this.backoff = defaultBackoff,
    this.waitForBoard = false,
  }) {
    final id = saved[_kId];
    if (id != null && id.isNotEmpty) {
      _remembered = DiscoveredBoard(
        id: id,
        name: saved[_kName] ?? 'LoRaChat board',
        rssi: 0,
      );
    }
    _paused = saved[_kPaused] == 'true';
    _last = link.state;
    link.addListener(_onLink);
  }

  static const defaultBackoff = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 20),
    Duration(seconds: 30),
  ];
  static const _kId = 'board_id';
  static const _kName = 'board_name';
  static const _kPaused = 'board_auto_paused';

  final NodeLink link;
  final ChatRepository repo;
  final List<Duration> backoff;

  /// iOS (DECISIONS #74): instead of timed attempts (timers don't run while
  /// the app is in the background), leave one connection request open that
  /// completes whenever the board is back in range. Timed attempts remain the
  /// fallback if that request fails (e.g. Bluetooth off).
  final bool waitForBoard;

  DiscoveredBoard? _remembered;
  bool _paused = false;
  int _failures = 0;
  Timer? _timer;
  late LinkState _last;
  bool _started = false;
  DateTime? _waitFailedAt;

  /// The board this phone reconnects to, if any.
  DiscoveredBoard? get board => _remembered;

  /// True while it's trying to get the remembered board back.
  bool get active => _started && _remembered != null && !_paused;

  /// When the next attempt is due (null when none is scheduled).
  bool get waiting => _timer?.isActive ?? false;

  /// Starts reconnecting to the remembered board, if there is one.
  void start() {
    _started = true;
    if (active && link.state != LinkState.connected) _schedule(Duration.zero);
    notifyListeners();
  }

  /// The user tapped Disconnect: stay disconnected until they pair again.
  Future<void> disconnectByUser() async {
    _paused = true;
    _timer?.cancel();
    unawaited(repo.setSetting(_kPaused, 'true'));
    notifyListeners();
    await link.disconnect();
  }

  /// Forget the board (e.g. it was lent to someone else).
  Future<void> forget() async {
    _remembered = null;
    _timer?.cancel();
    unawaited(repo.setSetting(_kId, ''));
    notifyListeners();
  }

  void _onLink() {
    final s = link.state;
    if (s == _last) return;
    final was = _last;
    _last = s;
    switch (s) {
      case LinkState.connected:
        _timer?.cancel();
        _failures = 0;
        _waitFailedAt = null;
        final b = link.board;
        if (b != null) _remember(b);
        if (_paused) {
          _paused = false; // the user paired a board: back to normal
          unawaited(repo.setSetting(_kPaused, 'false'));
        }
        notifyListeners();
      case LinkState.lost:
        if (active) _schedule(waitForBoard ? Duration.zero : backoff.first);
      case LinkState.idle:
        // A failed attempt (connecting -> idle) or a drop we didn't ask for.
        if (!active) return;
        if (was == LinkState.connecting) _failures++;
        // In waiting mode, go back to an open request after a minute of
        // timed attempts (e.g. once Bluetooth is back on).
        if (waitForBoard && _failures > 0) {
          final now = DateTime.now();
          _waitFailedAt ??= now;
          if (now.difference(_waitFailedAt!) > const Duration(minutes: 1)) {
            _failures = 0;
            _waitFailedAt = null;
          }
        }
        _schedule(_delay());
      case LinkState.scanning:
      case LinkState.connecting:
        break;
    }
  }

  Duration _delay() =>
      backoff[_failures.clamp(0, backoff.length - 1).toInt()];

  void _schedule(Duration wait) {
    _timer?.cancel();
    _timer = Timer(wait, _attempt);
    notifyListeners();
  }

  Future<void> _attempt() async {
    final b = _remembered;
    if (!active || b == null) return;
    switch (link.state) {
      case LinkState.connected:
      case LinkState.connecting:
        return;
      case LinkState.scanning:
        // The user is looking for boards themselves: try again later.
        _schedule(backoff.last);
        return;
      case LinkState.idle:
      case LinkState.lost:
        break;
    }
    notifyListeners();
    // Connect straight to the board we know (no scan needed). Waiting mode:
    // one open request until it's in range. Otherwise, if it's out of range
    // the attempt times out and _onLink schedules the next one.
    if (waitForBoard && _failures == 0) {
      await link.connectWhenInRange(b);
    } else {
      await link.connect(b);
    }
  }

  void _remember(DiscoveredBoard b) {
    final same = _remembered?.id == b.id && _remembered?.name == b.name;
    _remembered = DiscoveredBoard(id: b.id, name: b.name, rssi: 0);
    if (same) return;
    unawaited(repo.setSetting(_kId, b.id));
    unawaited(repo.setSetting(_kName, b.name));
  }

  @override
  void dispose() {
    _timer?.cancel();
    link.removeListener(_onLink);
    super.dispose();
  }
}
