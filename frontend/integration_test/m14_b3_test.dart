// M14-B3 end-to-end: the new homes. Harvest → sale from More › Harvest & sales; issue stock and buy it from the
// Store tab (Items · Purchases only); an RFQ from More › RFQs & quotes (its own screen, no tab bar).
// Self-contained: its own farm (by API), the owner signs in through the UI.
// Run alone (~2 min after the build):
//   E2E_TEST=m14_b3 bash tool/e2e_android.sh
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'e2e_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('M14-B3: Store, Harvest & sales, Buying & transport', (t) => runE2E(t, flow));
}

Future<void> flow(WidgetTester t) async {
  final run = DateTime.now().millisecondsSinceEpoch % 100000000;
  await startApp();

  step('setup: farm, field + plot, a buyer, a supplier, an item with 20 kg (API); sign in (UI)');
  final admin = await Api.loginAdmin();
  final (_, regions) = await admin.call('GET', '/v1/ref/regions?country=IN');
  final mh = (regions['items'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['name'] == 'Maharashtra');
  final (stO, org) = await admin.call('POST', '/v1/admin/orgs', {
    'code': 'e2estore$run',
    'name': 'E2E store $run',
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
  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body) async {
    final (st, r) = await a.call('POST', path, body);
    expect(st, 201, reason: '$path $r');
    return r;
  }

  final farm = await post('/v1/farms', {'name': 'Store farm'});
  final block = await post('/v1/blocks', {'farm_id': farm['id'], 'name': 'North'});
  final field = await post('/v1/fields', {'block_id': block['id'], 'name': 'East $run'});
  await post('/v1/plots', {'field_id': field['id'], 'name': 'P1'});
  await post('/v1/parties', {'kind': 'buyer', 'name': 'Mandi $run', 'credit_days': 0});
  final sup = await post('/v1/parties', {'kind': 'supplier', 'name': 'Agro $run'});
  final (_, icats) = await a.call('GET', '/v1/ref/lookups/item_category');
  final item = await post('/v1/items', {
    'name': 'Urea $run',
    'category': ((icats['items'] as List).first as Map)['id'],
    'unit': 'kg',
  });
  await post('/v1/stock-moves', {'item_id': item['id'], 'kind': 'purchase_in', 'qty': 20});

  await signIn(t, owner['username'] as String, e2eNewPassword);
  await pumpUntil(t, find.text('More'));
  await settle(t);

  Future<void> tapKey(Key k) async {
    await pumpUntil(t, find.byKey(k));
    await t.ensureVisible(find.byKey(k));
    await settle(t);
    await t.tap(find.byKey(k));
    await settle(t);
  }

  Future<void> pick(Key field, String option) async {
    await tapKey(field);
    await pumpUntil(t, find.textContaining(option).last);
    await t.tap(find.textContaining(option).last);
    await settle(t);
  }

  Future<List<Map<String, dynamic>>> waitFor(String path, bool Function(Map<String, dynamic>) ok) async {
    for (var i = 0; i < 50; i++) {
      await t.pump(const Duration(milliseconds: 200));
      final (_, r) = await a.call('GET', path);
      final hits = (r['items'] as List? ?? const []).cast<Map<String, dynamic>>().where(ok).toList();
      if (hits.isNotEmpty) return hits;
    }
    throw TestFailure('nothing at $path');
  }

  List<String> tabLabels() => [for (final w in t.widgetList<Tab>(find.byType(Tab))) w.text ?? ''];

  // ===== Harvest & sales (More)
  step('More › Harvest & sales: record a 40 kg harvest');
  await goMore(t, 'more-harvest');
  await tapKey(const Key('harvest-record'));
  await pumpUntil(t, find.byKey(const Key('lot-place')));
  await t.pump(const Duration(seconds: 1));
  await pick(const Key('lot-place'), 'East $run › P1');
  await t.enterText(find.byKey(const Key('lot-qty')), '40');
  await tapKey(const Key('lot-save'));
  final lot = (await waitFor('/v1/lots', (x) => x['qty'] == 40)).single;
  await pumpUntil(t, find.byKey(Key('lot-${lot['code']}')));

  step('More › Harvest & sales: sell 10 kg of the lot');
  await t.tap(find.descendant(of: find.byType(TabBar), matching: find.text('Sales')));
  await settle(t);
  await tapKey(const Key('harvest-new-sale'));
  await pumpUntil(t, find.byKey(const Key('sale-qty')));
  await settle(t);
  await t.enterText(find.byKey(const Key('sale-qty')), '10');
  await t.enterText(find.byKey(const Key('sale-price')), '25');
  await tapKey(const Key('sale-save'));
  await waitFor('/v1/sales', (x) => (x['lines'] as List? ?? const []).isNotEmpty);

  // ===== Store: Items · Purchases only
  step('Store: two tabs, Items and Purchases; take 5 kg of urea out for use');
  await openStore(t, ready: Key('item-${item['id']}'));
  expect(tabLabels(), ['Items', 'Purchases']);
  await tapKey(Key('item-${item['id']}'));
  await tapKey(const Key('item-move'));
  await pumpUntil(t, find.byKey(const Key('move-qty')));
  expect(find.text('Take out for use'), findsOneWidget, reason: 'issue is the default kind');
  await t.enterText(find.byKey(const Key('move-qty')), '5');
  await tapKey(const Key('move-save'));
  await pumpUntil(t, find.textContaining('15 kg'));
  final (_, itemNow) = await a.call('GET', '/v1/items/${item['id']}');
  expect(itemNow['balance'], 15, reason: '$itemNow');

  step('Store: the entry was 5 instead of 8: edit it, then delete it');
  final (_, ms) = await a.call('GET', '/v1/stock-moves?filter[item_id]=${item['id']}&filter[kind]=issue');
  final entry = ((ms['items'] as List).single as Map)['id'];
  await tapKey(Key('entry-$entry'));
  await pumpUntil(t, find.byKey(const Key('move-qty')));
  await t.enterText(find.byKey(const Key('move-qty')), '8');
  await tapKey(const Key('move-save'));
  await pumpUntil(t, find.textContaining('12 kg'));
  await tapKey(Key('entry-menu-$entry'));
  await t.tap(find.text('Delete entry'));
  await settle(t);
  await tapKey(const Key('confirm-delete'));
  await pumpUntil(t, find.textContaining('20 kg'));

  step('Store › Purchases: a draft purchase of 10 kg urea from the supplier');
  await openStore(t);
  await t.tap(find.descendant(of: find.byType(TabBar), matching: find.text('Purchases')));
  await settle(t);
  await tapKey(const Key('stock-new-purchase'));
  await pumpUntil(t, find.byKey(const Key('purchase-supplier')));
  await settle(t);
  await pick(const Key('purchase-supplier'), 'Agro $run');
  await pick(const Key('purchase-line-item-0'), 'Urea $run');
  await t.enterText(find.byKey(const Key('purchase-line-qty-0')), '10');
  await t.enterText(find.byKey(const Key('purchase-line-price-0')), '30');
  await tapKey(const Key('purchase-save-draft'));
  await waitFor('/v1/purchases', (x) => x['party_id'] == sup['id']);
  await pumpUntil(t, find.text('Agro $run'));

  // ===== Buying & transport (More): RFQs & quotes is its own screen
  step('More › RFQs & quotes: no tab bar; a new RFQ to the supplier');
  await goMore(t, 'more-rfqs');
  await pumpUntil(t, find.byKey(const Key('stock-new-rfq')));
  expect(find.byType(TabBar), findsNothing);
  await tapKey(const Key('stock-new-rfq'));
  await pumpUntil(t, find.byKey(const Key('rfq-title')));
  await settle(t);
  await t.enterText(find.byKey(const Key('rfq-title')), 'Rabi urea $run');
  await pick(const Key('pc-line-item-0'), 'Urea $run');
  await t.enterText(find.byKey(const Key('pc-line-qty-0')), '10');
  await tapKey(Key('rfq-supplier-${sup['id']}'));
  await tapKey(const Key('rfq-save'));
  await pumpUntil(t, find.byKey(const Key('rfq-page')));
  await waitFor('/v1/rfqs', (x) => x['title'] == 'Rabi urea $run');
}
