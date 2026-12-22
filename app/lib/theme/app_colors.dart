import 'package:flutter/painting.dart';

/// The only place colors are defined (docs/UI_GUIDELINES.md "Token files").
/// Dark theme first: high contrast for dark, crowded venues.
abstract final class AppColors {
  // Surfaces
  static const background = Color(0xFF0A0C0F);
  static const surface = Color(0xFF14171C);
  static const surfaceRaised = Color(0xFF1D2229);
  static const outline = Color(0xFF2E353F);

  // Text
  static const textPrimary = Color(0xFFF3F5F7);
  static const textSecondary = Color(0xFFA9B2BC);
  static const textOnAccent = Color(0xFF04201D);

  // Brand
  static const accent = Color(0xFF2DD4BF);
  static const accentMuted = Color(0xFF134E48);

  /// Text on [accentMuted].
  static const onAccentMuted = Color(0xFFF3F5F7);

  /// Unread count of a muted chat.
  static const badgeMuted = Color(0xFF3B4450);

  /// Behind a message found by search or opened from a pin, for a moment.
  static const highlight = Color(0x552DD4BF);

  // Message bubbles
  static const bubbleOutgoing = Color(0xFF0F766E);
  static const bubbleIncoming = Color(0xFF242B34);
  static const bubbleText = Color(0xFFF3F5F7);
  static const bubbleFailed = Color(0xFF5B1D1D);

  // Replies and reactions
  /// Quoted message inside a bubble (darker than the bubble it sits in).
  static const quoteOnIncoming = Color(0xFF1A2027);
  static const quoteOnOutgoing = Color(0xFF0B5A54);
  static const quoteBar = accent;
  static const reactionChip = surfaceRaised;

  /// Your own reaction chip / the selected reaction in the picker.
  static const reactionMine = accentMuted;

  // States
  static const success = Color(0xFF4ADE80);
  static const error = Color(0xFFF87171);
  static const warning = Color(0xFFFBBF24);

  // Signal bars (RSSI)
  static const signalStrong = Color(0xFF4ADE80);
  static const signalMedium = Color(0xFFFBBF24);
  static const signalWeak = Color(0xFFFB923C);
  static const signalNone = Color(0xFF4B5563);

  // Effects
  static const ripple = accent;
  static const scanRing = accent;
  static const scrim = Color(0xCC000000);

  /// QR codes stay dark-on-white even in the dark theme: phone scanners
  /// read that most reliably, and it's what the venue lighting needs.
  static const qrBackground = Color(0xFFFFFFFF);
  static const qrModules = Color(0xFF0A0C0F);

  // Map, location, SOS (Phase 6c)
  /// SOS button, banner and markers: the loudest color in the app.
  static const sos = Color(0xFFEF4444);
  static const sosSurface = Color(0xFF4A1111);
  static const onSos = Color(0xFFFFFFFF);

  /// You on the map/radar, and the accuracy circle around you.
  static const me = Color(0xFF60A5FA);
  static const meAccuracy = Color(0x3360A5FA);

  /// Other people: live share (accent), pin (neutral), old (faded).
  static const markerLive = accent;
  static const markerPin = Color(0xFFE5E7EB);
  static const markerStale = Color(0xFF6B7280);
  static const markerText = Color(0xFF04201D);

  /// "Probably within here" around someone on the map: GPS accuracy plus how
  /// far they may have walked since their last update (DECISIONS #66).
  static const markerArea = Color(0x1F2DD4BF);
  static const markerAreaBorder = Color(0x662DD4BF);
  static const sosArea = Color(0x26EF4444);
  static const sosAreaBorder = Color(0x80EF4444);

  /// Radar rings and the empty map background.
  static const radarRing = Color(0xFF26303B);
  static const radarBackground = Color(0xFF0D1116);

  /// Compass arrow on the Find screen; turns [success] when you face the target.
  static const compassArrow = accent;
  static const compassDial = Color(0xFF1A2027);

  /// Tinted card behind the key-change warning.
  static const warningSurface = Color(0xFF3A2E0B);
  static const transparent = Color(0x00000000);
}
