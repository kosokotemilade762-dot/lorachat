import 'chat_store.dart';
import 'models.dart';

/// What one search found (DECISIONS #89). Everything is on this phone; the
/// store already holds every message, so this is a plain text scan.
class ChatSearchResults {
  const ChatSearchResults({
    this.people = const [],
    this.rooms = const [],
    this.messages = const [],
  });
  final List<Peer> people;
  final List<Conversation> rooms;

  /// Newest first, at most [ChatSearch.maxMessages].
  final List<(Conversation, ChatMessage)> messages;

  bool get isEmpty => people.isEmpty && rooms.isEmpty && messages.isEmpty;
}

abstract final class ChatSearch {
  static const maxMessages = 100;

  /// Upper and lower case are the same. People match on your name for them
  /// and on their own. Blocked people and what they wrote never show.
  static ChatSearchResults run(ChatStore store, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const ChatSearchResults();
    bool has(String s) => s.toLowerCase().contains(q);

    final people = store.peers
        .where((p) => !p.blocked && (has(p.displayName) || has(p.nickname)))
        .toList();
    final rooms = store.activeConversations
        .where((c) => c.kind == ConversationKind.room && has(c.title))
        .toList();
    final messages = <(Conversation, ChatMessage)>[];
    for (final c in store.activeConversations) {
      for (final m in store.visibleMessages(c)) {
        if (m.notice || m.concealed) continue;
        if (has(searchableText(m))) messages.add((c, m));
      }
    }
    messages.sort((a, b) => b.$2.at.compareTo(a.$2.at));
    return ChatSearchResults(
      people: people,
      rooms: rooms,
      messages: messages.take(maxMessages).toList(),
    );
  }

  /// The words in a message (an SOS is found by its note).
  static String searchableText(ChatMessage m) =>
      m.location?.kind == LocationKind.sos
      ? '${m.text} ${m.location!.note}'
      : m.poll != null
      ? '${m.text} ${m.poll!.choices.join(' ')}'
      : m.text;
}
