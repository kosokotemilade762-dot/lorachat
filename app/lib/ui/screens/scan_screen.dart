import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/room_invite.dart';
import '../../crypto/identity.dart' show fingerprintTextOf;
import '../../crypto/user_id.dart';
import '../../crypto/verify_code.dart';
import '../../link/switchable_node_link.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/name_dialog.dart';
import '../widgets/qr_camera_view.dart';
import '../widgets/replace_room.dart';
import '../widgets/screen_header.dart';
import '../routes.dart';
import 'my_code_screen.dart';
import 'thread_screen.dart';

/// Scans a friend's verification QR code. With [expectUserId] the code must
/// belong to that contact (opened from their contact screen).
class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key, this.expectUserId});
  final int? expectUserId;

  /// False in the web preview (and in widget tests, which have no camera plugin).
  static bool useCamera = !kIsWeb;

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  String? _problem;
  String? _lastCode;
  DateTime? _lastCodeAt;
  bool _asking = false;

  void _handle(String code) {
    if (_asking) return; // one answer per code: the camera keeps reporting it
    // The camera reports the same code ~10x/s. Ignore repeats for a few
    // seconds, then allow a retry.
    final now = DateTime.now();
    final last = _lastCodeAt;
    if (code == _lastCode &&
        last != null &&
        now.difference(last) < VerifyCode.repeatScanAfter) {
      return;
    }
    _lastCode = code;
    _lastCodeAt = now;
    final service = context.read<ChatService>();
    final invite = RoomInvite.decode(code);
    if (invite != null && widget.expectUserId == null) {
      _joinInvite(service, invite);
      return;
    }
    _verify(code);
  }

  void _verify(String code, {bool replaceSignKey = false}) {
    final store = context.read<ChatStore>();
    final outcome = context.read<ChatService>().verifyScanned(
      code,
      expectUserId: widget.expectUserId,
      replaceSignKey: replaceSignKey,
    );
    final expected = widget.expectUserId == null
        ? null
        : store.peer(widget.expectUserId!)?.nickname;
    switch (outcome) {
      case VerifyOutcome.verified:
        _done('${_nameIn(store, code)} is verified. Now let them scan yours.');
      case VerifyOutcome.alreadyContact:
        _done('${_nameIn(store, code)} is already in your contacts.');
      case VerifyOutcome.mismatch:
        AppHaptics.failed();
        _show(
          "This isn't ${expected ?? 'their'} code. Either you scanned someone "
          "else, or the key you know for ${expected ?? 'them'} isn't theirs. "
          "Don't trust it yet.",
        );
      case VerifyOutcome.otherSignKey:
        _askSignKey(store, code);
      case VerifyOutcome.savedForLater:
        _done("Code saved. They'll show as verified as soon as $_hearer.");
      case VerifyOutcome.alreadySaved:
        _done(
          "You already scanned this code. They'll show up in People as soon "
          'as $_hearer.',
        );
      case VerifyOutcome.yourOwn:
        _show("That's your own code.");
      case VerifyOutcome.notACode:
        _show("That QR code isn't a LoRaChat code.");
    }
  }

  /// Anybody can put a friend's key in a code with a signature key of their
  /// own, so only the user can say whose screen this one was on.
  Future<void> _askSignKey(ChatStore store, String code) async {
    final read = VerifyCode.read(code)!;
    final uid = userIdFromPublicKey(read.publicKey);
    final peer = store.peer(uid);
    final known = (peer?.signKey ?? store.preSignKey(uid))!;
    final who = peer?.displayName ?? 'this person';
    AppHaptics.failed();
    _asking = true;
    final yes = await askYesNo(
      context,
      title: "Is this $who's own phone?",
      body:
          'This code has another signature key than the one you know for $who.\n'
          '\nKnown: ${fingerprintTextOf(known, groups: 4)}'
          '\nThis code: ${fingerprintTextOf(read.signKey!, groups: 4)}\n\n'
          "Only use it if you are scanning it from $who's own screen right "
          'now. A picture or a print of a code can be a fake, and then a '
          'stranger could send an SOS in their name.',
      yes: 'Use this code',
      no: 'Keep the old one',
      danger: true,
    );
    _asking = false;
    if (yes && mounted) _verify(code, replaceSignKey: true);
  }

  static String _nameIn(ChatStore store, String code) {
    final pub = VerifyCode.decode(code)!;
    return store.peers
        .firstWhere((p) => listEquals(p.publicKey, pub))
        .displayName;
  }

  String get _hearer => context.read<NodeLink>().isPhones
      ? 'your phone finds theirs'
      : 'your board hears them';

  /// Closes the scanner and says what happened.
  void _done(String message) {
    AppHaptics.delivered();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context)..pop(true);
    messenger.showSnackBar(_scanned(nav, message));
  }

  /// Both people have to scan: it offers your code for them.
  static SnackBar _scanned(NavigatorState nav, String message) => SnackBar(
    content: Text(message),
    persist: false,
    action: SnackBarAction(
      label: 'Show my code',
      onPressed: () => nav.push(slideRoute<void>(const MyCodeScreen())),
    ),
  );

  /// A room invite (PROTOCOL.md §5.12): join and open the room.
  Future<void> _joinInvite(ChatService service, RoomInvite invite) async {
    final nav = Navigator.of(context);
    final old = service.replacedBy(invite.name, invite.key);
    if (old != null) {
      _asking = true;
      final yes = await askReplaceRoom(context, service, old);
      _asking = false;
      if (!yes || !mounted) return;
    }
    final id = await service.joinInvite(invite);
    if (!mounted) return;
    AppHaptics.delivered();
    nav.pushReplacement(
      slideRoute<void>(ThreadScreen(conversationId: id)),
    );
  }

  void _show(String problem) => setState(() => _problem = problem);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final link = context.watch<NodeLink>();
    final demo = demoLinkOf(link);
    final store = context.watch<ChatStore>();

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(
              title: 'Scan code',
              subtitle: 'Point at the QR code on their phone',
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSizes.radius),
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: ColoredBox(
                        color: AppColors.surface,
                        child: !ScanScreen.useCamera
                            ? const Center(
                                child: EmptyState(
                                  compact: true,
                                  illustration: MascotView(
                                    pose: MascotPose.searching,
                                    size: 96,
                                  ),
                                  title: 'The camera scanner works in the phone app',
                                ),
                              )
                            : QrCameraView(
                                onCode: _handle,
                                error: const Center(
                                  child: EmptyState(
                                    compact: true,
                                    illustration: MascotView(
                                      pose: MascotPose.lost,
                                      size: 96,
                                    ),
                                    title:
                                        'Camera unavailable. Allow camera access '
                                        'for LoRaChat in your phone settings.',
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ),
                  if (_problem != null) ...[
                    const SizedBox(height: AppSizes.gapLarge),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          AppIcons.warning,
                          size: AppSizes.icon,
                          color: AppColors.warning,
                        ),
                        const SizedBox(width: AppSizes.gap),
                        Expanded(
                          child: Text(
                            _problem!,
                            style: text.bodyLarge?.copyWith(
                              color: AppColors.warning,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (demo != null) ...[
                    const SizedBox(height: AppSizes.gapLarge),
                    Text(
                      'Demo: pretend to scan',
                      style: text.labelLarge?.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    for (final p in demo.world.inRangePeers)
                      ListTile(
                        minTileHeight: 56,
                        leading: Icon(AppIcons.qrCode, size: AppSizes.icon),
                        title: Text("${p.nickname}'s code"),
                        subtitle: store.peer(p.userId) == null
                            ? Text(
                                'Not heard yet',
                                style: text.bodyMedium?.copyWith(
                                  color: AppColors.textSecondary,
                                ),
                              )
                            : null,
                        onTap: () {
                          _lastCode = null; // demo taps may repeat on purpose
                          _handle(
                            VerifyCode.encode(
                              p.publicKey,
                              profileCode: p.profileCode,
                            ),
                          );
                        },
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
