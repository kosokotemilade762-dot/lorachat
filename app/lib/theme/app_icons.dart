import 'package:flutter/widgets.dart';

import 'phosphor.dart';

/// Every icon the app uses (UI_GUIDELINES.md §4). Screens never touch Phosphor
/// or Material icons directly. Phosphor fonts are bundled locally (DECISIONS #21).
/// Light = inactive/default, Fill = active/selected. Never mix weights inside one component.
abstract final class AppIcons {
  static IconData _w(IconData light, IconData fill, bool active) =>
      active ? fill : light;

  // Tabs
  static IconData chats({bool active = false}) =>
      _w(PhosphorLight.chatsCircle, PhosphorFill.chatsCircle, active);
  static IconData board({bool active = false}) =>
      _w(PhosphorLight.broadcast, PhosphorFill.broadcast, active);
  static IconData settings({bool active = false}) =>
      _w(PhosphorLight.gear, PhosphorFill.gear, active);
  static IconData people({bool active = false}) =>
      _w(PhosphorLight.addressBook, PhosphorFill.addressBook, active);

  // Messaging
  static IconData get send => PhosphorLight.paperPlaneRight;
  static IconData get check => PhosphorLight.check;
  static IconData get retry => PhosphorLight.arrowClockwise;
  static IconData get room => PhosphorLight.hash;
  static IconData get user => PhosphorLight.user;
  static IconData get users => PhosphorLight.usersThree;
  static IconData get newMessage => PhosphorLight.plus;
  static IconData get back => PhosphorLight.caretLeft;
  static IconData get close => PhosphorLight.x;
  static IconData get lock => PhosphorLight.lockSimple;
  static IconData get publicRoom => PhosphorLight.globe;
  static IconData get leave => PhosphorLight.signOut;
  static IconData get fingerprint => PhosphorLight.fingerprint;
  static IconData get edit => PhosphorLight.pencilSimple;
  static IconData get show => PhosphorLight.eye;
  static IconData get reply => PhosphorLight.arrowBendUpLeft;
  static IconData get copy => PhosphorLight.copy;
  static IconData get notification => PhosphorLight.bell;
  static IconData get hide => PhosphorLight.eyeSlash;

  // Contacts / verification
  static IconData get qrCode => PhosphorLight.qrCode;
  static IconData get scan => PhosphorLight.scan;
  static IconData get keyChanged => PhosphorLight.shieldWarning;
  static IconData get camera => PhosphorLight.camera;

  /// Always Fill: the badge must read as solid at small sizes.
  static IconData get verified => PhosphorFill.sealCheck;

  // Board / radio
  static IconData get bluetooth => PhosphorLight.bluetooth;
  static IconData get bluetoothConnected => PhosphorLight.bluetoothConnected;
  static IconData get bluetoothOff => PhosphorLight.bluetoothSlash;
  static IconData get broadcast => PhosphorLight.broadcast;

  /// TODO(art): custom LoRa-board SVG via flutter_svg (Phosphor has none).
  static IconData get loraBoard => PhosphorLight.cpu;

  // Battery
  static IconData battery(int? percent) {
    if (percent == null) {
      return PhosphorLight.batteryEmpty; // unknown: neutral, not alarming
    }
    if (percent >= 75) return PhosphorLight.batteryFull;
    if (percent >= 40) return PhosphorLight.batteryMedium;
    if (percent >= 15) return PhosphorLight.batteryLow;
    return PhosphorLight.batteryWarning;
  }

  // Settings / misc
  static IconData get vibrate => PhosphorLight.vibrate;
  static IconData get info => PhosphorLight.info;
  static IconData get palette => PhosphorLight.palette;
  static IconData get warning => PhosphorLight.warningCircle;

  // Mascot placeholders (replaced by Rive art later; see MascotView)
  /// TODO(art): custom antenna SVG (Phosphor has no antenna icon).
  static IconData get mascotSearching => PhosphorLight.radio;
  static IconData get mascotWaiting => PhosphorLight.chatCircle;
  static IconData get mascotLost => PhosphorLight.usersThree;
  static IconData get mascotSleepy => PhosphorLight.moonStars;
  static IconData get mascotCelebrating => PhosphorLight.confetti;
}
