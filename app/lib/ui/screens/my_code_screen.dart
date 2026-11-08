import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../crypto/key_ring.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../routes.dart';
import '../widgets/fingerprint_text.dart';
import '../widgets/screen_header.dart';
import 'scan_screen.dart';

/// Your verification QR code (PROTOCOL.md §5.7) and full fingerprint.
class MyCodeScreen extends StatelessWidget {
  const MyCodeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final service = context.read<ChatService>();
    final me = context.watch<ChatStore>().me;
    final identity = context.read<KeyRing>().identity;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'My code'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                children: [
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(AppSizes.gapLarge),
                      decoration: BoxDecoration(
                        color: AppColors.qrBackground,
                        borderRadius: BorderRadius.circular(AppSizes.radius),
                      ),
                      child: Semantics(
                        label: 'Your verification QR code',
                        image: true,
                        child: QrImageView(
                          data: service.myVerifyCode,
                          size: 232,
                          padding: EdgeInsets.zero,
                          backgroundColor: AppColors.qrBackground,
                          eyeStyle: const QrEyeStyle(
                            eyeShape: QrEyeShape.square,
                            color: AppColors.qrModules,
                          ),
                          dataModuleStyle: const QrDataModuleStyle(
                            dataModuleShape: QrDataModuleShape.square,
                            color: AppColors.qrModules,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  Text(
                    me.nickname,
                    textAlign: TextAlign.center,
                    style: text.titleLarge,
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Text(
                    'Let a friend scan this when you meet. Then they know '
                    'messages from you really come from your phone.',
                    textAlign: TextAlign.center,
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gapLarge + AppSizes.gap),
                  Text(
                    'Your fingerprint',
                    style: text.labelLarge?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  FingerprintText(publicKey: identity.publicKey),
                  const SizedBox(height: AppSizes.gapLarge + AppSizes.gap),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context)
                        .pushReplacement(slideRoute<void>(const ScanScreen())),
                    icon: Icon(AppIcons.scan, size: AppSizes.icon),
                    label: const Text("Scan someone's code"),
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
