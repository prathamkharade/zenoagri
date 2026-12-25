import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/pagination/paged.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/adaptive_fab.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../../shared/widgets/record_form.dart';
import '../application/stock_controllers.dart';
import '../data/stock_repository.dart';
import 'stock_forms.dart';

final itemProvider = FutureProvider.autoDispose.family<StockRow, String>(
  (ref, id) => ref.read(stockRepositoryProvider).get('/v1/items/$id'),
);

/// The stock ledger of one item, newest first.
class ItemMovesController extends PagedNotifier<StockRow> {
  ItemMovesController(this.itemId);
  final String itemId;

  @override
  ListQuery get initialQuery => ListQuery(sort: '-date', filters: {'item_id': itemId});

  @override
  Future<PageData<StockRow>> fetch(ListQuery query, String? cursor) =>
      ref.read(stockRepositoryProvider).list('/v1/stock-moves', query, cursor);
}

final itemMovesProvider = NotifierProvider.autoDispose.family<ItemMovesController, PagedState<StockRow>, String>(
  ItemMovesController.new,
);

String _qty(num? n) => n == null ? '0' : (n == n.roundToDouble() ? n.toInt().toString() : n.toStringAsFixed(2));

/// Stock → item: balance in each store, the ledger, and "Move stock" (issue, return, transfer…). The item can be
/// edited and deleted (menu), and so can each entry a person typed; entries of purchases, tasks… change there.
class ItemPage extends ConsumerWidget {
  const ItemPage({super.key, required this.itemId, this.name});
  final String itemId;
  final String? name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final item = ref.watch(itemProvider(itemId));
    final moves = ref.watch(itemMovesProvider(itemId));
    final ctrl = ref.read(itemMovesProvider(itemId).notifier);
    final canMove = ref.watch(canProvider('stock.create'));
    final row = item.value;
    final canEdit = ref.watch(canProvider('stock.edit')), canDelete = ref.watch(canProvider('stock.delete'));
    // the balance shows on the Store list behind this page too
    void refreshList() => ref.invalidate(stockListProvider('/v1/items'));

    Future<void> changed() async {
      ref.invalidate(itemProvider(itemId));
      refreshList();
      await ctrl.refresh();
    }

    Future<void> editItem(StockRow r) async {
      final lang = Localizations.localeOf(context).languageCode;
      final ok = await editEntity(
        context,
        ref,
        base: '/v1/items',
        title: l.editItem,
        row: ApiRow(r.json),
        fields: [
          FieldSpec('name', l.name, FieldKind.text, required: true),
          FieldSpec('category', l.category, FieldKind.ref, required: true,
              load: () => ref.read(entityApiProvider).lookups('item_category', lang)),
          FieldSpec('unit', l.unit, FieldKind.choice, required: true, options: [for (final u in itemUnits) (u, u)], helper: l.itemUnitHelp),
          FieldSpec('min_stock', l.minStockLabel, FieldKind.number, min: 0),
          if (ref.read(seeMoneyProvider)) FieldSpec('default_price', l.unitPrice, FieldKind.number, min: 0),
          FieldSpec('notes', l.notesNoNames, FieldKind.multiline),
        ],
        transform: (b) => {...b, if (b.containsKey('notes')) 'notes': b['notes'] ?? ''},
        keyPrefix: 'item-edit',
      );
      if (ok) await changed();
    }

    Future<void> deleteItem(StockRow r) async {
      final left = r.balance ?? 0;
      final ok = await _confirm(
        context,
        l.deleteItemQ(r.name),
        [if (left != 0) l.deleteItemStock(_qty(left), r.unit), l.deleteItemBody].join('\n\n'),
      );
      if (!ok || !context.mounted) return;
      try {
        await ref.read(stockRepositoryProvider).deleteItem(itemId, writeOff: left != 0);
        refreshList();
        if (context.mounted) Navigator.of(context).pop();
      } catch (e) {
        if (context.mounted) showStockError(context, e);
      }
    }

    Future<void> editMove(StockRow m) async {
      if (row != null && await showStockMoveDialog(context, ref, row, entry: m)) await changed();
    }

    Future<void> deleteMove(StockRow m) async {
      final ok = await _confirm(context, l.deleteEntryQ, m.kind == 'transfer' ? l.deleteTransferBody : l.deleteEntryBody);
      if (!ok || !context.mounted) return;
      try {
        await ref.read(stockRepositoryProvider).deleteMove(m.id);
        await changed();
      } catch (e) {
        if (context.mounted) showStockError(context, e);
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(row?.name ?? name ?? l.stock, overflow: TextOverflow.ellipsis),
        actions: [
          if (row != null && ref.watch(canProvider('stock.edit')))
            IconButton(
              key: const Key('item-label'),
              tooltip: l.medicineLabel,
              icon: const Icon(Icons.vaccines_outlined),
              onPressed: () async {
                final ok = await editEntity(
                  context,
                  ref,
                  base: '/v1/items',
                  title: l.medicineLabel,
                  row: ApiRow(row.json),
                  fields: [
                    FieldSpec('milk_withdrawal_days', l.milkWithdrawalDays, FieldKind.integer, min: 0, max: 365),
                    FieldSpec('meat_withdrawal_days', l.meatWithdrawalDays, FieldKind.integer, min: 0, max: 365),
                    FieldSpec('repeat_days', l.repeatDays, FieldKind.integer, min: 1, max: 3650),
                  ],
                  keyPrefix: 'item-label',
                );
                if (ok) ref.invalidate(itemProvider(itemId));
              },
            ),
          if (row != null && ref.watch(canProvider('stock.edit')))
            IconButton(
              key: const Key('item-pack'),
              tooltip: l.packAndDensity,
              icon: const Icon(Icons.inventory_2_outlined),
              onPressed: () async {
                final ok = await editEntity(
                  context,
                  ref,
                  base: '/v1/items',
                  title: l.packAndDensity,
                  row: ApiRow(row.json),
                  fields: [
                    FieldSpec('pack_name', l.packName, FieldKind.text),
                    FieldSpec('pack_qty', l.packQty, FieldKind.number, helper: row.unit),
                    FieldSpec('density', l.densityLabel, FieldKind.number, helper: l.densityHelp),
                  ],
                  keyPrefix: 'item',
                );
                if (ok) ref.invalidate(itemProvider(itemId));
              },
            ),
          if (row != null && (canEdit || canDelete))
            PopupMenuButton<String>(
              key: const Key('item-menu'),
              tooltip: l.moreActions,
              onSelected: (v) => v == 'edit' ? editItem(row) : deleteItem(row),
              itemBuilder: (_) => [
                if (canEdit) PopupMenuItem(key: const Key('item-edit'), value: 'edit', child: Text(l.editItem)),
                if (canDelete) PopupMenuItem(key: const Key('item-delete'), value: 'delete', child: Text(l.deleteItem)),
              ],
            ),
        ],
      ),
      floatingActionButton: !canMove || row == null
          ? null
          : AdaptiveFab(
              key: const Key('item-move'),
              icon: Icons.swap_horiz,
              label: l.moveStock,
              onPressed: () async {
                if (await showStockMoveDialog(context, ref, row)) await changed();
              },
            ),
      body: ContentWidth(
        child: PagedListView<StockRow>(
          state: moves,
          onRefresh: () async {
            ref.invalidate(itemProvider(itemId));
            await ctrl.refresh();
          },
          onLoadMore: ctrl.loadMore,
          header: item.when(
            loading: () => const LinearProgressIndicator(),
            error: (e, _) => ListTile(title: Text(ApiException.from(e).message)),
            data: (r) {
              final stores = ((r.json['stores'] as List?) ?? const []).cast<Map<String, dynamic>>();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ListTile(
                    leading: const Icon(Icons.inventory_2_outlined),
                    title: Text(l.inStock(_qty(r.balance), r.unit)),
                    subtitle: r.low ? Text(l.lowStock) : null,
                    trailing: r.low ? const Icon(Icons.warning_amber_rounded) : null,
                  ),
                  if (stores.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Text(l.stockByStore, style: Theme.of(context).textTheme.titleSmall),
                    ),
                  for (final s in stores)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.warehouse_outlined),
                      title: Text((s['store_name'] as String?) ?? l.noStore, overflow: TextOverflow.ellipsis),
                      trailing: Text('${_qty(s['balance'] as num?)} ${r.unit}'),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(l.stockMoves, style: Theme.of(context).textTheme.titleSmall),
                  ),
                ],
              );
            },
          ),
          tools: ListTools(
            ctrl,
            search: false,
            belowHeader: true,
            filters: [
              ListFilter('kind', l.typeLabel, options: optionsOf(
                const ['purchase_in', 'issue', 'return', 'adjust', 'damage', 'transfer', 'harvest_in', 'sale_out'],
                (k) => moveKindLabel(l, k),
              )),
              ListFilter.date('date', l.date),
            ],
          ),
          empty: EmptyState(icon: Icons.swap_horiz, title: l.noMoves),
          itemBuilder: (c, m) {
            final q = m.json['qty'] as num? ?? 0;
            final entered = m.json['entered_unit'] == null
                ? ''
                : ' (${_qty(m.json['entered_qty'] as num?)} ${m.json['entered_unit']})';
            final linked = m.json['ref_entity'] != null;
            return ListTile(
              key: Key('entry-${m.id}'),
              onTap: linked ? () => showError(context, l.entryLinked) : (canEdit && row != null ? () => editMove(m) : null),
              trailing: linked || row == null || !(canEdit || canDelete)
                  ? null
                  : PopupMenuButton<String>(
                      key: Key('entry-menu-${m.id}'),
                      tooltip: l.moreActions,
                      onSelected: (v) => v == 'edit' ? editMove(m) : deleteMove(m),
                      itemBuilder: (_) => [
                        if (canEdit) PopupMenuItem(value: 'edit', child: Text(l.editEntry)),
                        if (canDelete) PopupMenuItem(value: 'delete', child: Text(l.deleteEntry)),
                      ],
                    ),
              leading: Icon(q >= 0 ? Icons.call_received : Icons.call_made),
              title: Text('${moveKindLabel(l, m.kind)} · ${q >= 0 ? '+' : ''}${_qty(q)} ${row?.unit ?? ''}$entered'),
              subtitle: Text(
                [
                  m.json['date'] ?? '',
                  if (m.json['store_name'] != null) m.json['store_name'],
                  if ((m.json['notes'] as String? ?? '').isNotEmpty) m.json['notes'],
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            );
          },
        ),
      ),
    );
  }
}

Future<bool> _confirm(BuildContext context, String title, String body) async {
  final l = AppLocalizations.of(context);
  final scheme = Theme.of(context).colorScheme;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dc) => AlertDialog(
      scrollable: true, // a long item name on a small phone
      title: Text(title, maxLines: 3, overflow: TextOverflow.ellipsis),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dc, false), child: Text(l.cancel)),
        FilledButton(
          key: const Key('confirm-delete'),
          style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
          onPressed: () => Navigator.pop(dc, true),
          child: Text(l.delete),
        ),
      ],
    ),
  );
  return ok == true;
}

extension on StockRow {
  String get kind => json['kind'] as String? ?? '';
}
