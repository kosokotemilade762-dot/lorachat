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

  /// Tinted card behind the key-change warning.
  static const warningSurface = Color(0xFF3A2E0B);
  static const transparent = Color(0x00000000);
}
