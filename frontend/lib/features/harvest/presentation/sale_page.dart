import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/confirm.dart';
import '../../../shared/widgets/paged_list_view.dart' show ContentWidth;
import '../../../shared/widgets/record_form.dart' show ymd;
import '../../stock/presentation/trip_labels.dart';
import '../../work/presentation/work_fields.dart' show DateTile;
import '../application/harvest_controllers.dart';
import '../data/harvest_repository.dart';
import 'harvest_page.dart' show fmtQty, saleStatusLabel;
import 'sale_form_page.dart';

final saleProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>(
  (ref, id) => ref.read(harvestRepositoryProvider).getJson('/v1/sales/$id'),
);

final saleComplaintsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final j = await ref.read(harvestRepositoryProvider).getJson('/v1/sale-complaints', {
    'filter[sale_id]': id,
    'limit': 100,
  });
  return ((j['items'] as List?) ?? const []).cast<Map<String, dynamic>>();
});

const complaintKinds = ['quality', 'quantity', 'damage', 'residue', 'late', 'other'];

String complaintKindLabel(AppLocalizations l, String k) => switch (k) {
  'quality' => l.complaint_quality,
  'quantity' => l.complaint_quantity,
  'damage' => l.complaint_damage,
  'residue' => l.complaint_residue,
  'late' => l.complaint_late,
  _ => l.complaint_other,
};

num? _num(String s) => num.tryParse(s.trim().replaceAll(',', '.'));

void _snack(BuildContext context, Object e) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));

/// One sale: lines, transport, totals, returns and buyer complaints. Actions: cancel (unpaid),
/// record a return (back into store or written off; credit lowers what the buyer owes), add a
/// complaint, resolve it.
class SalePage extends ConsumerWidget {
  const SalePage({super.key, required this.saleId});
  final String saleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final sale = ref.watch(saleProvider(saleId));
    final complaints = ref.watch(saleComplaintsProvider(saleId));
    final canEdit = ref.watch(canProvider('sales.edit'));
    final canCreate = ref.watch(canProvider('sales.create'));
    final seeMoney = ref.watch(seeMoneyProvider);
    void reload() {
      ref.invalidate(saleProvider(saleId));
      ref.invalidate(saleComplaintsProvider(saleId));
      ref.invalidate(harvestListProvider('/v1/sales'));
      ref.invalidate(harvestListProvider('/v1/lots'));
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(sale.value?['party_name'] as String? ?? l.sale, overflow: TextOverflow.ellipsis),
        actions: [
          if (canEdit && seeMoney && sale.hasValue && !const ['cancelled', 'rejected'].contains(sale.value?['status']))
            IconButton(
              key: const Key('sale-edit'),
              tooltip: l.editSale,
              icon: const Icon(Icons.edit_outlined),
              onPressed: () async {
                final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => SaleFormPage(sale: sale.value)));
                if (ok == true) reload();
              },
            ),
          if (ref.watch(canProvider('sales.delete')) && sale.hasValue && (sale.value?['paid'] ?? 0) == 0 && sale.value?['status'] != 'paid')
            IconButton(
              key: const Key('sale-delete'),
              tooltip: l.deleteSale,
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                final closed = const ['cancelled', 'rejected'].contains(sale.value?['status']);
                if (!await confirmDelete(context, title: l.deleteSale, body: closed ? null : l.deleteSaleBody)) return;
                if (!context.mounted) return;
                try {
                  await ref.read(entityApiProvider).delete('/v1/sales/$saleId');
                  ref.invalidate(harvestListProvider('/v1/sales'));
                  ref.invalidate(harvestListProvider('/v1/lots'));
                  if (context.mounted) context.pop();
                } catch (e) {
                  if (context.mounted) _snack(context, e);
                }
              },
            ),
          if (canEdit &&
              const ['pending', 'confirmed'].contains(sale.value?['status']) &&
              (sale.value?['paid'] ?? 0) == 0)
            IconButton(
              key: const Key('sale-cancel'),
              tooltip: l.cancelSale,
              icon: const Icon(Icons.cancel_outlined),
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (dc) => AlertDialog(
                    title: Text(l.cancelSale),
                    content: Text(l.cancelSaleConfirm),
                    actions: [
                      TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.no)),
                      FilledButton(onPressed: () => Navigator.of(dc).pop(true), child: Text(l.cancelSale)),
                    ],
                  ),
                );
                if (ok != true || !context.mounted) return;
                try {
                  await ref.read(harvestRepositoryProvider).sendJson('POST', '/v1/sales/$saleId/cancel');
                } catch (e) {
                  if (context.mounted) _snack(context, e);
                }
                reload();
              },
            ),
        ],
      ),
      body: sale.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(ApiException.from(e).message)),
        data: (s) {
          final lines = ((s['lines'] as List?) ?? const []).cast<Map<String, dynamic>>();
          final returns = ((s['returns'] as List?) ?? const []).cast<Map<String, dynamic>>();
          final status = s['status'] as String? ?? '';
          final returnable = canEdit && (status == 'confirmed' || status == 'paid');
          Widget head(String t, [Widget? trailing]) => ListTile(
            title: Text(t, style: Theme.of(context).textTheme.titleMedium),
            trailing: trailing,
          );
          return ContentWidth(
            child: ListView(
              key: const Key('sale-detail'),
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                ListTile(
                  leading: const Icon(Icons.point_of_sale),
                  title: Text('${s['date'] ?? ''} · ${saleStatusLabel(l, status)}'),
                  subtitle: Text(
                    [
                      if ((s['invoice_no'] as String? ?? '').isNotEmpty) '${l.invoiceNo}: ${s['invoice_no']}',
                      if (seeMoney && s['total'] != null) '${l.total}: ${fmtQty(s['total'] as num?)}',
                      if (seeMoney && (s['discount'] as num? ?? 0) > 0)
                        '${l.discount}: ${fmtQty(s['discount'] as num?)}',
                      if (seeMoney && (s['returned'] as num? ?? 0) > 0) '${l.credit}: ${fmtQty(s['returned'] as num?)}',
                      if (seeMoney && s['paid'] != null) l.paidAmount(fmtQty(s['paid'] as num?)),
                    ].join('\n'),
                  ),
                ),
                if (s['vehicle_no'] != null && (s['vehicle_no'] as String).isNotEmpty || s['transporter_name'] != null)
                  ListTile(
                    leading: const Icon(Icons.local_shipping_outlined),
                    title: Text(
                      [s['transporter_name'], s['vehicle_no']].where((x) => x != null && '$x'.isNotEmpty).join(' · '),
                    ),
                    subtitle: s['freight'] == null || !seeMoney
                        ? null
                        : Text(
                            '${l.freight}: ${fmtQty(s['freight'] as num?)} · '
                            '${s['freight_by'] == 'farm' ? l.farm : l.buyer}',
                          ),
                  ),
                ..._tripsSection(context, ref, s, reload),
                head(l.saleLines),
                for (final x in lines)
                  ListTile(
                    key: Key('sale-line-${x['id']}'),
                    leading: const Icon(Icons.inventory_outlined),
                    title: Text('${x['lot_code']} · ${fmtQty(x['qty'] as num?)} ${x['unit'] ?? ''}'),
                    subtitle: Text(
                      [
                        if (x['crop_name'] != null) x['crop_name'],
                        if (seeMoney && x['price'] != null) '@ ${fmtQty(x['price'] as num?)}',
                        if (seeMoney && x['amount'] != null) '= ${fmtQty(x['amount'] as num?)}',
                      ].join(' '),
                    ),
                    trailing: returnable
                        ? TextButton(
                            key: Key('sale-return-${x['id']}'),
                            onPressed: () async {
                              if (await _recordReturn(context, ref, x, seeMoney)) reload();
                            },
                            child: Text(l.recordReturn),
                          )
                        : null,
                  ),
                if (returns.isNotEmpty) ...[
                  head(l.returns),
                  for (final r in returns)
                    ListTile(
                      leading: Icon(r['restock'] == true ? Icons.undo : Icons.delete_sweep_outlined),
                      title: Text(
                        '${r['date']} · ${fmtQty(r['qty'] as num?)} · ${r['restock'] == true ? l.backInStore : l.writtenOff}',
                      ),
                      subtitle: Text(
                        [
                          if (seeMoney && (r['credit'] as num? ?? 0) > 0) '${l.credit}: ${fmtQty(r['credit'] as num?)}',
                          if (seeMoney && (r['refund'] as num? ?? 0) > 0) l.refundAmount(fmtQty(r['refund'] as num?)),
                          if ((r['reason'] as String? ?? '').isNotEmpty) r['reason'],
                        ].join(' · '),
                      ),
                      trailing: returnable && (seeMoney || (r['credit'] as num? ?? 0) == 0)
                          ? EditDeleteMenu(
                              key: Key('return-menu-${r['id']}'),
                              onEdit: () async {
                                final line = lines.where((x) => x['id'] == r['sale_line_id']).firstOrNull ?? const {};
                                if (await _recordReturn(context, ref, line, seeMoney, old: r)) reload();
                              },
                              onDelete: () async {
                                if (await deleteRow(
                                  context,
                                  ref,
                                  '/v1/sales/$saleId/returns/${r['id']}',
                                  title: l.deleteReturn,
                                  body: l.deleteReturnBody,
                                )) {
                                  reload();
                                }
                              },
                            )
                          : null,
                    ),
                ],
                head(
                  l.complaints,
                  canCreate
                      ? TextButton.icon(
                          key: const Key('sale-add-complaint'),
                          icon: const Icon(Icons.add),
                          label: Text(l.add),
                          onPressed: () async {
                            if (await _complaint(context, ref, lines, null)) reload();
                          },
                        )
                      : null,
                ),
                ...complaints.when(
                  loading: () => [const LinearProgressIndicator()],
                  error: (e, _) => [ListTile(title: Text(ApiException.from(e).message))],
                  data: (cs) => cs.isEmpty
                      ? [ListTile(title: Text(l.noComplaints))]
                      : [
                          for (final c in cs)
                            ListTile(
                              key: Key('complaint-${c['id']}'),
                              leading: Icon(c['status'] == 'open' ? Icons.report_outlined : Icons.check_circle_outline),
                              title: Text(
                                '${complaintKindLabel(l, c['kind'] as String? ?? '')} · '
                                '${c['status'] == 'open' ? l.open : l.resolved}',
                              ),
                              subtitle: Text(
                                [
                                  c['date'],
                                  if (c['lot_code'] != null) c['lot_code'],
                                  if ((c['details'] as String? ?? '').isNotEmpty) c['details'],
                                  if ((c['resolution'] as String? ?? '').isNotEmpty) '→ ${c['resolution']}',
                                ].join(' · '),
                              ),
                              onTap: canEdit
                                  ? () async {
                                      if (await _complaint(context, ref, lines, c)) reload();
                                    }
                                  : null,
                              trailing: ref.watch(canProvider('sales.delete'))
                                  ? IconButton(
                                      key: Key('complaint-delete-${c['id']}'),
                                      tooltip: l.deleteComplaint,
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () async {
                                        if (!await confirmDelete(context, title: l.deleteComplaint)) return;
                                        try {
                                          await ref.read(entityApiProvider).delete('/v1/sale-complaints/${c['id']}');
                                        } catch (e) {
                                          if (context.mounted) _snack(context, e);
                                        }
                                        reload();
                                      },
                                    )
                                  : null,
                            ),
                        ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Records a return on [line], or corrects [old].
  Future<bool> _recordReturn(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> line,
    bool seeMoney, {
    Map<String, dynamic>? old,
  }) async {
    final l = AppLocalizations.of(context);
    String num0(Object? v) => v is num && v != 0 ? fmtQty(v) : '';
    final qty = TextEditingController(text: num0(old?['qty']));
    final credit = TextEditingController(text: num0(old?['credit']));
    final reason = TextEditingController(text: old?['reason'] as String? ?? '');
    final refundRef = TextEditingController();
    var restock = old?['restock'] != false;
    final hadRefund = (old?['refund'] as num? ?? 0) > 0;
    var refund = hadRefund;
    var date = old?['date'] as String?;
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, set) => AlertDialog(
          title: Text('${old == null ? l.recordReturn : l.editReturn}: ${line['lot_code'] ?? ''}'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('return-qty'),
                controller: qty,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: l.quantity, suffixText: line['unit'] as String?, errorText: err),
              ),
              if (seeMoney)
                TextField(
                  key: const Key('return-credit'),
                  controller: credit,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: l.credit, helperText: l.creditHint, helperMaxLines: 3),
                ),
              if (seeMoney)
                SwitchListTile(
                  key: const Key('return-refund'),
                  contentPadding: EdgeInsets.zero,
                  value: refund,
                  title: Text(l.refundPaid),
                  onChanged: (v) => set(() => refund = v),
                ),
              if (seeMoney && refund && !hadRefund)
                TextField(
                  key: const Key('return-refund-ref'),
                  controller: refundRef,
                  maxLength: 120,
                  decoration: InputDecoration(labelText: l.refundRef),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: restock,
                title: Text(l.backInStore),
                subtitle: Text(restock ? l.backInStoreHint : l.writtenOff),
                onChanged: (v) => set(() => restock = v),
              ),
              if (old != null)
                DateTile(
                  label: l.date,
                  value: DateTime.tryParse(date ?? ''),
                  onPick: (d) => set(() => date = ymd(d)),
                ),
              TextField(
                key: const Key('return-reason'),
                controller: reason,
                maxLength: 500,
                decoration: InputDecoration(labelText: l.reasonNoNames),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
            FilledButton(
              key: const Key('return-save'),
              onPressed: () {
                final q = _num(qty.text);
                if (q == null || q <= 0) {
                  set(() => err = l.enterQuantity);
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
      final path = '/v1/sales/$saleId/returns';
      await ref.read(harvestRepositoryProvider).sendJson(old == null ? 'POST' : 'PATCH', old == null ? path : '$path/${old['id']}', {
        if (old == null) 'sale_line_id': line['id'],
        if (old != null) 'date': ?date,
        'qty': _num(qty.text),
        'credit': _num(credit.text) ?? 0,
        'restock': restock,
        if (old != null || reason.text.trim().isNotEmpty) 'reason': reason.text.trim(),
        // past what the buyer owes, the server pays the rest back as an outgoing payment linked to this return
        // (a correction keeps how the refund was paid)
        if (refund && !hadRefund) 'refund': {if (refundRef.text.trim().isNotEmpty) 'ref': refundRef.text.trim()},
      });
      return true;
    } catch (e) {
      if (context.mounted) _snack(context, e);
      return false;
    }
  }

  Future<bool> _complaint(
    BuildContext context,
    WidgetRef ref,
    List<Map<String, dynamic>> lines,
    Map<String, dynamic>? c,
  ) async {
    final l = AppLocalizations.of(context);
    var kind = c?['kind'] as String? ?? 'quality';
    String? lot = c?['lot_id'] as String?;
    var resolved = c?['status'] == 'resolved';
    final details = TextEditingController(text: c?['details'] as String? ?? '');
    final resolution = TextEditingController(text: c?['resolution'] as String? ?? '');
    final lots = {for (final x in lines) x['lot_id'] as String: x['lot_code'] as String? ?? ''};
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, set) => AlertDialog(
          title: Text(c == null ? l.addComplaint : l.complaint),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                key: const Key('complaint-kind'),
                initialValue: kind,
                isExpanded: true,
                decoration: InputDecoration(labelText: l.kind),
                items: [
                  for (final k in complaintKinds) DropdownMenuItem(value: k, child: Text(complaintKindLabel(l, k))),
                ],
                onChanged: (v) => set(() => kind = v ?? kind),
              ),
              if (lots.length > 1)
                DropdownButtonFormField<String?>(
                  initialValue: lot,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: l.lot),
                  items: [
                    DropdownMenuItem(value: null, child: Text(l.wholeSale)),
                    for (final e in lots.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: (v) => set(() => lot = v),
                ),
              TextField(
                key: const Key('complaint-details'),
                controller: details,
                maxLength: 2000,
                maxLines: 3,
                minLines: 1,
                decoration: InputDecoration(labelText: l.detailsNoNames),
              ),
              if (c != null) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: resolved,
                  title: Text(l.resolved),
                  onChanged: (v) => set(() => resolved = v),
                ),
                TextField(
                  key: const Key('complaint-resolution'),
                  controller: resolution,
                  maxLength: 2000,
                  decoration: InputDecoration(labelText: l.resolution),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
            FilledButton(
              key: const Key('complaint-save'),
              onPressed: () => Navigator.of(dc).pop(true),
              child: Text(l.save),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return false;
    final repo = ref.read(harvestRepositoryProvider);
    try {
      if (c == null) {
        await repo.sendJson('POST', '/v1/sale-complaints', {
          'sale_id': saleId,
          'kind': kind,
          'lot_id': lot ?? (lots.length == 1 ? lots.keys.first : null),
          'details': details.text.trim(),
        });
      } else {
        await repo.sendJson('PATCH', '/v1/sale-complaints/${c['id']}', {
          'kind': kind,
          'lot_id': lot,
          'details': details.text.trim(),
          'status': resolved ? 'resolved' : 'open',
          'resolution': resolution.text.trim(),
          'version': c['version'],
        });
      }
      return true;
    } catch (e) {
      if (context.mounted) _snack(context, e);
      return false;
    }
  }
}

/// The sale's trips (M13-B4): each opens its trip page; "Plan a trip" opens the trip form with the sale's lines.
List<Widget> _tripsSection(BuildContext context, WidgetRef ref, Map<String, dynamic> s, VoidCallback reload) {
  final l = AppLocalizations.of(context);
  if (!ref.watch(canProvider('trips.view'))) return const [];
  final trips = ((s['trips'] as List?) ?? const []).cast<Map<String, dynamic>>();
  final status = s['status'] as String? ?? '';
  final canPlan = ref.watch(canProvider('trips.create')) && (status == 'confirmed' || status == 'paid');
  return [
    ListTile(
      title: Text(l.trips, style: Theme.of(context).textTheme.titleMedium),
      trailing: canPlan
          ? TextButton.icon(
              key: const Key('sale-plan-trip'),
              icon: const Icon(Icons.local_shipping_outlined),
              label: Text(l.trip_plan),
              onPressed: () async {
                final id = await context.push<String>('/more/buying/trip-form?sale=${s['id']}');
                if (id != null && context.mounted) await context.push<void>('/more/buying/trip/$id');
                reload();
              },
            )
          : null,
    ),
    for (final t in trips)
      ListTile(
        key: Key('sale-trip-${t['id']}'),
        leading: Icon(t['cold_excursion'] == true ? Icons.thermostat : Icons.local_shipping_outlined),
        title: Text('${t['code']}'),
        subtitle: Text(
          [
            tripStatusText(l, '${t['status']}'),
            if (t['cold_excursion'] == true) l.trip_excursionFlag,
          ].join(' · '),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push<void>('/more/buying/trip/${t['id']}'),
      ),
  ];
}
