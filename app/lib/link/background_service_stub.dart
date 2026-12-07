import 'background_service.dart';

/// Web preview: no background service.
class PlatformBackgroundService implements BackgroundService {
  @override
  Future<void> show(String title, String text) async {}
  @override
  Future<void> hide() async {}
}
