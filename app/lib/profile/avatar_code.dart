/// A build-your-own avatar in 4 bytes (PROTOCOL.md §3.6.3): character, color,
/// face, accessory, the first one highest. Numbers a newer app added wrap
/// around, so an avatar always draws.
class AvatarCode {
  const AvatarCode({
    this.character = 0,
    this.color = 0,
    this.face = 0,
    this.accessory = 0,
  });

  factory AvatarCode.of(int code) => AvatarCode(
    character: (code >> 24 & 0xFF) % characters.length,
    color: (code >> 16 & 0xFF) % colors,
    face: (code >> 8 & 0xFF) % faces.length,
    accessory: (code & 0xFF) % accessories.length,
  );

  /// What someone looks like until you have their profile: always the same
  /// for the same person.
  factory AvatarCode.fromUserId(int userId) {
    // Spreads neighbouring ids over different looks.
    final h = (userId * 0x9E3779B1) & 0xFFFFFFFF;
    return AvatarCode(
      character: (h >> 24 & 0xFF) % characters.length,
      color: (h >> 16 & 0xFF) % colors,
      face: (h >> 8 & 0xFF) % faces.length,
      // No accessory: those are for people who built their own.
    );
  }

  final int character;
  final int color;
  final int face;
  final int accessory;

  static const characters = [
    'Pebble',
    'Sprout',
    'Horns',
    'Long ears',
    'Round ears',
    'Pointy ears',
    'Antenna',
    'Ghost',
  ];
  static const faces = [
    'Smile',
    'Grin',
    'Wink',
    'Sleepy',
    'Wow',
    'Cool',
    'Tongue out',
    'Shy',
  ];
  static const accessories = [
    'None',
    'Headphones',
    'Sunglasses',
    'Party hat',
    'Beanie',
    'Bandana',
    'Glow necklace',
    'Star face paint',
  ];

  /// How many colors AppColors.avatars has.
  static const colors = 10;

  int get code => character << 24 | color << 16 | face << 8 | accessory;

  AvatarCode copyWith({int? character, int? color, int? face, int? accessory}) =>
      AvatarCode(
        character: character ?? this.character,
        color: color ?? this.color,
        face: face ?? this.face,
        accessory: accessory ?? this.accessory,
      );

  String get description =>
      '${characters[character]}, ${faces[face].toLowerCase()} face'
      '${accessory == 0 ? '' : ', ${accessories[accessory].toLowerCase()}'}';

  @override
  bool operator ==(Object other) => other is AvatarCode && other.code == code;
  @override
  int get hashCode => code;
}
