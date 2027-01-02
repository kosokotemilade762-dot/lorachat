import '../storage/chat_repository.dart';
import 'ble_node_link.dart';
import 'node_link.dart';

/// Remembers the last board you connected to, so the app reconnects to it by
/// itself after a restart (fix 3, DECISIONS #77). "Forget this board" /
/// Disconnect clears it.
class BoardMemory {
  BoardMemory({required this.link, required this.repo, String? savedId})
    : _saved = savedId ?? '';

  static const idKey = 'last_board_id';
  static const nameKey = 'last_board_name';

  final BleNodeLink link;
  final ChatRepository repo;
  String _saved;
  String? _savedName;

  /// Starts reconnecting to the saved board (if any), then keeps the saved
  /// board up to date.
  void start(Map<String, String> settings, {bool resume = true}) {
    final id = settings[idKey] ?? '';
    _savedName = settings[nameKey];
    if (resume && id.isNotEmpty) {
      link.resume(
        DiscoveredBoard(
          id: id,
          name: settings[nameKey] ?? 'LoRaChat board',
          rssi: 0,
        ),
      );
    }
    link.addListener(_onChange);
  }

  void stop() => link.removeListener(_onChange);

  /// The board that should be saved: null = nothing to do yet.
  DiscoveredBoard? _wanted;
  bool _forget = false;
  bool _writing = false;

  void _onChange() {
    final b = link.board;
    if (link.state == LinkState.connected && b != null) {
      _wanted = b;
      _forget = false;
    } else if (link.state == LinkState.idle && b == null) {
      _wanted = null;
      _forget = true;
    }
    _save();
  }

  /// One write at a time. [_saved] only changes once it's really stored, so a
  /// failed one is tried again at the next change.
  Future<void> _save() async {
    if (_writing) return;
    _writing = true;
    try {
      while (true) {
        final b = _wanted;
        if (b != null && (b.id != _saved || b.name != _savedName)) {
          await repo.setSetting(nameKey, b.name);
          await repo.setSetting(idKey, b.id);
          _saved = b.id;
          _savedName = b.name;
        } else if (_forget && _saved.isNotEmpty) {
          await repo.setSetting(idKey, '');
          _saved = '';
        } else {
          break;
        }
      }
    } catch (_) {
      // Storage trouble: the next change tries again.
    } finally {
      _writing = false;
    }
  }
}
