/// A poll in a group chat and the votes this phone has heard.
class PollState {
  PollState({
    required this.question,
    required this.choices,
    Map<int, (int, int)>? votes,
    this.finalCounts,
  }) : votes = votes ?? {};
  final String question;
  final List<String> choices;

  /// user id -> (choice, sent_at). The newest vote of each person counts.
  final Map<int, (int, int)> votes;

  /// Set once its sender closed it: the result their phone counted.
  List<int>? finalCounts;
  bool get closed => finalCounts != null;

  static const previewPrefix = '📊';

  List<int> votersOf(int choice) => [
    for (final e in votes.entries)
      if (e.value.$1 == choice) e.key,
  ];

  List<int> get counts =>
      finalCounts ??
      [for (var i = 0; i < choices.length; i++) votersOf(i).length];

  PollState copy() => PollState(
    question: question,
    choices: choices,
    votes: Map.of(votes),
    finalCounts: finalCounts == null ? null : List.of(finalCounts!),
  );

  Map<String, Object?> toJson() => {
    'q': question,
    'c': choices,
    if (votes.isNotEmpty)
      'v': [
        for (final e in votes.entries) [e.key, e.value.$1, e.value.$2],
      ],
    if (finalCounts != null) 'f': finalCounts,
  };

  static PollState? fromJson(Object? o) {
    if (o is! Map) return null;
    return PollState(
      question: o['q'] as String,
      choices: (o['c'] as List).cast<String>(),
      votes: {
        for (final v in (o['v'] as List? ?? const []).cast<List<Object?>>())
          v[0]! as int: (v[1]! as int, v[2]! as int),
      },
      finalCounts: (o['f'] as List?)?.cast<int>(),
    );
  }
}
