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

  /// Starts reconnecting to the saved board (if any), then keeps the saved
  /// board up to date.
  void start(Map<String, String> settings, {bool resume = true}) {
    final id = settings[idKey] ?? '';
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

  void _onChange() {
    final b = link.board;
    if (link.state == LinkState.connected && b != null && b.id != _saved) {
      _saved = b.id;
      repo.setSetting(idKey, b.id);
      repo.setSetting(nameKey, b.name);
    } else if (link.state == LinkState.idle && b == null && _saved.isNotEmpty) {
      _saved = '';
      repo.setSetting(idKey, '');
    }
  }
}
