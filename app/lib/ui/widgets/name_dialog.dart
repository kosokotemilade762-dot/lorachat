import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/app_colors.dart';
import 'composer.dart' show Utf8LengthLimitingFormatter;

/// Asks for one short name (a folder, a nickname). Returns null if cancelled.
Future<String?> askName(
  BuildContext context, {
  required String title,
  required String hint,
  String initial = '',
  String action = 'Save',
  int maxLength = 24,
  bool allowEmpty = false,
  int? maxBytes,
  String? helper,
}) => showDialog<String>(
  context: context,
  builder: (_) => _NameDialog(
    title: title,
    hint: hint,
    initial: initial,
    action: action,
    maxLength: maxLength,
    allowEmpty: allowEmpty,
    maxBytes: maxBytes,
    helper: helper,
  ),
);

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.hint,
    required this.initial,
    required this.action,
    required this.maxLength,
    required this.allowEmpty,
    this.maxBytes,
    this.helper,
  });
  final String title;
  final String hint;
  final String initial;
  final String action;
  final int maxLength;
  final bool allowEmpty;

  /// For names that go into a packet: at most this many bytes of UTF-8.
  final int? maxBytes;
  final String? helper;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final v = _name.text.trim();
    if (v.isEmpty && !widget.allowEmpty) return;
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: AppColors.surfaceRaised,
    title: Text(widget.title),
    content: TextField(
      controller: _name,
      autofocus: true,
      textCapitalization: TextCapitalization.words,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => _done(),
      inputFormatters: [
        LengthLimitingTextInputFormatter(widget.maxLength),
        if (widget.maxBytes case final max?) Utf8LengthLimitingFormatter(max),
      ],
      decoration: InputDecoration(
        hintText: widget.hint,
        helperText: widget.helper,
        helperMaxLines: 3,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      TextButton(onPressed: _done, child: Text(widget.action)),
    ],
  );
}

/// A yes/no question. [danger] makes the yes button red.
Future<bool> askYesNo(
  BuildContext context, {
  required String title,
  required String body,
  required String yes,
  String no = 'Cancel',
  bool danger = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppColors.surfaceRaised,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(d).pop(false),
            child: Text(no),
          ),
          TextButton(
            onPressed: () => Navigator.of(d).pop(true),
            child: Text(
              yes,
              style: danger ? TextStyle(color: AppColors.error) : null,
            ),
          ),
        ],
      ),
    ) ??
    false;
