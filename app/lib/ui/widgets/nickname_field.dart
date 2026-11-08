import 'package:flutter/material.dart';

import '../../protocol/payloads.dart';
import 'composer.dart';

/// Nickname input: 1–16 UTF-8 bytes (it travels in every ANNOUNCE).
class NicknameField extends StatelessWidget {
  const NicknameField({
    super.key,
    required this.controller,
    this.onSubmitted,
    this.autofocus = false,
  });
  final TextEditingController controller;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    autofocus: autofocus,
    textCapitalization: TextCapitalization.words,
    textInputAction: TextInputAction.done,
    onSubmitted: onSubmitted,
    style: Theme.of(context).textTheme.titleMedium,
    inputFormatters: [Utf8LengthLimitingFormatter(maxNicknameBytes)],
    decoration: const InputDecoration(hintText: 'Nickname'),
  );
}
