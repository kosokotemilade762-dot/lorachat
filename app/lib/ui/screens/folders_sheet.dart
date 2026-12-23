import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../widgets/glass.dart';
import '../widgets/name_dialog.dart';

/// Add, rename, reorder and delete folders (DECISIONS #89). With
/// [conversationId], each folder also gets a tick for that chat.
Future<void> showFoldersSheet(BuildContext context, {String? conversationId}) =>
    showGlassSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _FoldersSheet(conversationId: conversationId),
    );

class _FoldersSheet extends StatelessWidget {
  const _FoldersSheet({this.conversationId});
  final String? conversationId;

  Future<void> _add(BuildContext context, ChatStore store) async {
    final name = await askName(
      context,
      title: 'New folder',
      hint: 'Festival',
      action: 'Add',
      maxLength: ChatFolder.maxNameLength,
    );
    if (name == null) return;
    AppHaptics.selection();
    final f = store.addFolder(name);
    final id = conversationId;
    if (id != null) store.setInFolder(f.id, id, true);
  }

  Future<void> _edit(
    BuildContext context,
    ChatStore store,
    ChatFolder f,
  ) async {
    final name = await askName(
      context,
      title: 'Rename folder',
      hint: 'Folder name',
      initial: f.name,
      maxLength: ChatFolder.maxNameLength,
    );
    if (name != null) store.renameFolder(f.id, name);
  }

  Future<void> _delete(
    BuildContext context,
    ChatStore store,
    ChatFolder f,
  ) async {
    final yes = await askYesNo(
      context,
      title: 'Delete the folder "${f.name}"?',
      body: 'Your chats stay. Only the folder goes away.',
      yes: 'Delete folder',
      danger: true,
    );
    if (yes) store.deleteFolder(f.id);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final text = Theme.of(context).textTheme;
    final folders = store.folders;
    final id = conversationId;
    final chat = id == null ? null : store.conversation(id);
    IconButton button(IconData icon, String tip, VoidCallback? onTap) =>
        IconButton(
          tooltip: tip,
          onPressed: onTap,
          constraints: const BoxConstraints.tightFor(
            width: AppSizes.minTapTarget,
            height: AppSizes.minTapTarget,
          ),
          icon: Icon(
            icon,
            size: AppSizes.iconDense,
            color: onTap == null ? AppColors.outline : AppColors.textSecondary,
          ),
        );

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: AppSizes.gapLarge),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pagePadding,
                0,
                AppSizes.pagePadding,
                AppSizes.gap,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    chat == null ? 'Folders' : 'Folders for ${chat.title}',
                    style: text.titleLarge,
                  ),
                  if (folders.isEmpty)
                    Text(
                      'Sort your chats into groups like Friends or Festival. '
                      'A chat can be in more than one.',
                      style: text.bodyMedium?.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            for (final (i, f) in folders.indexed)
              ListTile(
                minTileHeight: 60,
                leading: id == null
                    ? Icon(AppIcons.folder, size: AppSizes.icon)
                    : Icon(
                        f.chats.contains(id)
                            ? AppIcons.selected
                            : AppIcons.unselected,
                        size: AppSizes.icon,
                        color: f.chats.contains(id)
                            ? AppColors.accent
                            : AppColors.textSecondary,
                        semanticLabel: f.chats.contains(id)
                            ? 'In this folder'
                            : 'Not in this folder',
                      ),
                title: Text(f.name, style: text.bodyLarge),
                onTap: id == null
                    ? () => _edit(context, store, f)
                    : () {
                        AppHaptics.selection();
                        store.setInFolder(f.id, id, !f.chats.contains(id));
                      },
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    button(
                      AppIcons.moveUp,
                      'Move ${f.name} up',
                      i == 0 ? null : () => store.moveFolderUp(f.id),
                    ),
                    button(
                      AppIcons.edit,
                      'Rename ${f.name}',
                      () => _edit(context, store, f),
                    ),
                    button(
                      AppIcons.delete,
                      'Delete ${f.name}',
                      () => _delete(context, store, f),
                    ),
                  ],
                ),
              ),
            ListTile(
              minTileHeight: 60,
              leading: Icon(
                AppIcons.newFolder,
                size: AppSizes.icon,
                color: AppColors.accent,
              ),
              title: Text(
                'New folder',
                style: text.bodyLarge?.copyWith(color: AppColors.accent),
              ),
              onTap: () => _add(context, store),
            ),
          ],
        ),
      ),
    );
  }
}
