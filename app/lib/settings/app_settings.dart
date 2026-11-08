import 'package:flutter/foundation.dart';

import '../theme/app_haptics.dart';

/// User preferences. In memory for now; persisted with the database in Phase 5.
class AppSettings extends ChangeNotifier {
  bool get haptics => AppHaptics.enabled;
  bool get incomingHaptics => AppHaptics.incomingEnabled;

  set haptics(bool v) {
    AppHaptics.enabled = v;
    notifyListeners();
  }

  set incomingHaptics(bool v) {
    AppHaptics.incomingEnabled = v;
    notifyListeners();
  }
}
