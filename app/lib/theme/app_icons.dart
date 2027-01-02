import 'package:flutter/widgets.dart';

import '../chat/models.dart' show SosType;
import '../protocol/payloads.dart' show PlaceType;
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
  static IconData map({bool active = false}) =>
      _w(PhosphorLight.mapTrifold, PhosphorFill.mapTrifold, active);

  // Messaging
  static IconData get send => PhosphorLight.paperPlaneRight;
  static IconData get check => PhosphorLight.check;
  static IconData get retry => PhosphorLight.arrowClockwise;
  static IconData get room => PhosphorLight.hash;
  static IconData get user => PhosphorLight.user;
  static IconData get users => PhosphorLight.usersThree;
  static IconData get newMessage => PhosphorLight.plus;
  static IconData get back => PhosphorLight.caretLeft;
  static IconData get expand => PhosphorLight.caretDown;
  static IconData get advanced => PhosphorLight.slidersHorizontal;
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

  // Inbox tools (DECISIONS #89)
  static IconData get search => PhosphorLight.magnifyingGlass;
  static IconData get pin => PhosphorLight.pushPin;
  static IconData get unpin => PhosphorLight.pushPinSlash;
  static IconData get folder => PhosphorLight.folder;
  static IconData get newFolder => PhosphorLight.folderPlus;
  static IconData get mute => PhosphorLight.bellSlash;
  static IconData get block => PhosphorLight.prohibit;
  static IconData get more => PhosphorLight.dotsThree;
  static IconData get select => PhosphorLight.checkCircle;
  static IconData get unselected => PhosphorLight.circle;

  /// Always Fill: a ticked item must read as solid.
  static IconData get selected => PhosphorFill.checkCircle;
  static IconData get moveUp => PhosphorLight.caretUp;
  static IconData get dragHandle => PhosphorLight.dotsSixVertical;

  // Chat features (DECISIONS #91)
  static IconData get poll => PhosphorLight.chartBar;
  static IconData get effect => PhosphorLight.sparkle;
  static IconData get party => PhosphorLight.confetti;
  static IconData get disappearing => PhosphorLight.timer;

  static IconData get profile => PhosphorLight.userCircle;
  static IconData get face => PhosphorLight.smiley;

  // Appearance (DECISIONS #90)
  static IconData get darkMode => PhosphorLight.moon;
  static IconData get lightMode => PhosphorLight.sun;
  static IconData get chatStyle => PhosphorLight.paintBrush;

  // Thumbnails (DECISIONS #67)
  static IconData get image => PhosphorLight.image;
  static IconData get imageIncomplete => PhosphorLight.imageBroken;

  // Contacts / verification
  static IconData get qrCode => PhosphorLight.qrCode;
  static IconData get scan => PhosphorLight.scan;
  static IconData get keyChanged => PhosphorLight.shieldWarning;
  static IconData get camera => PhosphorLight.camera;

  /// Always Fill: the badge must read as solid at small sizes.
  static IconData get verified => PhosphorFill.sealCheck;

  // Map, location, SOS (Phase 6c)
  static IconData get location => PhosphorLight.mapPin;
  static IconData get liveLocation => PhosphorLight.navigationArrow;
  static IconData get recenter => PhosphorLight.crosshair;
  static IconData get compass => PhosphorLight.compass;
  static IconData get gps => PhosphorLight.gpsFix;
  static IconData get download => PhosphorLight.downloadSimple;
  static IconData get delete => PhosphorLight.trash;
  static IconData get stop => PhosphorLight.stopCircle;
  static IconData get timer => PhosphorLight.clockCountdown;
  static IconData get walk => PhosphorLight.personSimpleWalk;

  // Places (DECISIONS #122)
  static IconData get addPlace => PhosphorLight.mapPinPlus;
  static IconData get places => PhosphorLight.listBullets;

  /// Always Fill: they must read as solid on the map.
  static IconData place(PlaceType t) => switch (t) {
    PlaceType.bathroom => PhosphorFill.toilet,
    PlaceType.water => PhosphorFill.drop,
    PlaceType.food => PhosphorFill.forkKnife,
    PlaceType.parking => PhosphorFill.car,
    PlaceType.meetUp => PhosphorFill.flag,
    PlaceType.firstAid => PhosphorFill.firstAid,
    PlaceType.exit => PhosphorFill.doorOpen,
    PlaceType.other => PhosphorFill.mapPin,
  };

  /// Always Fill: SOS must read as solid and urgent.
  static IconData get sos => PhosphorFill.siren;

  /// The kind of emergency, always Fill (DECISIONS #92).
  static IconData sosType(SosType t) => switch (t) {
    SosType.medical => PhosphorFill.firstAid,
    SosType.lost => PhosphorFill.question,
    SosType.unsafe => PhosphorFill.warningCircle,
    _ => sos,
  };

  // Board / radio
  static IconData get bluetooth => PhosphorLight.bluetooth;
  static IconData get bluetoothConnected => PhosphorLight.bluetoothConnected;
  static IconData get bluetoothOff => PhosphorLight.bluetoothSlash;
  static IconData get broadcast => PhosphorLight.broadcast;
  static IconData get phone => PhosphorLight.deviceMobile;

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
