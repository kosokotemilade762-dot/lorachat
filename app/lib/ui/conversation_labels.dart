import 'package:flutter/widgets.dart';

import '../chat/models.dart';
import '../theme/app_icons.dart';

/// One place that decides how a conversation is labelled, so the list and the
/// thread header always agree.
IconData conversationIcon(Conversation c) => switch (c.kind) {
  ConversationKind.direct => AppIcons.user,
  ConversationKind.room when c.protectedRoom => AppIcons.lock,
  ConversationKind.room => AppIcons.room,
};

String conversationSubtitle(Conversation c) => switch (c.kind) {
  ConversationKind.direct => 'Direct · end-to-end encrypted',
  ConversationKind.room when c.protectedRoom => 'Password room · members only',
  ConversationKind.room => 'Public · anyone nearby can read',
};
