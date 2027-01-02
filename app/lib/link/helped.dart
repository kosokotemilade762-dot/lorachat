import 'package:flutter/foundation.dart';

import '../protocol/bridge_payload.dart';
import '../protocol/frame.dart';
import '../protocol/payloads.dart';

/// How many messages of other people this phone passed on today
/// (DECISIONS #139). Only a number is kept: whose they were isn't.
class Helped extends ChangeNotifier {
  Helped({required this.now});
  final DateTime Function() now;

  static const settingKey = 'helped_today';
  static const _maxKnown = 1024;

  /// Saving, set at start-up.
  void Function(String saved)? onChanged;

  String _day = '';
  int _count = 0;

  /// The same message can go more than one way, or be sent again. In memory
  /// only.
  final _known = <String>{};

  String get _todayIs {
    final t = now();
    return '${t.year}-${t.month}-${t.day}';
  }

  int get today => _day == _todayIs ? _count : 0;

  void restore(String? saved) {
    final parts = saved?.split(':');
    if (parts == null || parts.length != 2) return;
    final n = int.tryParse(parts[1]);
    if (n == null || n < 0) return;
    _day = parts[0];
    _count = n;
  }

  /// [f] went on. Receipts and the like don't count.
  void count(Frame f) {
    final Frame m;
    try {
      m = f.type == FrameType.bridged
          ? BridgedPayload.decode(f.payload).unwrap(f)
          : f;
    } on PayloadFormatException {
      return;
    }
    if (m.type != FrameType.dm && m.type != FrameType.roomMsg) return;
    if (!_known.add('${m.src}:${m.msgId}')) return;
    if (_known.length > _maxKnown) _known.remove(_known.first);
    _count = today + 1;
    _day = _todayIs;
    onChanged?.call('$_day:$_count');
    notifyListeners();
  }
}
