// Calculations end-to-end: one crop batch whose every number is known, so the device shows the exact results.
//   inputs: gypsum bought 10 kg at 10, then 10 kg at 20; the oldest 10 moved to another store; a done task
//           uses 10 kg → FIFO cost 100 (the moved units keep their place in the queue, not 200)
//   energy: 10 kWh on the done task, unpriced, at the org rate 8/kWh → 80; 100 kWh on a planned task → 0
//   expense on the batch 500                                   → cost 680
//   harvest 100 kg; sale 50 kg at 60 = 3000 − 300 discount − 600 credit for 10 kg back → revenue 2100
//   → cost/kg 6.80, revenue/kg 21, profit 1420; the weekly costs add up to 680; the books balance.
// Self-contained: its own farm (by API), the owner signs in through the UI. Run alone (~2 min after the build):
//   E2E_TEST=calc bash tool/e2e_android.sh
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'e2e_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Calculations: batch cost, revenue, profit, weeks and books add up', (t) => runE2E(t, flow));
}

Future<void> flow(WidgetTester t) async {
  final run = DateTime.now().millisecondsSinceEpoch % 100000000;
  String day(int ago) => DateTime.now().subtract(Duration(days: ago)).toIso8601String().substring(0, 10);
  await startApp();

  step('setup (API): farm, stores, gypsum FIFO through a transfer, tasks, expense, harvest, sale, return');
  final admin = await Api.loginAdmin();
  final (_, regions) = await admin.call('GET', '/v1/ref/regions?country=IN');
  final mh = (regions['items'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['name'] == 'Maharashtra');
  final (stO, org) = await admin.call('POST', '/v1/admin/orgs', {
    'code': 'e2ecalc$run',
    'name': 'E2E calc $run',
    'country_code': 'IN',
    'region_id': mh['id'],
    'owner': {'name': 'Owner', 'login': 'owner'},
    'age_confirmed': true,
  });
  expect(stO, 201, reason: '$org');
  final owner = (org['owner'] as Map).cast<String, dynamic>();
  final temp = await Api.login(owner['username'] as String, owner['temporary_password'] as String);
  final (stP, _) = await temp.call('POST', '/v1/auth/password/change', {
    'current_password': owner['temporary_password'],
    'new_password': e2eNewPassword,
  });
  expect(stP, 204);
  final a = await Api.login(owner['username'] as String, e2eNewPassword);

  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body, [int want = 201]) async {
    final (st, out) = await a.call('POST', path, body);
    expect(st, want, reason: '$path $out');
    return out;
  }

  Future<Map<String, dynamic>> get(String path) async {
    final (st, out) = await a.call('GET', path);
    expect(st, 200, reason: '$path $out');
    return out;
  }

  Future<String> lookup(String list, String code) async =>
      ((await get('/v1/ref/lookups/$list'))['items'] as List).cast<Map<String, dynamic>>().firstWhere(
            (x) => x['code'] == code,
          )['id']
          as String;

  final (stS, _) = await a.call('PUT', '/v1/insights/settings', {
    'costs': {'energy_rate': 8, 'machine_hours_per_year': 500},
  });
  expect(stS, 200);
  final farm = await post('/v1/farms', {'name': 'Calc farm'});
  final block = await post('/v1/blocks', {'farm_id': farm['id'], 'name': 'B1'});
  final field = await post('/v1/fields', {'block_id': block['id'], 'name': 'F1'});
  final storeA = await post('/v1/features', {
    'farm_id': farm['id'],
    'type': await lookup('feature_type', 'store'),
    'name': 'Main store',
  });
  final storeB = await post('/v1/features', {
    'farm_id': farm['id'],
    'type': await lookup('feature_type', 'shed'),
    'name': 'Field shed',
  });
  final gyp = (await post('/v1/items', {
    'name': 'Gypsum $run',
    'category': await lookup('item_category', 'fertilizer'),
    'unit': 'kg',
  }))['id'];
  for (final (qty, cost, ago) in [(10, 10, 10), (10, 20, 9)]) {
    await post('/v1/stock-moves', {
      'item_id': gyp,
      'kind': 'purchase_in',
      'qty': qty,
      'unit_cost': cost,
      'store_id': storeA['id'],
      'date': day(ago),
    });
  }
  await post('/v1/stock-moves', {
    'item_id': gyp,
    'kind': 'transfer',
    'qty': 10,
    'store_id': storeA['id'],
    'to_store_id': storeB['id'],
    'date': day(8),
  });

  final crops = await get('/v1/catalog?filter[kind]=crop&filter[status]=approved&limit=1');
  final batch = await post('/v1/crop-batches', {
    'farm_id': farm['id'],
    'crop_id': ((crops['items'] as List).first as Map)['id'],
    'name': 'Calc $run',
    'start_date': day(30),
  });
  final bid = batch['id'] as String;
  await post('/v1/batch-areas', {'batch_id': bid, 'field_id': field['id']});
  final type = await lookup('activity_type', 'fertiliser');
  final done = await post('/v1/activities', {
    'field_id': field['id'],
    'crop_batch_id': bid,
    'type': type,
    'title': 'Gypsum',
  });
  await post('/v1/activity-inputs/${done['id']}', {'item_id': gyp, 'qty': 10, 'unit': 'kg'});
  await post('/v1/activity-lines/${done['id']}/resources', {'kind': 'energy', 'qty': 10, 'unit': 'kwh'});
  final cur = await get('/v1/activities/${done['id']}');
  final (stD, d) = await a.call('PATCH', '/v1/activities/${done['id']}', {'status': 'done', 'version': cur['version']});
  expect(stD, 200, reason: '$d');
  final planned = await post('/v1/activities', {
    'field_id': field['id'],
    'crop_batch_id': bid,
    'type': type,
    'title': 'Planned pumping',
  });
  await post('/v1/activity-lines/${planned['id']}/resources', {'kind': 'energy', 'qty': 100, 'unit': 'kwh'});
  await post('/v1/expenses', {
    'date': day(0),
    'category': await lookup('expense_category', 'fuel'),
    'amount': 500,
    'target_type': 'crop_batch',
    'target_id': bid,
  });
  final lot = await post('/v1/lots', {
    'qty': 100,
    'unit': 'kg',
    'crop_batch_id': bid,
    'sources': [
      {'field_id': field['id']},
    ],
  });
  final buyer = await post('/v1/parties', {'kind': 'buyer', 'name': 'Mandi $run', 'credit_days': 0});
  final sale = await post('/v1/sales', {
    'party_id': buyer['id'],
    'discount': 300,
    'lines': [
      {'lot_id': lot['id'], 'qty': 50, 'price': 60},
    ],
  });
  expect(sale['total'], 2700, reason: '$sale');
  final line = ((sale['lines'] as List).first as Map)['id'];
  final ret = await post('/v1/sales/${sale['id']}/returns', {'sale_line_id': line, 'qty': 10, 'credit': 600});
  expect(ret['total'], 2100, reason: '$ret');

  // API cross-checks: the FIFO issue, the batch metrics and the weekly costs agree with each other
  final moves = await get('/v1/stock-moves?filter[kind]=issue&filter[item_id]=$gyp');
  expect(((moves['items'] as List).single as Map)['unit_cost'], 10, reason: 'oldest units first: $moves');
  final m = await get('/v1/insights/batches/$bid');
  num metric(String k) =>
      ((m['metrics'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['key'] == k))['value'] as num;
  expect(metric('cost'), 680, reason: '$m');
  expect(metric('revenue'), 2100);
  expect(metric('profit'), 1420);
  expect(metric('energy_kwh'), 10, reason: 'the planned task does not count');
  final weeks = await get('/v1/insights/batches/$bid/weeks');
  expect((weeks['items'] as List).fold<num>(0, (s, w) => s + ((w as Map)['cost'] as num)), 680, reason: '$weeks');

  await signIn(t, owner['username'] as String, e2eNewPassword);
  await pumpUntil(t, find.text('More'));
  await settle(t);

  // ===== Insights card: the numbers the farmer sees
  step('insights UI: cost/kg 6.80, revenue/kg 21, profit 1420');
  await t.tap(find.text('More').last);
  await settle(t);
  await revealMore(t, 'more-insights');
  await t.tap(find.byKey(const Key('more-insights')));
  await pumpUntil(t, find.byKey(const Key('insights-recompute')));
  await settle(t);
  await t.tap(find.byKey(const Key('insights-recompute')));
  final card = find.byKey(Key('batch-Calc $run'));
  await pumpUntil(t, card);
  await settle(t);
  String shown(String k) =>
      (find.descendant(of: card, matching: find.byKey(Key('metric-$k'))).evaluate().single.widget as Text).data!;
  expect(shown('yield_kg'), '100 kg');
  expect(shown('cost_per_kg'), '₹6.80/kg'); // M14-B3: money in the org's currency format
  expect(shown('revenue_per_kg'), '₹21.00/kg');
  expect(shown('profit'), '₹1,420');
  while (find.byTooltip('Back').evaluate().isNotEmpty) {
    await t.tap(find.byTooltip('Back').last);
    await settle(t);
  }

  // ===== the books: every posting above (purchases, issue, expense, sale, discount, return) still balances
  step('books UI: trial balance balanced');
  await t.tap(find.text('Money').last);
  await settle(t);
  await pumpUntil(t, find.byKey(const Key('money-books')));
  await t.ensureVisible(find.byKey(const Key('money-books')));
  await settle(t);
  await t.tap(find.byKey(const Key('money-books')));
  await pumpUntil(t, find.byKey(const Key('books-difference')));
  expect(
    find.descendant(of: find.byKey(const Key('books-difference')), matching: find.text('Balanced')),
    findsOneWidget,
  );
  final tb = await get('/v1/ledger/reports/trial-balance');
  expect(tb['difference'], 0, reason: '$tb');
}
