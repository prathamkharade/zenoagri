import 'package:material_ui/material_ui.dart';

import '../../../core/storage/local_cache.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../data/work_repository.dart';

/// A spray is a task of type `spray` (what was sprayed are its store items). The type's code comes from the lookup
/// list kept on the device.
bool isSpray(WorkRow r) {
  final d = LocalCache.getJson<Map<String, dynamic>>('lookups:activity_type');
  final types = (d?['items'] as List? ?? const []).cast<Map<dynamic, dynamic>>();
  return types.any((t) => t['id'] == r.json['type'] && t['code'] == 'spray');
}

/// What to send to mark [r] done. A spray asks for protective gear first; null = the user backed out.
Future<Map<String, dynamic>?> doneChanges(BuildContext context, WorkRow r) async {
  if (!isSpray(r)) return const {'status': 'done'};
  final l = AppLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.health_and_safety_outlined),
      title: Text(l.ppeConfirm),
      content: Text(l.ppeBody),
      actions: [
        TextButton(onPressed: () => Navigator.of(c).pop(false), child: Text(l.cancel)),
        FilledButton(key: const Key('ppe-yes'), onPressed: () => Navigator.of(c).pop(true), child: Text(l.ppeYes)),
      ],
    ),
  );
  if (ok != true) return null;
  return {
    'status': 'done',
    'chem': {'ppe_confirmed': true},
  };
}
