import 'package:flutter/painting.dart';

/// Built-in chat backgrounds and bubble colors (DECISIONS #90). The ids are
/// saved, so never reuse one for a different look.
class ChatBackground {
  const ChatBackground(this.id, this.name, this.colors);
  final String id;
  final String name;

  /// One color, or a gradient from top left to bottom right.
  final List<Color> colors;

  Gradient get gradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: colors.length == 1 ? [colors.first, colors.first] : colors,
  );

  static const all = [
    ChatBackground('stage', 'Stage', [
      Color(0xFF4A1D5E),
      Color(0xFF14306B),
      Color(0xFF0B4A46),
    ]),
    ChatBackground('sunset', 'Sunset', [
      Color(0xFFB4532A),
      Color(0xFF7A2150),
      Color(0xFF2B1B52),
    ]),
    ChatBackground('ocean', 'Ocean', [Color(0xFF0B3B5E), Color(0xFF062029)]),
    ChatBackground('forest', 'Forest', [Color(0xFF1F4D33), Color(0xFF0C1F17)]),
    ChatBackground('sky', 'Sky', [Color(0xFFBBDDF5), Color(0xFFEAF4FB)]),
    ChatBackground('peach', 'Peach', [Color(0xFFFBD5C0), Color(0xFFFCEFE6)]),
    ChatBackground('graphite', 'Graphite', [Color(0xFF2A2F37)]),
    ChatBackground('paper', 'Paper', [Color(0xFFF2F0EA)]),
  ];

  static ChatBackground? byId(String? id) {
    for (final b in all) {
      if (b.id == id) return b;
    }
    return null;
  }
}

/// Colors for your own bubbles. Text on them is black or white, whichever
/// reads better.
const chatBubbleColors = <(String, Color)>[
  ('Blue', Color(0xFF2563EB)),
  ('Purple', Color(0xFF7C3AED)),
  ('Pink', Color(0xFFBE185D)),
  ('Red', Color(0xFFB91C1C)),
  ('Orange', Color(0xFFF59E0B)),
  ('Green', Color(0xFF15803D)),
  ('Sky', Color(0xFF7DD3FC)),
  ('Grey', Color(0xFF4B5563)),
];
