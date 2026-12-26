import 'dart:async';

import 'package:flutter/widgets.dart';

import 'background_service.dart';
import 'node_link.dart';

/// Runs the [BackgroundService] while there is a board to stay connected to,
/// or to come back to.
class BackgroundKeeper {
  BackgroundKeeper({
    required this.link,
    required this.service,
    this._enabled = true,
  }) {
    link.addListener(_sync);
    _life = AppLifecycleListener(onResume: _retry);
    _sync();
  }

  /// The link to the real board.
  final NodeLink link;
  final BackgroundService service;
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
    if (!_enabled) return null;
    final name = link.board?.name ?? 'your board';
    return switch (link.state) {
      LinkState.connected => 'Connected to $name',
      LinkState.reconnecting => 'Looking for $name…',
      LinkState.lost => 'Bluetooth is off',
      LinkState.idle || LinkState.scanning || LinkState.connecting => null,
    };
  }

  void _sync() => _set(_text);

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
    if (_shown == null) return;
    _shown = null;
    _sync();
  }

  void dispose() {
    link.removeListener(_sync);
    _life.dispose();
    _set(null);
  }
}
