import 'package:flutter/material.dart';

import '../../chat/chat_service.dart';
import '../../chat/models.dart';
import 'name_dialog.dart';

/// Joining a room with the name of one you're in, but another key, replaces
/// yours and deletes its messages. Ask first (DECISIONS #110).
Future<bool> askReplaceRoom(
  BuildContext context,
  ChatService service,
  Conversation old,
) async {
  final why = service.cantLeave(old.id);
  if (why != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
    return false;
  }
  return askYesNo(
    context,
    title: 'Replace ${old.title}?',
    body:
        'You already have a room called ${old.title}, with a different key. '
        'Joining this one deletes your messages in the old one from this '
        'phone, and you leave it.',
    yes: 'Replace',
    danger: true,
  );
}
