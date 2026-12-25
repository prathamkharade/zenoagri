import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/paged_list_view.dart' show ContentWidth, EmptyState;
import '../data/harvest_repository.dart';
import 'harvest_page.dart' show fmtQty, lotStatusLabel;

final _recallProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>(
  (ref, lot) => ref.read(harvestRepositoryProvider).getJson('/v1/recall?lot_id=$lot'),
);

/// Recall of a lot (GET /v1/recall): that lot and every lot split from it, what is still in store and the buyers who
/// got it, so they can be called. Online; the last answer per lot is kept for offline reading.
class RecallPage extends ConsumerWidget {
  const RecallPage({super.key, required this.lotId, this.code});
  final String lotId;
  final String? code;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(code == null ? l.recall : l.recallOf(code!))),
      body: ContentWidth(
        child: ListView(
          key: const Key('recall-list'),
          padding: const EdgeInsets.all(Tokens.md),
          children: [
            Text(l.recallHelp, style: Theme.of(context).textTheme.bodySmall),
            switch (ref.watch(_recallProvider(lotId))) {
              AsyncValue(:final value?) => _Result(value),
              AsyncError(:final error) => EmptyState(icon: Icons.cloud_off_outlined, title: ApiException.from(error).message),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ],
        ),
      ),
    );
  }
}

class _Result extends StatelessWidget {
  const _Result(this.d);
  final Map<String, dynamic> d;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final lots = ((d['lots'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final buyers = ((d['buyers'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final unit = lots.isEmpty ? '' : (lots.first['unit'] as String? ?? '');
    final head = Theme.of(context).textTheme.titleMedium;
    if (lots.isEmpty) return EmptyState(icon: Icons.inventory_2_outlined, title: l.recallNoLots);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: ListTile(
            key: const Key('recall-summary'),
            leading: const Icon(Icons.warehouse_outlined),
            title: Text(l.recallInStore('${fmtQty(d['in_store'] as num?)} $unit'.trim())),
            subtitle: Text(l.recallCounts(lots.length, buyers.length)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: Tokens.md),
          child: Text(l.lots, style: head),
        ),
        for (final x in lots)
          ListTile(
            key: Key('recall-lot-${x['code']}'),
            contentPadding: EdgeInsets.zero,
            leading: Icon(x['cold_excursion'] == true ? Icons.thermostat : Icons.inventory_outlined),
            title: Text('${x['code'] ?? ''} · ${x['date'] ?? ''}'),
            subtitle: Text(
              [
                l.lotLeft(fmtQty(x['qty_left'] as num?), fmtQty(x['qty'] as num?), x['unit'] as String? ?? ''),
                lotStatusLabel(l, x['status'] as String? ?? ''),
                if (x['cold_excursion'] == true) l.trip_excursionFlag,
              ].join(' · '),
            ),
            onTap: () => context.push('/more/sales/lot/${x['id']}?code=${Uri.encodeComponent('${x['code']}')}'),
          ),
        Padding(
          padding: const EdgeInsets.only(top: Tokens.md),
          child: Text(l.recallBuyers, style: head),
        ),
        if (buyers.isEmpty) Text(l.recallNoBuyers),
        for (final b in buyers)
          Card(
            child: ExpansionTile(
              key: Key('recall-buyer-${b['party_name']}'),
              leading: const Icon(Icons.person_outline),
              title: Text((b['party_name'] as String?)?.isNotEmpty == true ? b['party_name'] as String : l.walkIn),
              subtitle: Text('${fmtQty(b['qty'] as num?)} $unit'.trim()),
              children: [
                for (final s in ((b['sales'] as List?) ?? const []).cast<Map<String, dynamic>>())
                  ListTile(
                    dense: true,
                    title: Text('${s['date'] ?? ''} · ${s['lot_code'] ?? ''}'),
                    trailing: Text(fmtQty(s['qty'] as num?)),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
