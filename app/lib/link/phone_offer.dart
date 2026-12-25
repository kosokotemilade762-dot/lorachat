import 'dart:async';

import 'package:flutter/foundation.dart';

import 'node_link.dart';
import 'switchable_node_link.dart';

/// Offers Bluetooth mode when the board has been gone for a while. It only
/// asks: the app never switches by itself (docs/design/bluetooth-phone-mesh.md).
class PhoneOffer extends ChangeNotifier {
  PhoneOffer(NodeLink link, {this.askAfter = const Duration(seconds: 30)})
    : _link = link is SwitchableNodeLink && link.phones != null ? link : null {
    _link?.addListener(_onLink);
    _onLink();
  }

  /// Null where Bluetooth mode isn't offered (the web preview).
  final SwitchableNodeLink? _link;
  final Duration askAfter;

  Timer? _timer;
  bool _gone = false;
  bool _asked = false;
  bool _declined = false;

  /// Ask now: the board has been gone for [askAfter] and there's no answer.
  bool get asking => _gone && _asked && !_declined;

  /// After "Not now" there is only a small button, until the board has been
  /// back and drops again.
  bool get declined => _gone && _declined;

  void use() => _link?.setUsePhones(true);

  void notNow() {
    _declined = true;
    notifyListeners();
  }

  void _onLink() {
    final link = _link;
    if (link == null) return;
    final board = link.real.state;
    if (link.usingDemo ||
        board == LinkState.idle ||
        (board == LinkState.connected && link.real.nodeInfo != null)) {
      _asked = _declined = false; // a new disconnect asks again
    } else if (link.usingPhones) {
      _declined = true; // turned off again later: they know about it
    }
    final gone = link.boardGone;
    if (gone == _gone) return;
    _gone = gone;
    _timer?.cancel();
    if (gone && !_asked && !_declined) {
      _timer = Timer(askAfter, () {
        _asked = true;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _link?.removeListener(_onLink);
    super.dispose();
  }
}
