import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../crypto/key_ring.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import '../routes.dart';
import '../widgets/fingerprint_text.dart';
import '../widgets/key_change_banner.dart';
import '../widgets/name_dialog.dart';
import '../widgets/person_avatar.dart';
import '../widgets/photo_collage.dart';
import '../widgets/screen_header.dart';
import '../widgets/verified_badge.dart';
import 'chat_options_sheet.dart' show toggleMute;
import 'find_screen.dart';
import 'scan_screen.dart';
import 'thread_screen.dart';

/// Someone's profile page (DECISIONS #93): picture, bio, the photos you two
/// shared, and their key under Security.
class ContactScreen extends StatelessWidget {
  const ContactScreen({super.key, required this.userId});
  final int userId;

  static Future<void> _rename(
    BuildContext context,
    ChatStore store,
    Peer peer,
  ) async {
    final name = await askName(
      context,
      title: 'Your name for ${peer.nickname}',
      hint: peer.nickname,
      initial: peer.alias ?? '',
      allowEmpty: true,
    );
    if (name == null) return;
    AppHaptics.selection();
    store.setAlias(peer.userId, name);
  }

  static Future<void> _toggleBlock(
    BuildContext context,
    ChatStore store,
    Peer peer,
  ) async {
    if (!peer.blocked) {
      final yes = await askYesNo(
        context,
        title: 'Block ${peer.displayName}?',
        body:
            "You won't see their messages, photos or votes on this phone. An "
            'SOS from them still shows, because it could be real. If they '
            'reset their identity, you have to block them again.',
        yes: 'Block',
        danger: true,
      );
      if (!yes) return;
    }
    AppHaptics.selection();
    store.setBlocked(peer.userId, !peer.blocked);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final link = context.watch<NodeLink>();
    final service = context.read<ChatService>();
    final text = Theme.of(context).textTheme;
    final peer = store.peer(userId);
    if (peer == null) return const SizedBox.shrink();
    final oldContact = peer.keyChangedFrom == null
        ? null
        : store.peer(peer.keyChangedFrom!);
    final replacement = store.replacementFor(userId);

    final now = link.now();
    final dm = store.conversation('dm:$userId');
    final isMuted = dm?.isMuted(now) ?? false;
    final location = store.locationOf(userId);
    final canFind = location?.location.point != null;
    final photos = photosWith(store, userId);
    final dim = text.bodyMedium?.copyWith(color: AppColors.textSecondary);

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            ScreenHeader(
              title: 'Profile',
              actions: [
                IconButton(
                  tooltip: 'Rename',
                  onPressed: () => _rename(context, store, peer),
                  constraints: const BoxConstraints.tightFor(
                    width: AppSizes.minTapTarget,
                    height: AppSizes.minTapTarget,
                  ),
                  icon: Icon(
                    AppIcons.edit,
                    size: AppSizes.icon,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: AppSizes.gapLarge),
                children: [
                  if (peer.keyChangedFrom != null)
                    KeyChangeBanner(
                      title: 'New key for "${peer.nickname}"',
                      body: keyChangeExplanation(peer, oldContact),
                      actions: [
                        TextButton(
                          onPressed: () => store.dismissKeyWarning(userId),
                          child: const Text('Dismiss'),
                        ),
                        TextButton(
                          onPressed: () => compareFingerprints(context, peer),
                          child: const Text('Verify'),
                        ),
                      ],
                    ),
                  if (replacement != null)
                    KeyChangeBanner(
                      title: 'A new key uses this name',
                      body:
                          'Someone calling themselves "${replacement.nickname}" '
                          'announced a different key. Messages here still go '
                          'to the old key.',
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).push(
                            slideRoute<void>(
                              ContactScreen(userId: replacement.userId),
                            ),
                          ),
                          child: const Text('See new key'),
                        ),
                      ],
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSizes.pagePadding,
                      AppSizes.gap,
                      AppSizes.pagePadding,
                      0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: PersonAvatar(
                            userId: userId,
                            size: AppSizes.avatarProfile,
                          ),
                        ),
                        const SizedBox(height: AppSizes.gap),
                        Center(
                          child: PersonName(
                            name: peer.displayName,
                            verified: peer.verified,
                            style: text.headlineSmall,
                          ),
                        ),
                        if (peer.alias != null)
                          Text(
                            'Goes by ${peer.nickname}',
                            textAlign: TextAlign.center,
                            style: dim,
                          ),
                        const SizedBox(height: AppSizes.gap),
                        if (peer.bio.isNotEmpty)
                          Text(
                            peer.bio,
                            textAlign: TextAlign.center,
                            style: text.bodyLarge,
                          )
                        else if (peer.profileCode == null)
                          Text(
                            'Scan their QR code to get their picture and bio.',
                            textAlign: TextAlign.center,
                            style: dim,
                          )
                        else if (peer.profileVersion == 0)
                          Text(
                            'Their picture and bio arrive when your boards '
                            'hear each other.',
                            textAlign: TextAlign.center,
                            style: dim,
                          ),
                        const SizedBox(height: AppSizes.gapLarge),
                        Row(
                          children: [
                            _button(
                              context,
                              AppIcons.chats(),
                              'Message',
                              peer.blocked
                                  ? null
                                  : () => Navigator.of(context).push(
                                      slideRoute<void>(
                                        ThreadScreen(
                                          conversationId: service.openDirect(
                                            peer,
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                            _button(
                              context,
                              isMuted ? AppIcons.notification : AppIcons.mute,
                              isMuted ? 'Unmute' : 'Mute',
                              () => toggleMute(
                                context,
                                store.ensureDirect(peer),
                              ),
                            ),
                            _button(
                              context,
                              AppIcons.compass,
                              'Find',
                              canFind ? () => openFind(context, userId) : null,
                            ),
                            _button(
                              context,
                              AppIcons.block,
                              peer.blocked ? 'Unblock' : 'Block',
                              () => _toggleBlock(context, store, peer),
                              color: AppColors.error,
                            ),
                          ],
                        ),
                        if (peer.blocked) ...[
                          const SizedBox(height: AppSizes.gap),
                          Text(
                            'You see nothing from them except an SOS. They '
                            "can't tell.",
                            style: dim,
                          ),
                        ],
                        const SizedBox(height: AppSizes.gapLarge + 8),
                        Text(
                          photos.isEmpty ? 'You two' : 'Photos you shared',
                          style: text.titleMedium,
                        ),
                        const SizedBox(height: AppSizes.gap),
                        PhotoCollage(userId: userId, photos: photos),
                        const SizedBox(height: AppSizes.gapLarge + 8),
                        Text('Security', style: text.titleMedium),
                        const SizedBox(height: 4),
                        Text(
                          peer.verified ? 'Verified in person' : 'Not verified',
                          style: text.bodyLarge,
                        ),
                        Text(
                          peer.verified
                              ? 'You checked this key in person.'
                              : 'Meet up and scan their code (or compare '
                                    'fingerprints) to be sure this key is '
                                    'really theirs.',
                          style: dim,
                        ),
                        const SizedBox(height: AppSizes.gap),
                        if (!peer.verified || peer.profileCode == null)
                          OutlinedButton.icon(
                            onPressed: () => Navigator.of(context).push(
                              slideRoute<void>(
                                ScanScreen(expectUserId: userId),
                              ),
                            ),
                            icon: Icon(AppIcons.scan, size: AppSizes.icon),
                            label: const Text('Scan their code'),
                          ),
                        if (!peer.verified)
                          TextButton(
                            onPressed: () => compareFingerprints(context, peer),
                            child: const Text('Compare fingerprints instead'),
                          )
                        else
                          TextButton(
                            onPressed: () {
                              AppHaptics.selection();
                              store.setVerified(userId, false);
                            },
                            child: const Text('Remove verification'),
                          ),
                        const SizedBox(height: AppSizes.gap),
                        Text(
                          'Fingerprint',
                          style: text.labelLarge?.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: AppSizes.gap),
                        FingerprintText(publicKey: peer.publicKey),
                        const SizedBox(height: AppSizes.gapLarge),
                        Text(
                          'Board ${hex4(peer.nodeId)} · heard '
                          '${formatAgo(now.difference(peer.lastSeen))} ago'
                          '${peer.rssi == null ? '' : ' · ${peer.rssi} dBm'}',
                          style: dim,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Widget _button(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback? onTap, {
    Color? color,
  }) {
    final on = onTap != null;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Material(
          color: AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(AppSizes.radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Opacity(
              opacity: on ? 1 : 0.4,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  children: [
                    Icon(
                      icon,
                      size: AppSizes.icon,
                      color: color ?? AppColors.accent,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Plain-language explanation of a key change (shared with the DM thread).
String keyChangeExplanation(Peer peer, Peer? old) {
  final sameName =
      old != null && old.nickname.toLowerCase() == peer.nickname.toLowerCase();
  final what = old == null
      ? 'someone you know'
      : sameName
      ? 'your contact "${old.nickname}"'
      : 'the board ${hex4(old.nodeId)} that "${old.nickname}" used';
  return 'This key is different from the one $what had. That happens if they '
      'reinstalled the app, but it could also be someone pretending. '
      'Verify in person before trusting it.';
}

/// In-person check without a camera: read the 16 groups to each other.
Future<void> compareFingerprints(BuildContext context, Peer peer) async {
  final store = context.read<ChatStore>();
  final mine = context.read<KeyRing>().identity.publicKey;
  final text = Theme.of(context).textTheme;
  final match = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      backgroundColor: AppColors.surfaceRaised,
      title: Text('Compare with ${peer.nickname}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Ask ${peer.nickname} to open My code on the People tab. '
              'Their fingerprint must match this, group for group:',
              style: text.bodyMedium,
            ),
            const SizedBox(height: AppSizes.gapLarge),
            FingerprintText(publicKey: peer.publicKey, color: AppColors.accent),
            const SizedBox(height: AppSizes.gapLarge),
            Text(
              'And yours should appear on their screen as:',
              style: text.bodyMedium,
            ),
            const SizedBox(height: AppSizes.gap),
            FingerprintText(publicKey: mine),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(d).pop(false),
          child: const Text("Doesn't match"),
        ),
        TextButton(
          onPressed: () => Navigator.of(d).pop(true),
          child: const Text('They match'),
        ),
      ],
    ),
  );
  if (match == true) {
    AppHaptics.delivered();
    store.setVerified(peer.userId, true);
  }
}
