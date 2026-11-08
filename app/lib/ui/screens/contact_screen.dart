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
import '../widgets/screen_header.dart';
import '../widgets/verified_badge.dart';
import 'scan_screen.dart';
import 'thread_screen.dart';

/// One person: fingerprint, verification, key-change warning, message button.
class ContactScreen extends StatelessWidget {
  const ContactScreen({super.key, required this.userId});
  final int userId;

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

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            ScreenHeader(
              title: peer.nickname,
              titleWidget: PersonName(
                name: peer.nickname,
                verified: peer.verified,
                style: text.titleLarge,
              ),
              subtitle: peer.verified ? 'Verified in person' : 'Not verified',
            ),
            const Divider(),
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
                      AppSizes.gapLarge,
                      AppSizes.pagePadding,
                      0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FilledButton.icon(
                          onPressed: () => Navigator.of(context).push(
                            slideRoute<void>(
                              ThreadScreen(
                                conversationId: service.openDirect(peer),
                              ),
                            ),
                          ),
                          icon: Icon(AppIcons.chats(), size: AppSizes.icon),
                          label: const Text('Message'),
                        ),
                        const SizedBox(height: AppSizes.gapLarge + 8),
                        Text(
                          'Fingerprint',
                          style: text.labelLarge?.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: AppSizes.gap),
                        FingerprintText(publicKey: peer.publicKey),
                        const SizedBox(height: AppSizes.gap),
                        Text(
                          peer.verified
                              ? 'You checked this key in person.'
                              : 'Meet up and scan their code (or compare '
                                    'fingerprints) to be sure this key is '
                                    'really theirs.',
                          style: text.bodyMedium?.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: AppSizes.gapLarge),
                        if (!peer.verified) ...[
                          OutlinedButton.icon(
                            onPressed: () => Navigator.of(context).push(
                              slideRoute<void>(
                                ScanScreen(expectUserId: userId),
                              ),
                            ),
                            icon: Icon(AppIcons.scan, size: AppSizes.icon),
                            label: const Text('Scan their code'),
                          ),
                          const SizedBox(height: AppSizes.gap),
                          TextButton(
                            onPressed: () => compareFingerprints(context, peer),
                            child: const Text('Compare fingerprints instead'),
                          ),
                        ] else
                          TextButton(
                            onPressed: () {
                              AppHaptics.selection();
                              store.setVerified(userId, false);
                            },
                            child: const Text('Remove verification'),
                          ),
                        const SizedBox(height: AppSizes.gapLarge),
                        Text(
                          'Board ${hex4(peer.nodeId)} · heard '
                          '${formatAgo(link.now().difference(peer.lastSeen))} ago'
                          '${peer.rssi == null ? '' : ' · ${peer.rssi} dBm'}',
                          style: text.bodyMedium?.copyWith(
                            color: AppColors.textSecondary,
                          ),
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
