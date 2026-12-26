import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../widgets/replace_room.dart';
import '../routes.dart';
import 'scan_screen.dart';
import 'thread_screen.dart';

/// Join or create a room (they're the same: name + password -> key).
Future<void> showJoinRoomSheet(BuildContext context) =>
    showGlassSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _JoinRoomSheet(),
    );

class _JoinRoomSheet extends StatefulWidget {
  const _JoinRoomSheet();

  @override
  State<_JoinRoomSheet> createState() => _JoinRoomSheetState();
}

class _JoinRoomSheetState extends State<_JoinRoomSheet> {
  final _name = TextEditingController();
  final _password = TextEditingController();
  bool _working = false;
  bool _showPassword = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() => _error = null));
    _password.addListener(() => setState(() {}));
  }

  /// Guesses can be tried on a recording, with no limit (PROTOCOL.md §5.2).
  bool get _weak => _password.text.isNotEmpty && _password.text.length < 12;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    setState(() {
      _working = true;
      _error = null;
    });
    final service = context.read<ChatService>();
    final nav = Navigator.of(context);
    String? id, error;
    try {
      final old = await service.replacedByTyped(_name.text, _password.text);
      if (!mounted) return;
      if (old != null && !await askReplaceRoom(context, service, old)) {
        if (mounted) setState(() => _working = false);
        return;
      }
      (id, error) = await service.joinRoom(_name.text, _password.text);
    } catch (_) {
      error = "Couldn't save the room's key on this phone. Try again.";
    }
    if (!mounted) return;
    if (error != null) {
      AppHaptics.failed();
      setState(() {
        _working = false;
        _error = error;
      });
      return;
    }
    AppHaptics.selection();
    nav.pop();
    nav.push(
      slideRoute<void>(ThreadScreen(conversationId: id!)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        AppSizes.pagePadding,
        0,
        AppSizes.pagePadding,
        AppSizes.pagePadding + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Join or create a room', style: text.titleLarge),
          const SizedBox(height: AppSizes.gap),
          OutlinedButton.icon(
            onPressed: _working
                ? null
                : () {
                    final nav = Navigator.of(context);
                    nav.pop();
                    nav.push(slideRoute<void>(const ScanScreen()));
                  },
            icon: Icon(AppIcons.scan, size: AppSizes.icon),
            label: const Text('Scan invite'),
          ),
          const SizedBox(height: AppSizes.gap),
          Text(
            'or type the name and password:',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 4),
          Text(
            'Everyone who uses the same name and password ends up in the same room.',
            style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSizes.gapLarge),
          TextField(
            controller: _name,
            enabled: !_working,
            autofocus: true,
            style: text.titleMedium,
            decoration: InputDecoration(
              hintText: 'Room name, like crew',
              prefixIcon: Icon(AppIcons.room, size: AppSizes.icon),
              errorText: _error,
              errorMaxLines: 2,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            enabled: !_working,
            obscureText: !_showPassword,
            style: text.titleMedium,
            onSubmitted: (_) => _join(),
            decoration: InputDecoration(
              hintText: 'Password (empty = public room)',
              helperText: _weak
                  ? 'Easy to guess for someone who records the radio. A few '
                        'random words are safer.'
                  : null,
              helperMaxLines: 3,
              prefixIcon: Icon(AppIcons.lock, size: AppSizes.icon),
              suffixIcon: IconButton(
                tooltip: _showPassword ? 'Hide password' : 'Show password',
                onPressed: () => setState(() => _showPassword = !_showPassword),
                icon: Icon(
                  _showPassword ? AppIcons.hide : AppIcons.show,
                  size: AppSizes.icon,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSizes.gapLarge),
          FilledButton(
            onPressed: _working || _name.text.trim().isEmpty ? null : _join,
            child: _working
                ? SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: AppColors.textOnAccent,
                    ),
                  )
                : const Text('Join room'),
          ),
          if (_working) ...[
            const SizedBox(height: AppSizes.gap),
            Text(
              'Turning the password into a key… (about a second)',
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}
