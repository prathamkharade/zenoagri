import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/paged_list_view.dart' show ContentWidth, EmptyState;
import '../../../shared/widgets/photo_strip.dart';
import '../application/work_controllers.dart';
import '../data/work_repository.dart';
import 'task_page.dart' show workRowProvider;
import 'work_fields.dart';
import 'work_labels.dart';

/// Observation page: what was seen, severity, open/closed, notes, and photos (TODO 17: observation photos).
/// Field workers add photos to their own observations with observations.create (no documents rights needed).
class ObservationPage extends ConsumerStatefulWidget {
  const ObservationPage({super.key, required this.observationId});
  final String observationId;
  @override
  ConsumerState<ObservationPage> createState() => _ObservationPageState();
}

class _ObservationPageState extends ConsumerState<ObservationPage> {
  WorkRow? _row;
  double _severity = 0;
  bool _open = true;
  final _notes = TextEditingController();

  String _kind = 'pest';
  String? _date;
  final _count = TextEditingController();

  void _fill(WorkRow r) {
    _row = r;
    _severity = ((r.json['severity'] as num?) ?? 0).toDouble();
    _open = r.json['open'] != false;
    _notes.text = r.json['notes'] as String? ?? '';
    _kind = r.kind ?? 'pest';
    _date = r.json['date'] as String?;
    _count.text = '${r.json['count'] ?? ''}';
  }

  @override
  void dispose() {
    _notes.dispose();
    _count.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context);
    try {
      final saved = await ref.read(workRepositoryProvider).patch('observations', _row!, {
        'kind': _kind,
        'date': ?_date,
        'count': int.tryParse(_count.text.trim()),
        'severity': _severity.round(),
        'open': _open,
        'notes': _notes.text.trim(),
      });
      if (!mounted) return;
      setState(() => _fill(saved));
      ref.invalidate(workListProvider('observations'));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(saved.queued ? l.savedOffline : l.saved)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final async = ref.watch(workRowProvider(('observations', widget.observationId)));
    final r = async.value;
    if (r != null && (_row == null || _row!.version < r.version)) _fill(r);
    final canEdit = ref.watch(canProvider('observations.edit')) && r != null && !r.pending;
    return Scaffold(
      appBar: AppBar(
        title: Text(r == null ? l.observations : kindLabel(l, r.kind ?? 'pest')),
        actions: [
          if (canEdit) TextButton(key: const Key('observation-save'), onPressed: _save, child: Text(l.save)),
          if (r != null && !r.pending && ref.watch(canProvider('observations.delete')))
            IconButton(
              key: const Key('observation-delete'),
              tooltip: l.delete,
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                if (await deleteWorkRow(context, ref, 'observations', r.id) && context.mounted) Navigator.of(context).pop();
              },
            ),
        ],
      ),
      body: ContentWidth(
        child: switch (async) {
          AsyncValue(value: != null) => ListView(
            key: const Key('observation-form'),
            padding: const EdgeInsets.all(Tokens.md),
            children: [
              if (r!.pending) Text(l.waitingToSync),
              DropdownButtonFormField<String>(
                key: ValueKey('observation-kind-$_kind'),
                initialValue: _kind,
                isExpanded: true,
                decoration: InputDecoration(labelText: l.kind),
                items: [for (final k in {...observationKinds, _kind}) DropdownMenuItem(value: k, child: Text(kindLabel(l, k)))],
                onChanged: canEdit ? (v) => setState(() => _kind = v ?? _kind) : null,
              ),
              if (canEdit)
                DateTile(label: l.date, value: DateTime.tryParse(_date ?? ''), onPick: (d) => setState(() => _date = ymd(d)))
              else
                ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.event_outlined), title: Text(_date ?? '')),
              TextField(
                key: const Key('observation-count'),
                controller: _count,
                enabled: canEdit,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: l.count),
              ),
              Text('${l.severity}: ${_severity.round()}'),
              Slider(
                key: const Key('observation-severity'),
                value: _severity,
                min: 0,
                max: 4,
                divisions: 4,
                label: '${_severity.round()}',
                onChanged: canEdit ? (v) => setState(() => _severity = v) : null,
              ),
              SwitchListTile(
                key: const Key('observation-open'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.stillOpen),
                value: _open,
                onChanged: canEdit ? (v) => setState(() => _open = v) : null,
              ),
              TextField(
                controller: _notes,
                enabled: canEdit,
                maxLines: 3,
                decoration: InputDecoration(labelText: l.notesNoNames),
              ),
              const SizedBox(height: Tokens.md),
              if (r.pending)
                Text(l.photosAfterSync, style: Theme.of(context).textTheme.bodySmall)
              else
                PhotoStrip(
                  entity: 'observations',
                  entityId: r.id,
                  canAdd: ref.watch(canProvider('observations.create')),
                  canRemove: canEdit,
                ),
            ],
          ),
          AsyncError(:final error) => EmptyState(
            icon: Icons.cloud_off_outlined,
            title: ApiException.from(error).message,
          ),
          _ => const Center(child: CircularProgressIndicator()),
        },
      ),
    );
  }
}
