import 'package:material_ui/material_ui.dart';

import '../../l10n/gen/app_localizations.dart';

/// "Delete this?" with an optional [title] and [body] saying what happens. True when confirmed.
Future<bool> confirmDelete(BuildContext context, {String? title, String? body}) async {
  final l = AppLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (dc) => AlertDialog(
      title: Text(title ?? l.deleteRecordQ),
      content: body == null ? null : Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
        FilledButton(
          key: const Key('confirm-ok'),
          onPressed: () => Navigator.of(dc).pop(true),
          child: Text(l.delete),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Edit / Delete for one row (⋮); nothing when the member may do neither.
class EditDeleteMenu extends StatelessWidget {
  const EditDeleteMenu({super.key, this.onEdit, this.onDelete});
  final VoidCallback? onEdit, onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    if (onEdit == null && onDelete == null) return const SizedBox.shrink();
    return PopupMenuButton<VoidCallback>(
      tooltip: l.more,
      onSelected: (f) => f(),
      itemBuilder: (_) => [
        if (onEdit != null) PopupMenuItem(key: const Key('menu-edit'), value: onEdit, child: Text(l.edit)),
        if (onDelete != null) PopupMenuItem(key: const Key('menu-delete'), value: onDelete, child: Text(l.delete)),
      ],
    );
  }
}
