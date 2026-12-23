// Journey: insights, alerts, search (M8). A crop batch on a field without area, a 100 kg lot and a 1,000 fuel
// expense (API) → Insights shows ₹10.00/kg and why yield/acre is missing; a low-stock alert is acknowledged; global
// search opens the field.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> insightsJourney(WidgetTester t) async {
  final run = runId();
  step('API crop batch on East (no area), lot, expense, low-stock item');
  final o = await newOrg('e2eins');
  final a = o.api;
  final farm = await o.post('/v1/farms', {'name': 'Home $run'});
  final block = await o.post('/v1/blocks', {'farm_id': farm['id'], 'name': 'North'});
  final east = await o.post('/v1/fields', {'block_id': block['id'], 'name': 'East $run'});
  final p2 = await o.post('/v1/plots', {'field_id': east['id'], 'name': 'P2'});
  final crops = await o.get('/v1/catalog?filter[kind]=crop&filter[status]=approved&limit=1');
  final batch = await o.post('/v1/crop-batches', {
    'farm_id': farm['id'],
    'crop_id': ((crops['items'] as List).first as Map)['id'],
    'name': 'Batch $run',
    'start_date': DateTime.now().subtract(const Duration(days: 30)).toIso8601String().substring(0, 10),
  });
  await a.call('POST', '/v1/batch-areas', {'batch_id': batch['id'], 'field_id': east['id']});
  await o.post('/v1/lots', {
    'qty': 100,
    'unit': 'kg',
    'crop_batch_id': batch['id'],
    'sources': [
      {'plot_id': p2['id']},
    ],
  });
  final cats = await o.get('/v1/ref/lookups/expense_category');
  final fuel = ((cats['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['code'] == 'fuel'))['id'];
  await o.post('/v1/expenses', {
    'date': DateTime.now().toIso8601String().substring(0, 10),
    'category': fuel,
    'amount': 1000,
    'target_type': 'crop_batch',
    'target_id': batch['id'],
  });
  final icats = await o.get('/v1/ref/lookups/item_category');
  await o.post('/v1/items', {
    'name': 'Low $run',
    'category': ((icats['items'] as List).first as Map)['id'],
    'unit': 'kg',
    'min_stock': 5,
  });
  await startAs(t, o.owner);

  step('insights UI: cost/kg and the missing-area reason');
  await openMore(t, 'more-insights', const Key('insights-recompute'));
  await t.tap(find.byKey(const Key('insights-recompute')));
  await pumpUntil(t, find.textContaining('Area of Field East $run not entered'));
  final card = find.byKey(Key('batch-Batch $run'));
  expect(
    find
        .descendant(of: card, matching: find.byKey(const Key('metric-cost_per_kg')))
        .evaluate()
        .map((e) => (e.widget as Text).data),
    ['₹10.00/kg'], // M14-B3: money metrics in the org's currency format
  );

  step('alerts UI: acknowledge low stock');
  await t.tap(find.text('Alerts'));
  await pumpUntil(t, find.byKey(const Key('alert-menu-stock_low')));
  await settle(t);
  expect(find.textContaining('Low $run: below minimum stock'), findsOneWidget);
  await t.tap(find.byKey(const Key('alert-menu-stock_low')));
  await settle(t);
  await t.tap(find.text('Seen').last);
  await pollApi(t, a, '/v1/alerts', (r) {
    final low = (r['items'] as List).cast<Map<String, dynamic>>().where((x) => x['rule'] == 'stock_low');
    return low.isNotEmpty && low.first['status'] == 'ack';
  }, 'alert acknowledged');

  step('search UI: find the field');
  await t.tap(find.byKey(const Key('insights-search')));
  await settle(t);
  await t.enterText(find.byType(TextField).last, 'East $run');
  await pumpUntil(t, find.byKey(Key('search-field-East $run')));
  await t.tap(find.byKey(Key('search-field-East $run')));
  await settle(t);
  await t.pump(const Duration(seconds: 2));
  await settle(t);
  expect(find.textContaining('Page not found'), findsNothing);
}
