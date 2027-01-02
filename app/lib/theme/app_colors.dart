import 'package:flutter/painting.dart';

/// One complete set of the colors that change between dark and light mode
/// (DECISIONS #90). Text on its surface has a contrast of at least 4.5:1 in
/// both (test/ui/theme_test.dart).
class AppPalette {
  const AppPalette({
    required this.isDark,
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.outline,
    required this.textPrimary,
    required this.textSecondary,
    required this.textOnAccent,
    required this.accent,
    required this.accentMuted,
    required this.onAccentMuted,
    required this.badgeMuted,
    required this.highlight,
    required this.bubbleOutgoing,
    required this.bubbleIncoming,
    required this.bubbleText,
    required this.bubbleFailed,
    required this.quoteOnIncoming,
    required this.quoteOnOutgoing,
    required this.success,
    required this.error,
    required this.warning,
    required this.signalStrong,
    required this.signalMedium,
    required this.signalWeak,
    required this.signalNone,
    required this.me,
    required this.meAccuracy,
    required this.markerPin,
    required this.markerStale,
    required this.markerText,
    required this.markerArea,
    required this.markerAreaBorder,
    required this.sosArea,
    required this.sosAreaBorder,
    required this.radarRing,
    required this.radarBackground,
    required this.compassDial,
    required this.warningSurface,
    required this.moods,
  });
  final bool isDark;
  final Color background;
  final Color surface;
  final Color surfaceRaised;
  final Color outline;
  final Color textPrimary;
  final Color textSecondary;
  final Color textOnAccent;
  final Color accent;
  final Color accentMuted;
  final Color onAccentMuted;
  final Color badgeMuted;
  final Color highlight;
  final Color bubbleOutgoing;
  final Color bubbleIncoming;
  final Color bubbleText;
  final Color bubbleFailed;
  final Color quoteOnIncoming;
  final Color quoteOnOutgoing;
  final Color success;
  final Color error;
  final Color warning;
  final Color signalStrong;
  final Color signalMedium;
  final Color signalWeak;
  final Color signalNone;
  final Color me;
  final Color meAccuracy;
  final Color markerPin;
  final Color markerStale;
  final Color markerText;
  final Color markerArea;
  final Color markerAreaBorder;
  final Color sosArea;
  final Color sosAreaBorder;
  final Color radarRing;
  final Color radarBackground;
  final Color compassDial;
  final Color warningSurface;

  /// One per MoodKind, in its order. At least 3:1 on the background, and never
  /// near the red of an SOS (test/ui/mood_ring_test.dart).
  final List<Color> moods;

  /// High contrast for dark, crowded venues. New installs start here.
  static const dark = AppPalette(
    isDark: true,
    background: Color(0xFF0A0C0F),
    surface: Color(0xFF14171C),
    surfaceRaised: Color(0xFF1D2229),
    outline: Color(0xFF2E353F),
    textPrimary: Color(0xFFF3F5F7),
    textSecondary: Color(0xFFA9B2BC),
    textOnAccent: Color(0xFF04201D),
    accent: Color(0xFF2DD4BF),
    accentMuted: Color(0xFF134E48),
    onAccentMuted: Color(0xFFF3F5F7),
    badgeMuted: Color(0xFF3B4450),
    highlight: Color(0x552DD4BF),
    bubbleOutgoing: Color(0xFF0F766E),
    bubbleIncoming: Color(0xFF242B34),
    bubbleText: Color(0xFFF3F5F7),
    bubbleFailed: Color(0xFF5B1D1D),
    quoteOnIncoming: Color(0xFF1A2027),
    quoteOnOutgoing: Color(0xFF0A4F4A),
    success: Color(0xFF4ADE80),
    error: Color(0xFFF87171),
    warning: Color(0xFFFBBF24),
    signalStrong: Color(0xFF4ADE80),
    signalMedium: Color(0xFFFBBF24),
    signalWeak: Color(0xFFFB923C),
    signalNone: Color(0xFF4B5563),
    me: Color(0xFF60A5FA),
    meAccuracy: Color(0x3360A5FA),
    markerPin: Color(0xFFE5E7EB),
    markerStale: Color(0xFF6B7280),
    markerText: Color(0xFF04201D),
    markerArea: Color(0x1F2DD4BF),
    markerAreaBorder: Color(0x662DD4BF),
    sosArea: Color(0x26EF4444),
    sosAreaBorder: Color(0x80EF4444),
    radarRing: Color(0xFF26303B),
    radarBackground: Color(0xFF0D1116),
    compassDial: Color(0xFF1A2027),
    warningSurface: Color(0xFF3A2E0B),
    moods: [
      Color(0xFFFB923C),
      Color(0xFF38BDF8),
      Color(0xFFFACC15),
      Color(0xFFA5B4FC),
      Color(0xFFC084FC),
      Color(0xFFE879F9),
      Color(0xFFA3E635),
      Color(0xFFD9A066),
      Color(0xFF67E8F9),
      Color(0xFF60A5FA),
      Color(0xFF4ADE80),
      Color(0xFFF9A8D4),
      Color(0xFF94A3B8),
      Color(0xFFC9C27A),
    ],
  );

  static const light = AppPalette(
    isDark: false,
    background: Color(0xFFF4F8F7),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFE6EEEC),
    outline: Color(0xFFC3D0CD),
    textPrimary: Color(0xFF0C1F1D),
    textSecondary: Color(0xFF475855),
    textOnAccent: Color(0xFFFFFFFF),
    accent: Color(0xFF0B5E57),
    accentMuted: Color(0xFFBFE3DE),
    onAccentMuted: Color(0xFF0C1F1D),
    badgeMuted: Color(0xFFC9D3D1),
    highlight: Color(0x330B5E57),
    bubbleOutgoing: Color(0xFFBFE6E0),
    bubbleIncoming: Color(0xFFE3EAE9),
    bubbleText: Color(0xFF0C1F1D),
    bubbleFailed: Color(0xFFFDE2E2),
    quoteOnIncoming: Color(0xFFD3DDDB),
    quoteOnOutgoing: Color(0xFFA9DAD3),
    success: Color(0xFF166534),
    error: Color(0xFFB42318),
    warning: Color(0xFF854D0E),
    signalStrong: Color(0xFF15803D),
    signalMedium: Color(0xFFB45309),
    signalWeak: Color(0xFFC2410C),
    signalNone: Color(0xFF9CA3AF),
    me: Color(0xFF2563EB),
    meAccuracy: Color(0x332563EB),
    markerPin: Color(0xFF374151),
    markerStale: Color(0xFF6B7280),
    markerText: Color(0xFFFFFFFF),
    markerArea: Color(0x1F0B5E57),
    markerAreaBorder: Color(0x660B5E57),
    sosArea: Color(0x26EF4444),
    sosAreaBorder: Color(0x80EF4444),
    radarRing: Color(0xFFC3D0CD),
    radarBackground: Color(0xFFE9F1EF),
    compassDial: Color(0xFFDDE8E5),
    warningSurface: Color(0xFFFDF0D0),
    moods: [
      Color(0xFFA65208),
      Color(0xFF0369A1),
      Color(0xFF856404),
      Color(0xFF4F46E5),
      Color(0xFF7E22CE),
      Color(0xFFA21CAF),
      Color(0xFF4D7C0F),
      Color(0xFF7C4A1E),
      Color(0xFF0E7490),
      Color(0xFF1D4ED8),
      Color(0xFF15803D),
      Color(0xFFB03A7A),
      Color(0xFF475569),
      Color(0xFF6B6420),
    ],
  );
}

/// The only place widgets get colors from (docs/UI_GUIDELINES.md "Token
/// files"). They follow the palette in use, so never keep one in a `const` or
/// a field: read it in build or paint.
abstract final class AppColors {
  static AppPalette _p = AppPalette.dark;
  static AppPalette get palette => _p;

  /// Switches every color. LoRaChatApp then rebuilds the whole tree.
  static void use(AppPalette p) => _p = p;

  /// Confetti, fireworks and lasers: the same in dark and light mode.
  static const party = [
    Color(0xFF2DD4BF),
    Color(0xFFF472B6),
    Color(0xFFFBBF24),
    Color(0xFF60A5FA),
    Color(0xFFA78BFA),
    Color(0xFFFB923C),
  ];

  /// Avatar bodies, and the ink and highlights drawn on them (DECISIONS #93).
  static const avatars = [
    Color(0xFF2DB5A3),
    Color(0xFFE86A92),
    Color(0xFFF2A93B),
    Color(0xFF5B8DEF),
    Color(0xFF9B7BE8),
    Color(0xFFEF7D4F),
    Color(0xFF6BBF59),
    Color(0xFF48B4D9),
    Color(0xFFD9C24A),
    Color(0xFF9AA7B4),
  ];
  static const avatarInk = Color(0xFF1B2430);
  static const avatarLight = Color(0xFFFFFFFF);
  static const avatarBlush = Color(0xFFF08A9B);

  /// The show behind two avatars hanging out: always night.
  static const showSkyTop = Color(0xFF141B3A);
  static const showSkyBottom = Color(0xFF4A2A63);
  static const showCrowd = Color(0xFF0B0F20);

  static Color get background => _p.background;
  static Color get surface => _p.surface;
  static Color get surfaceRaised => _p.surfaceRaised;
  static Color get outline => _p.outline;
  static Color get textPrimary => _p.textPrimary;
  static Color get textSecondary => _p.textSecondary;
  static Color get textOnAccent => _p.textOnAccent;
  static Color get accent => _p.accent;
  static Color get accentMuted => _p.accentMuted;
  /// Text on [accentMuted].
  static Color get onAccentMuted => _p.onAccentMuted;
  /// Unread count of a muted chat.
  static Color get badgeMuted => _p.badgeMuted;
  /// Behind a message found by search or opened from a pin, for a moment.
  static Color get highlight => _p.highlight;
  static Color get bubbleOutgoing => _p.bubbleOutgoing;
  static Color get bubbleIncoming => _p.bubbleIncoming;
  static Color get bubbleText => _p.bubbleText;
  static Color get bubbleFailed => _p.bubbleFailed;
  /// Quoted message inside a bubble (darker than the bubble it sits in).
  static Color get quoteOnIncoming => _p.quoteOnIncoming;
  static Color get quoteOnOutgoing => _p.quoteOnOutgoing;
  static Color get quoteBar => accent;
  static Color get reactionChip => surfaceRaised;
  /// Your own reaction chip / the selected reaction in the picker.
  static Color get reactionMine => accentMuted;
  static Color get success => _p.success;
  static Color get error => _p.error;
  static Color get warning => _p.warning;
  static Color get signalStrong => _p.signalStrong;
  static Color get signalMedium => _p.signalMedium;
  static Color get signalWeak => _p.signalWeak;
  static Color get signalNone => _p.signalNone;
  static Color get ripple => accent;
  static Color get scanRing => accent;
  /// You on the map/radar, and the accuracy circle around you.
  static Color get me => _p.me;
  static Color get meAccuracy => _p.meAccuracy;
  /// Other people: live share (accent), pin (neutral), old (faded).
  static Color get markerLive => accent;
  static Color get markerPin => _p.markerPin;
  static Color get markerStale => _p.markerStale;
  static Color get markerText => _p.markerText;
  /// "Probably within here" around someone on the map: GPS accuracy plus how
  /// far they may have walked since their last update (DECISIONS #66).
  static Color get markerArea => _p.markerArea;
  static Color get markerAreaBorder => _p.markerAreaBorder;
  static Color get sosArea => _p.sosArea;
  static Color get sosAreaBorder => _p.sosAreaBorder;
  /// Radar rings and the empty map background.
  static Color get radarRing => _p.radarRing;
  static Color get radarBackground => _p.radarBackground;
  /// Compass arrow on the Find screen; turns [success] when you face the target.
  static Color get compassArrow => accent;
  static Color get compassDial => _p.compassDial;
  /// Tinted card behind the key-change warning.
  static Color get warningSurface => _p.warningSurface;

  // The same in both modes.
  static const scrim = Color(0xCC000000);
  /// QR codes stay dark-on-white even in the dark theme: phone scanners
  /// read that most reliably, and it's what the venue lighting needs.
  static const qrBackground = Color(0xFFFFFFFF);
  static const qrModules = Color(0xFF0A0C0F);
  /// SOS button, banner and markers: the loudest color in the app.
  /// The bright rim and highlight of glass surfaces.
  static const glassEdge = Color(0xFFFFFFFF);

  static const sos = Color(0xFFEF4444);

  /// Behind white text ([onSos]): [sos] itself is too light for it (3.8:1).
  static const sosFill = Color(0xFFD32F2F);

  /// SOS words on a normal surface.
  static Color get sosText => palette.isDark ? sos : sosFill;
  static const sosSurface = Color(0xFF4A1111);
  static const onSos = Color(0xFFFFFFFF);
  static const transparent = Color(0x00000000);

  /// Black or white, whichever reads better on [fill] (always ≥ 4.5:1).
  static Color textOn(Color fill) =>
      contrast(fill, const Color(0xFF000000)) >=
          contrast(fill, const Color(0xFFFFFFFF))
      ? const Color(0xFF000000)
      : const Color(0xFFFFFFFF);

  /// WCAG contrast ratio, 1 to 21.
  static double contrast(Color a, Color b) {
    final x = a.computeLuminance() + 0.05;
    final y = b.computeLuminance() + 0.05;
    return x > y ? x / y : y / x;
  }
}
