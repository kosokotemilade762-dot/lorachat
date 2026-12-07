import 'background_service_stub.dart'
    if (dart.library.io) 'background_service_io.dart';

/// Keeps the app alive in the background so the board link survives the
/// screen turning off (Phase 7, DECISIONS #73). On Android this is a
/// foreground service with a quiet, ongoing notification; elsewhere it does
/// nothing (iOS keeps BLE apps alive itself; the web preview has no BLE).
abstract class BackgroundService {
  factory BackgroundService.platform() = PlatformBackgroundService;

  /// Starts the service, or updates its notification if it's running.
  Future<void> show(String title, String text);

  /// Stops the service.
  Future<void> hide();
}

/// Tests: records what would be shown.
class FakeBackgroundService implements BackgroundService {
  String? text;
  int shows = 0;
  bool get running => text != null;
  @override
  Future<void> show(String title, String text) async {
    shows++;
    this.text = text;
  }

  @override
  Future<void> hide() async => text = null;
}
