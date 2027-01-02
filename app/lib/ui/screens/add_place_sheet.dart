import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_service.dart';
import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../geo/geo.dart';
import '../../link/node_link.dart';
import '../../protocol/payloads.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/composer.dart' show Utf8LengthLimitingFormatter;
import '../widgets/glass.dart';

/// Shown after a change that hasn't left the phone.
const placeWaits =
    "Saved on your phone. The others get it when you're connected.";

/// Marks [point] on the map for a group: what it is, and maybe a name.
Future<void> showAddPlaceSheet(BuildContext context, GeoPoint point) async {
  final messenger = ScaffoldMessenger.of(context);
  AppHaptics.selection();
  if (context.read<ChatService>().placeGroups.isEmpty) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Join or create a room first (Chats, New message). Everyone in it '
          'sees the places you mark.',
        ),
      ),
    );
    return;
  }
  final sent = await showGlassSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _AddPlaceSheet(point),
  );
  if (sent == false) {
    messenger.showSnackBar(const SnackBar(content: Text(placeWaits)));
  }
}

class _AddPlaceSheet extends StatefulWidget {
  const _AddPlaceSheet(this.point);
  final GeoPoint point;

  @override
  State<_AddPlaceSheet> createState() => _AddPlaceSheetState();
}

class _AddPlaceSheetState extends State<_AddPlaceSheet> {
  final _name = TextEditingController();
  late final List<Conversation> _groups;
  late Conversation _group;
  PlaceType? _type;

  /// Meet-ups: when, or null for "now".
  DateTime? _when;
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _groups = context.read<ChatService>().placeGroups;
    // The group you talk in most is likely the one you mean.
    _group = context.read<ChatStore>().activeConversations.firstWhere(
      _groups.contains,
      orElse: () => _groups.first,
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _ready =>
      _type != null &&
      !_sending &&
      (_type != PlaceType.other || _name.text.trim().isNotEmpty);

  /// The next time the clock says [t].
  DateTime _next(TimeOfDay t) {
    final now = context.read<NodeLink>().now();
    final today = DateTime(now.year, now.month, now.day, t.hour, t.minute);
    return today.isAfter(now)
        ? today
        : DateTime(now.year, now.month, now.day + 1, t.hour, t.minute);
  }

  Future<void> _pickTime() async {
    AppHaptics.selection();
    final now = context.read<NodeLink>().now();
    final t = await showTimePicker(
      context: context,
      initialTime:
          TimeOfDay.fromDateTime(
            _when ?? DateTime(now.year, now.month, now.day, now.hour + 1),
          ),
      helpText: 'Meet at',
      // The other modes have a Material icon.
      initialEntryMode: TimePickerEntryMode.dialOnly,
    );
    if (t == null || !mounted) return;
    setState(() {
      _when = _next(t);
      _error = null;
    });
  }

  Future<void> _mark() async {
    final when = _type == PlaceType.meetUp ? _when : null;
    if (when != null && !when.isAfter(context.read<NodeLink>().now())) {
      setState(() => _error = 'That time has passed. Pick another one.');
      return;
    }
    setState(() => _sending = true);
    AppHaptics.send();
    final r = await context.read<ChatService>().markPlace(
      _group.id,
      widget.point,
      _type!,
      name: _name.text,
      meetAt: when,
    );
    if (!mounted) return;
    if (r.error == null) {
      Navigator.of(context).pop(r.sent);
    } else {
      setState(() {
        _error = r.error;
        _sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: AppSizes.pagePadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Mark this spot', style: text.titleLarge),
              const SizedBox(height: 4),
              Text(
                'Everyone in ${_group.title} sees it until somebody removes it.',
                style: text.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              if (_groups.length > 1) ...[
                const SizedBox(height: AppSizes.gap),
                Wrap(
                  spacing: AppSizes.gap,
                  children: [
                    for (final g in _groups)
                      ChoiceChip(
                        label: Text(g.title),
                        selected: g.id == _group.id,
                        onSelected: (_) {
                          AppHaptics.selection();
                          setState(() {
                            _group = g;
                            _error = null;
                          });
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: AppSizes.gapLarge),
              Wrap(
                spacing: AppSizes.gap,
                children: [
                  // "Something else" comes last.
                  for (final t in [
                    ...PlaceType.values.skip(1),
                    PlaceType.other,
                  ])
                    ChoiceChip(
                      avatar: Icon(
                        AppIcons.place(t),
                        size: AppSizes.iconDense,
                        color: AppColors.textPrimary,
                      ),
                      showCheckmark: false,
                      label: Text(t.label),
                      selected: t == _type,
                      onSelected: (_) {
                        AppHaptics.selection();
                        setState(() {
                          _type = t;
                          _error = null;
                        });
                      },
                    ),
                ],
              ),
              if (_type == PlaceType.meetUp)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(AppIcons.timer, size: AppSizes.icon),
                  title: Text(
                    _when == null
                        ? 'Meet now'
                        : 'Meet at '
                              '${dayAndClock(_when!, context.read<NodeLink>().now())}',
                  ),
                  subtitle: Text(
                    _when == null
                        ? 'Tap to pick a time. The group gets a notification.'
                        : 'The group gets a notification, and a reminder 10 '
                              'minutes before.',
                  ),
                  onTap: _sending ? null : _pickTime,
                  trailing: _when == null
                      ? null
                      : IconButton(
                          tooltip: 'No time',
                          onPressed: () => setState(() => _when = null),
                          icon: Icon(AppIcons.close, size: AppSizes.icon),
                        ),
                ),
              const SizedBox(height: AppSizes.gap),
              TextField(
                controller: _name,
                inputFormatters: [
                  Utf8LengthLimitingFormatter(maxPlaceNameBytes),
                ],
                decoration: InputDecoration(
                  labelText: _type == PlaceType.other
                      ? 'What is it?'
                      : 'Name (optional)',
                  hintText: 'Shortest line, by stage B',
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSizes.gap),
                Text(
                  _error!,
                  style: text.bodyMedium?.copyWith(color: AppColors.error),
                ),
              ],
              const SizedBox(height: AppSizes.gapLarge),
              FilledButton(
                onPressed: _ready ? _mark : null,
                child: const Text('Mark it'),
              ),
              const SizedBox(height: AppSizes.gapLarge),
            ],
          ),
        ),
      ),
    );
  }
}
