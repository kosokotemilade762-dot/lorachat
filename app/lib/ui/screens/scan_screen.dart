import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../crypto/verify_code.dart';
import '../../demo/fake_node_link.dart';
import '../../link/node_link.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/empty_state.dart';
import '../widgets/mascot_view.dart';
import '../widgets/screen_header.dart';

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

  /// Owned here (not by the MobileScanner widget) so leaving the screen
  /// while the camera is still starting can't use a disposed controller.
  MobileScannerController? _camera;

  @override
  void initState() {
    super.initState();
    if (ScanScreen.useCamera) {
      _camera = MobileScannerController(
        autoStart: false,
        formats: const [BarcodeFormat.qrCode],
      );
      _startCamera();
    }
  }

  Future<void> _startCamera() async {
    try {
      await _camera?.start();
    } catch (e) {
      // No camera / permission denied: MobileScanner shows its errorBuilder.
      debugPrint('ScanScreen: camera did not start: $e');
    }
  }

  @override
  void dispose() {
    final camera = _camera;
    _camera = null;
    camera?.dispose().catchError((Object e) {
      debugPrint('ScanScreen: camera dispose: $e');
    });
    super.dispose();
  }

  void _handle(String code) {
    // The camera reports the same code ~10x/s. Ignore repeats for a few
    // seconds, then allow a retry (e.g. after their name has shown up).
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
    final store = context.read<ChatStore>();
    final outcome = service.verifyScanned(
      code,
      expectUserId: widget.expectUserId,
    );
    final expected = widget.expectUserId == null
        ? null
        : store.peer(widget.expectUserId!)?.nickname;
    switch (outcome) {
      case VerifyOutcome.verified:
        AppHaptics.delivered();
        final pub = VerifyCode.decode(code)!;
        final name = store.peers
            .firstWhere((p) => listEquals(p.publicKey, pub))
            .nickname;
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop(true);
        messenger.showSnackBar(SnackBar(content: Text('$name is verified')));
        return;
      case VerifyOutcome.mismatch:
        AppHaptics.failed();
        _show(
          "This isn't ${expected ?? 'their'} code. Either you scanned someone "
          "else, or the key you know for ${expected ?? 'them'} isn't theirs. "
          "Don't trust it yet.",
        );
      case VerifyOutcome.savedForLater:
        AppHaptics.delivered();
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop(true);
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              "Code saved. They'll show as verified as soon as your board "
              'hears them.',
            ),
          ),
        );
        return;
      case VerifyOutcome.yourOwn:
        _show("That's your own code.");
      case VerifyOutcome.notACode:
        _show("That QR code isn't a LoRaChat code.");
    }
  }

  void _show(String problem) => setState(() => _problem = problem);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final link = context.watch<NodeLink>();
    final demo = link is FakeNodeLink ? link : null;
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
                            : MobileScanner(
                                controller: _camera,
                                onDetect: (capture) {
                                  for (final b in capture.barcodes) {
                                    final v = b.rawValue;
                                    if (v != null) _handle(v);
                                  }
                                },
                                errorBuilder: (context, error) => const Center(
                                  child: EmptyState(
                                    compact: true,
                                    illustration: MascotView(
                                      pose: MascotPose.lost,
                                      size: 96,
                                    ),
                                    title:
                                        'Camera unavailable. Allow camera access '
                                        'for LoRaChat in Android settings.',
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
                          _handle(VerifyCode.encode(p.publicKey));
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
