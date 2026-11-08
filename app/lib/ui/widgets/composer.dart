import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../protocol/payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';

/// Rejects edits that would exceed [maxBytes] UTF-8 bytes (LoRa packet budget).
class Utf8LengthLimitingFormatter extends TextInputFormatter {
  Utf8LengthLimitingFormatter(this.maxBytes);
  final int maxBytes;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => utf8.encode(newValue.text).length > maxBytes ? oldValue : newValue;
}

/// Text field + send button. Shows a byte counter near the 140-byte limit.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.enabled, required this.onSend});
  final bool enabled;

  /// Returns true if the text was accepted (the field is then cleared).
  final Future<bool> Function(String text) onSend;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _controller = TextEditingController();
  int _bytes = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final n = utf8.encode(_controller.text).length;
      if (n != _bytes) setState(() => _bytes = n);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || !widget.enabled) return;
    AppHaptics.send();
    if (await widget.onSend(text)) _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final canSend = widget.enabled && _bytes > 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.outline)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                enabled: widget.enabled,
                minLines: 1,
                maxLines: 4,
                style: text.bodyLarge,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                inputFormatters: [Utf8LengthLimitingFormatter(maxTextBytes)],
                decoration: InputDecoration(
                  hintText: widget.enabled
                      ? 'Message'
                      : 'Connect a board to send',
                  counterText: '',
                  suffixText: _bytes > maxTextBytes - 40
                      ? '$_bytes/$maxTextBytes'
                      : null,
                  suffixStyle: text.labelMedium?.copyWith(
                    color: _bytes >= maxTextBytes
                        ? AppColors.warning
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSizes.gap),
            AnimatedOpacity(
              opacity: canSend ? 1 : 0.4,
              duration: AppMotion.fast,
              child: Semantics(
                button: true,
                label: 'Send',
                child: Material(
                  color: AppColors.accent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: canSend ? _send : null,
                    child: SizedBox.square(
                      dimension: AppSizes.minTapTarget + 4,
                      child: Icon(
                        AppIcons.send,
                        size: AppSizes.icon,
                        color: AppColors.textOnAccent,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
