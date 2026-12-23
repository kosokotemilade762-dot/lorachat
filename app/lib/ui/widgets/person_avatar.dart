import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../profile/avatar_code.dart';
import '../../profile/profile_service.dart';
import '../../theme/app_sizes.dart';
import 'avatar_art.dart';

/// Someone's round picture (DECISIONS #93): their profile picture, else the
/// avatar they built, else one drawn from their id. So there's always one.
class PersonAvatar extends StatelessWidget {
  const PersonAvatar({
    super.key,
    required this.userId,
    this.size = AppSizes.avatar,
  });
  final int userId;
  final double size;

  @override
  Widget build(BuildContext context) {
    context.watch<ChatStore?>(); // a new profile arrived
    final profiles = context.watch<ProfileService?>();
    final picture = profiles?.pictureOf(userId);
    final art = AvatarArt(
      avatar: profiles?.avatarOf(userId) ?? AvatarCode.fromUserId(userId),
      size: size,
    );
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: picture == null
            ? art
            : ClipOval(
                child: Image.memory(
                  picture,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) => art,
                ),
              ),
      ),
    );
  }
}
