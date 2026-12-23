import 'dart:async';

/// The repeat-until-opened logic for URGENT messages (fix 10, DECISIONS #79),
/// separate from the notification plugin so it can be tested with a fake
/// clock.
///
/// - An urgent message starts an alert that is shown at once and again every
///   [repeatEvery] until its conversation has been opened ([isOpened]) or
///   [maxRepeats] repeats have been shown.
/// - Per sender, a new alert can start at most once per [perSenderWindow];
///   urgent messages inside the window are shown as ordinary messages.
class UrgentAlerts {
  UrgentAlerts({
    required this.show,
    required this.cancel,
    required this.isOpened,
    DateTime Function()? now,
    this.repeatEvery = const Duration(seconds: 30),
    this.maxRepeats = 20,
    this.perSenderWindow = const Duration(minutes: 10),
  }) : now = now ?? DateTime.now;

  /// Shows (or re-shows) the alert; [repeat] is 0 for the first time.
  final void Function(String conversationId, int repeat) show;

  /// Removes the alert's notification.
  final void Function(String conversationId) cancel;

  /// True once the person has looked at the conversation.
  final bool Function(String conversationId) isOpened;

  final DateTime Function() now;
  final Duration repeatEvery;
  final int maxRepeats;
  final Duration perSenderWindow;

  final Map<String, Timer> _running = {};
  final Map<String, int> _repeats = {};
  final Map<int, DateTime> _lastStart = {};

  /// Conversations with an alert running.
  Iterable<String> get running => _running.keys;

  /// An urgent message arrived. Returns false if it was rate-limited (the
  /// caller then shows an ordinary notification).
  bool onUrgent(String conversationId, int senderUserId) {
    final t = now();
    final last = _lastStart[senderUserId];
    if (last != null && t.difference(last) < perSenderWindow) return false;
    _lastStart[senderUserId] = t;
    _running.remove(conversationId)?.cancel();
    _repeats[conversationId] = 0;
    show(conversationId, 0);
    _running[conversationId] = Timer.periodic(
      repeatEvery,
      (_) => _tick(conversationId),
    );
    return true;
  }

  void _tick(String conversationId) {
    if (isOpened(conversationId)) {
      stop(conversationId);
      return;
    }
    final n = (_repeats[conversationId] ?? 0) + 1;
    _repeats[conversationId] = n;
    show(conversationId, n);
    if (n >= maxRepeats) {
      _running.remove(conversationId)?.cancel(); // last one stays visible
    }
  }

  /// The conversation was opened (or its notification tapped).
  void stop(String conversationId) {
    _running.remove(conversationId)?.cancel();
    // Also after the last repeat, when only the notification is left.
    if (_repeats.remove(conversationId) != null) cancel(conversationId);
  }

  void dispose() {
    for (final t in _running.values) {
      t.cancel();
    }
    _running.clear();
  }
}
