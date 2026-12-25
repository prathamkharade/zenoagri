import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:printing/printing.dart';

import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/confirm.dart';
import '../../../shared/widgets/paged_list_view.dart' show showError;
import '../../../shared/widgets/qr_view.dart';
import '../../../shared/widgets/record_form.dart';
import '../application/harvest_controllers.dart';
import '../data/harvest_repository.dart';
import 'harvest_page.dart' show fmtQty;
import 'lot_label_pdf.dart';

num? _num(String s) => num.tryParse(s.trim().replaceAll(',', '.'));

void _snack(BuildContext context, Object e) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));

/// The ⋮ menu of a lot: split off a part (new lot, optional regrade), move to another store,
/// mark spoiled or processed, merge with other lots, show the label. [onDone] reloads.
class LotActionsButton extends ConsumerWidget {
  const LotActionsButton({super.key, required this.lot, required this.onDone, required this.onDeleted});
  final Map<String, dynamic> lot;
  final VoidCallback onDone, onDeleted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final left = (lot['qty_left'] as num?) ?? 0;
    final canEdit = ref.watch(canProvider('harvest.edit'));
    final open = canEdit && left > 0 && const ['in_store', 'part_sold'].contains(lot['status']);
    return PopupMenuButton<String>(
      key: const Key('lot-actions'),
      tooltip: l.lotActions,
      onSelected: (a) async {
        if (a == 'delete') {
          if (await _delete(context, ref)) onDeleted();
          return;
        }
        final Future<bool> run;
        if (a == 'edit') {
          if (await _edit(context, ref)) onDone();
          return;
        }
        if (a == 'label') {
          run = _label(context);
        } else if (a == 'merge') {
          run = _merge(context, ref);
        } else {
          run = _move(context, ref, a);
        }
        if (await run) onDone();
      },
      itemBuilder: (_) => [
        if (canEdit) PopupMenuItem(key: const Key('lot-edit'), value: 'edit', child: Text(l.editLot)),
        if (open) PopupMenuItem(value: 'split', child: Text(l.splitLot)),
        if (open) PopupMenuItem(value: 'store', child: Text(l.moveToStore)),
        if (open) PopupMenuItem(value: 'spoil', child: Text(l.markSpoiled)),
        if (open) PopupMenuItem(value: 'process', child: Text(l.markProcessed)),
        if (open) PopupMenuItem(value: 'merge', child: Text(l.mergeLots)),
        PopupMenuItem(value: 'label', child: Text(l.lotLabel)),
        if (ref.watch(canProvider('harvest.delete')))
          PopupMenuItem(key: const Key('lot-delete'), value: 'delete', child: Text(l.deleteLot)),
      ],
    );
  }

  /// Weight and date (until the lot is sold, split or moved), grade, counts and notes.
  Future<bool> _edit(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final api = ref.read(entityApiProvider);
    final lang = Localizations.localeOf(context).languageCode;
    final unit = lot['unit'] as String? ?? 'kg';
    return editEntity(
      context,
      ref,
      base: '/v1/lots',
      title: l.editLot,
      keyPrefix: 'lot',
      row: ApiRow(lot),
      fields: [
        FieldSpec('qty', '${l.quantity} ($unit)', FieldKind.number, required: true, min: 0, helper: l.lotQtyHelp),
        FieldSpec('date', l.date, FieldKind.date, required: true),
        FieldSpec('grade', l.grade, FieldKind.ref, load: () => api.lookups('grade', lang)),
        FieldSpec('count', l.count, FieldKind.integer, min: 0),
        FieldSpec('rejected', '${l.rejectedQty} ($unit)', FieldKind.number, min: 0),
        FieldSpec('damaged', '${l.damagedQty} ($unit)', FieldKind.number, min: 0),
        FieldSpec('notes', l.notesLabel, FieldKind.multiline),
      ],
    );
  }

  Future<bool> _delete(BuildContext context, WidgetRef ref) async {
    final l = AppLocalizations.of(context);
    if (!await confirmDelete(context, title: l.deleteLot)) return false;
    try {
      await ref.read(entityApiProvider).delete('/v1/lots/${lot['id']}');
      return true;
    } catch (e) {
      if (context.mounted) showError(context, ApiException.from(e).message);
      return false;
    }
  }

  Future<bool> _move(BuildContext context, WidgetRef ref, String kind) async {
    final l = AppLocalizations.of(context);
    final repo = ref.read(harvestRepositoryProvider);
    final lang = Localizations.localeOf(context).languageCode;
    List<HarvestOption> stores = const [], grades = const [];
    try {
      if (kind == 'store') stores = await repo.stores();
      if (kind == 'split') grades = await repo.grades(lang);
    } catch (e) {
      if (context.mounted) _snack(context, e);
      return false;
    }
    if (!context.mounted) return false;
    final qty = TextEditingController();
    final notes = TextEditingController();
    String? store, grade;
    String? err;
    final title = switch (kind) {
      'split' => l.splitLot,
      'store' => l.moveToStore,
      'spoil' => l.markSpoiled,
      _ => l.markProcessed,
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, set) => AlertDialog(
          title: Text('$title · ${lot['code']}'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (kind != 'store')
                TextField(
                  key: const Key('lot-move-qty'),
                  controller: qty,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: l.quantity,
                    suffixText: lot['unit'] as String?,
                    helperText: l.lotLeft(
                      fmtQty(lot['qty_left'] as num?),
                      fmtQty(lot['qty'] as num?),
                      '${lot['unit']}',
                    ),
                    errorText: err,
                  ),
                ),
              if (kind == 'store')
                DropdownButtonFormField<String>(
                  key: const Key('lot-move-store'),
                  initialValue: store,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: l.toStore, errorText: err),
                  items: [
                    for (final s in stores)
                      DropdownMenuItem(
                        value: s.id,
                        child: Text(s.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => set(() => store = v),
                ),
              if (kind == 'split' && grades.isNotEmpty)
                DropdownButtonFormField<String?>(
                  initialValue: grade,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: l.newGrade),
                  items: [
                    DropdownMenuItem(value: null, child: Text(l.sameGrade)),
                    for (final g in grades)
                      DropdownMenuItem(
                        value: g.id,
                        child: Text(g.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => set(() => grade = v),
                ),
              TextField(
                controller: notes,
                decoration: InputDecoration(labelText: l.notesNoNames),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
            FilledButton(
              key: const Key('lot-move-save'),
              onPressed: () {
                final q = _num(qty.text);
                if (kind == 'store' ? store == null : (q == null || q <= 0 || q > ((lot['qty_left'] as num?) ?? 0))) {
                  set(() => err = kind == 'store' ? l.required : l.enterQuantity);
                  return;
                }
                Navigator.of(dc).pop(true);
              },
              child: Text(l.save),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return false;
    try {
      await repo.sendJson('POST', '/v1/lots/${lot['id']}/moves', {
        'kind': kind,
        if (kind != 'store') 'qty': _num(qty.text),
        'store_id': ?store,
        'grade': ?grade,
        if (notes.text.trim().isNotEmpty) 'notes': notes.text.trim(),
      });
      return true;
    } catch (e) {
      if (context.mounted) _snack(context, e);
      return false;
    }
  }

  Future<bool> _merge(BuildContext context, WidgetRef ref) async {
    final l = AppLocalizations.of(context);
    final repo = ref.read(harvestRepositoryProvider);
    List<HarvestRow> lots;
    try {
      lots = (await repo.sellableLots())
          .where((r) => r.id != lot['id'] && r.unit == lot['unit'] && r.json['farm_id'] == lot['farm_id'])
          .toList();
    } catch (e) {
      if (context.mounted) _snack(context, e);
      return false;
    }
    if (!context.mounted) return false;
    final picked = <String>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, set) => AlertDialog(
          title: Text('${l.mergeLots} · ${lot['code']}'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.mergeHint),
              if (lots.isEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(l.noLotsToMerge)),
              for (final r in lots)
                CheckboxListTile(
                  key: Key('merge-${r.code}'),
                  contentPadding: EdgeInsets.zero,
                  value: picked.contains(r.id),
                  title: Text(r.code),
                  subtitle: Text(l.lotLeft(fmtQty(r.qtyLeft), fmtQty(r.qty), r.unit)),
                  onChanged: (v) => set(() => v == true ? picked.add(r.id) : picked.remove(r.id)),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
            FilledButton(
              key: const Key('merge-save'),
              onPressed: picked.isEmpty ? null : () => Navigator.of(dc).pop(true),
              child: Text(l.mergeLots),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return false;
    try {
      final res = await repo.sendJson('POST', '/v1/lots/merge', {
        'lot_ids': [lot['id'], ...picked],
      });
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.mergedInto('${res['code'] ?? ''}'))));
      }
      return true;
    } catch (e) {
      if (context.mounted) _snack(context, e);
      return false;
    }
  }

  /// A label for the crate or bag: a QR code of the lot code (scan → search the lot), the code
  /// large, crop, grade, date and quantity.
  Future<bool> _label(BuildContext context) async {
    final l = AppLocalizations.of(context);
    final t = Theme.of(context).textTheme;
    await showDialog<void>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text(l.lotLabel),
        scrollable: true,
        content: Container(
          key: const Key('lot-label'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.outline, width: 2)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              QrView(key: const Key('lot-qr'), data: '${lot['code']}'),
              FittedBox(child: Text('${lot['code']}', style: t.displaySmall)),
              if (lot['crop_name'] != null) Text('${lot['crop_name']}', style: t.titleMedium),
              Text(
                [
                  lot['date'],
                  if (lot['grade_code'] != null) '${lot['grade_code']}'.toUpperCase(),
                  '${fmtQty(lot['qty'] as num?)} ${lot['unit'] ?? ''}',
                ].join(' · '),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dc).pop(), child: Text(l.close)),
          FilledButton.icon(
            key: const Key('lot-label-print'),
            icon: const Icon(Icons.print_outlined),
            label: Text(l.printLabel),
            onPressed: () => _printLabel(dc),
          ),
        ],
      ),
    );
    return false;
  }

  /// Prints the label (or saves/shares it as a PDF) through the system print dialog: 100 × 70 mm.
  Future<void> _printLabel(BuildContext context) async {
    final qty = '${fmtQty(lot['qty'] as num?)} ${lot['unit'] ?? ''}'.trim();
    try {
      await Printing.layoutPdf(
        name: 'lot-${lot['code']}',
        format: lotLabelFormat,
        onLayout: (_) async => Uint8List.fromList(await lotLabelPdf(lot, qtyText: qty)),
      );
    } catch (e) {
      if (context.mounted) _snack(context, e);
    }
  }
}

/// "What was done to this lot": splits, store changes, spoiled, processed and merged quantities, each correctable and
/// removable (its quantity returns to the lot). Sales and returns are listed on their sale.
class LotMoves extends ConsumerWidget {
  const LotMoves({super.key, required this.lot, required this.onChanged});
  final Map<String, dynamic> lot;
  final VoidCallback onChanged;

  static const _own = ['split', 'store', 'process', 'spoil', 'merge'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    if (lot['id'] == null) return const SizedBox.shrink();
    final moves = [
      for (final m in ref.watch(lotMovesProvider('${lot['id']}')).value ?? const <Map<String, dynamic>>[])
        if (_own.contains(m['kind'])) m,
    ];
    if (moves.isEmpty) return const SizedBox.shrink();
    final canEdit = ref.watch(canProvider('harvest.edit'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(l.lotDone, style: Theme.of(context).textTheme.titleMedium),
        ),
        for (final m in moves)
          ListTile(
            key: Key('lot-move-${m['kind']}'),
            leading: Icon(switch (m['kind']) {
              'split' => Icons.call_split,
              'store' => Icons.warehouse_outlined,
              'merge' => Icons.call_merge,
              'spoil' => Icons.delete_sweep_outlined,
              _ => Icons.factory_outlined,
            }),
            title: Text(
              [
                _label(l, '${m['kind']}'),
                if (m['qty'] != null) '${fmtQty(m['qty'] as num?)} ${lot['unit'] ?? ''}',
                if (m['store_name'] != null) '${m['store_name']}',
                if (m['to_lot_code'] != null) '${m['to_lot_code']}',
              ].join(' · '),
            ),
            subtitle: Text(['${m['date'] ?? ''}', if ('${m['notes'] ?? ''}'.isNotEmpty) '${m['notes']}'].join(' · ')),
            trailing: canEdit
                ? EditDeleteMenu(
                    key: Key('lot-move-menu-${m['kind']}'),
                    onEdit: () => _edit(context, ref, m),
                    onDelete: () => _delete(context, ref, m),
                  )
                : null,
          ),
      ],
    );
  }

  static String _label(AppLocalizations l, String kind) => switch (kind) {
    'split' => l.splitLot,
    'store' => l.moveToStore,
    'spoil' => l.markSpoiled,
    'merge' => l.mergeLots,
    _ => l.markProcessed,
  };

  Future<void> _edit(BuildContext context, WidgetRef ref, Map<String, dynamic> m) async {
    final l = AppLocalizations.of(context);
    final kind = '${m['kind']}';
    final ok = await patchRow(
      context,
      ref,
      path: '/v1/lots/${lot['id']}/moves/${m['id']}',
      title: _label(l, kind),
      keyPrefix: 'lotmove',
      row: m,
      fields: [
        if (kind != 'store' && kind != 'merge')
          FieldSpec('qty', '${l.quantity} (${lot['unit'] ?? 'kg'})', FieldKind.number, required: true, min: 0),
        if (kind == 'store')
          FieldSpec(
            'store_id',
            l.toStore,
            FieldKind.ref,
            required: true,
            load: () async => [for (final s in await ref.read(harvestRepositoryProvider).stores()) (s.id, s.label)],
          ),
        FieldSpec('date', l.date, FieldKind.date, required: true),
        FieldSpec('notes', l.notesNoNames, FieldKind.multiline),
      ],
      transform: (b) => {...b, if (b.containsKey('notes')) 'notes': b['notes'] ?? ''},
    );
    if (ok) onChanged();
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Map<String, dynamic> m) async {
    final l = AppLocalizations.of(context);
    final ok = await deleteRow(
      context,
      ref,
      '/v1/lots/${lot['id']}/moves/${m['id']}',
      title: l.deleteEntryQ,
      body: m['kind'] == 'store' ? null : l.deleteLotMoveBody,
    );
    if (ok) onChanged();
  }
}
