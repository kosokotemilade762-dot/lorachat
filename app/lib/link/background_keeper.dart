import 'dart:async';

import 'auto_reconnect.dart';
import 'background_service.dart';
import 'node_link.dart';

/// Runs the background service while there's a board to stay connected to:
/// connected, or reconnecting to the remembered one (DECISIONS #73).
class BackgroundKeeper {
  BackgroundKeeper({
    required this.link,
    required this.auto,
    required this.service,
  }) {
    link.addListener(_sync);
    auto.addListener(_sync);
    _sync();
  }

  final NodeLink link;
  final AutoReconnect auto;
  final BackgroundService service;
  String? _shown;

  static const title = 'LoRaChat';

  void _sync() {
    final String? text;
    if (link.state == LinkState.connected) {
      text = 'Connected to ${link.boardLabel}. Messages arrive with the '
          'screen off.';
    } else if (auto.active) {
      text = 'Looking for ${auto.board!.name}…';
    } else {
      text = null;
    }
    if (text == _shown) return;
    _shown = text;
    if (text == null) {
      unawaited(service.hide());
    } else {
      unawaited(service.show(title, text));
    }
  }

  void dispose() {
    link.removeListener(_sync);
    auto.removeListener(_sync);
    unawaited(service.hide());
  }
}
