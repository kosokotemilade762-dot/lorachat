/// The built-in moods (docs/design/moods.md). The order is the code on the
/// air, from 1, so only ever add at the end.
enum MoodKind {
  hyped('Hyped'),
  chill('Chill'),
  happy('Happy'),
  tired('Tired'),
  overwhelmed('Overwhelmed'),
  inThePit('In the pit'),
  gettingFood('Getting food'),
  atTheBar('At the bar'),
  bathroom('Bathroom'),
  headingOut('Heading out'),
  comeFindMe('Come find me'),
  needABreak('Need a break'),
  dontDisturb("Don't disturb"),
  lowBattery('Low battery');

  const MoodKind(this.label);
  final String label;
}

/// A mood to show around somebody's picture. One you make yourself takes its
/// color from one built-in mood and its symbol and movement from another.
class Mood {
  const Mood(this.symbol) : color = symbol, ownLabel = null;
  const Mood.custom({
    required String this.ownLabel,
    required this.color,
    required this.symbol,
  });

  final MoodKind color;
  final MoodKind symbol;

  /// The words of a mood you made yourself.
  final String? ownLabel;

  String get label => ownLabel ?? symbol.label;

  @override
  bool operator ==(Object other) =>
      other is Mood &&
      other.color == color &&
      other.symbol == symbol &&
      other.ownLabel == ownLabel;

  @override
  int get hashCode => Object.hash(color, symbol, ownLabel);
}
