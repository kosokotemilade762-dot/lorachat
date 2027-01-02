import 'dart:async';

import 'package:flutter/widgets.dart';

import 'background_service.dart';
import 'node_link.dart';

/// Runs the [BackgroundService] while there is a board to stay connected to,
/// or to come back to. A board that stays away for [giveUpAfter] is probably
/// off for the night: then it stops, until the app is on screen again.
class BackgroundKeeper {
  BackgroundKeeper({
    required this.link,
    required this.service,
    this._enabled = true,
    this.giveUpAfter = const Duration(minutes: 30),
  }) {
    link.addListener(_sync);
    _life = AppLifecycleListener(onResume: _retry);
    _sync();
  }

  /// The link to the real board.
  final NodeLink link;
  final BackgroundService service;
  final Duration giveUpAfter;
  Timer? _away;
  bool _gaveUp = false;
  late final AppLifecycleListener _life;

  bool _enabled;
  bool get enabled => _enabled;
  set enabled(bool v) {
    _enabled = v;
    _sync();
  }

  String? _shown;
  Future<void> _work = Future.value();

  String? get _text {
    if (!_enabled || _gaveUp) return null;
    final name = link.board?.name ?? 'your board';
    return switch (link.state) {
      LinkState.connected => 'Connected to $name',
      LinkState.reconnecting => 'Looking for $name…',
      LinkState.lost => 'Bluetooth is off',
      LinkState.idle || LinkState.scanning || LinkState.connecting => null,
    };
  }

  void _sync() {
    switch (link.state) {
      case LinkState.reconnecting || LinkState.lost:
        _away ??= Timer(giveUpAfter, () {
          _gaveUp = true;
          _sync();
        });
      default:
        _away?.cancel();
        _away = null;
        _gaveUp = false;
    }
    _set(_text);
  }

  void _set(String? text) {
    if (text == _shown) return;
    _shown = text;
    // One after another: a stop must not overtake the start before it.
    _work = _work.then((_) async {
      if (text == null) {
        await service.hide();
      } else {
        await service.show(text);
      }
    });
  }

  /// Android only lets an app that is on screen start it, so once more now.
  void _retry() {
    _away?.cancel();
    _away = null;
    _gaveUp = false;
    _shown = null;
    _sync();
  }

  void dispose() {
    link.removeListener(_sync);
    _away?.cancel();
    _life.dispose();
    _set(null);
  }
}
