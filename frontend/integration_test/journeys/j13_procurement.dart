// Journey: procurement (M13-B3). A request becomes an RFQ to three suppliers in the UI, two quotes by API and one
// typed, the lowest landed cost awarded → PO; 6 of 10 received on time in the UI, the rest a week late → the
// supplier's on-time score drops; the books stay balanced.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> procurementJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org and a stock item (API)');
  final o = await newOrg('e2eproc');
  final a = o.api;
  final icats = await o.get('/v1/ref/lookups/item_category');
  final item = await o.post('/v1/items',
      {'name': 'Spraymax $run', 'category': ((icats['items'] as List).first as Map)['id'], 'unit': 'l'});
  final itemId = item['id'] as String;
  await startAs(t, o.owner);

  step('procurement UI: a request → RFQ to three suppliers');
  final sups = <Map<String, dynamic>>[];
  for (final n in ['A', 'B', 'C']) {
    final (stS, s) = await a.call('POST', '/v1/parties', {'kind': 'supplier', 'name': 'Supplier $n $run'});
    expect(stS, 201, reason: '$s');
    sups.add(s);
  }
  final (stPr, pr) = await a.call('POST', '/v1/purchase-requests', {
    'lines': [
      {'item_id': itemId, 'qty': 10},
    ],
  });
  expect(stPr, 201, reason: '$pr');
  await goMore(t, 'more-requests'); // M14-B3: Purchase requests is its own More entry
  await tapKey(t, Key('request-rfq-${pr['id']}'));
  await pumpUntil(t, find.byKey(const Key('rfq-save')));
  for (final s in sups) {
    await tapKey(t, Key('rfq-supplier-${s['id']}'));
  }
  await tapKey(t, const Key('rfq-save'));
  await pumpUntil(t, find.byKey(const Key('rfq-page')));
  final (_, rfqs) = await a.call('GET', '/v1/rfqs?filter[request_id]=${pr['id']}');
  final rfq = (rfqs['items'] as List).single as Map<String, dynamic>;
  expect(rfq['parties'], 3);
  final (_, rfqFull) = await a.call('GET', '/v1/rfqs/${rfq['id']}');
  final rfqLine = ((rfqFull['lines'] as List).single as Map)['id'];
  for (final (s, price, freight) in [(sups[0], 160, 0), (sups[1], 152, 100)]) {
    final (stQ, q) = await a.call('POST', '/v1/quotes', {
      'rfq_id': rfq['id'], 'party_id': s['id'], 'delivery_days': 0, 'freight': freight,
      'lines': [
        {'rfq_line_id': rfqLine, 'price': price},
      ],
    });
    expect(stQ, 201, reason: '$q');
  }
  await goMore(t, 'more-rfqs'); // re-open the RFQ (More › RFQs & quotes): it now shows the two quotes
  await tapKey(t, Key('rfq-${rfq['id']}'));

  step('procurement UI: the third quote typed in; award the lowest landed cost → PO');
  await tapKey(t, const Key('rfq-add-quote'));
  await pumpUntil(t, find.byKey(const Key('quote-price-0')));
  await t.enterText(find.byKey(const Key('quote-price-0')), '150');
  await tapKey(t, const Key('quote-save'));
  await pollApi(t, a, '/v1/rfqs/${rfq['id']}', (o) => (o['quotes'] as List).length == 3, 'third quote saved');
  final (_, cmp) = await a.call('GET', '/v1/rfqs/${rfq['id']}');
  final lowest = (cmp['quotes'] as List).cast<Map<String, dynamic>>().firstWhere((q) => q['lowest'] == true);
  expect(lowest['party_name'], 'Supplier C $run', reason: '150 beats 160 and 152 + 100 freight');
  // the quote cards are below the comparison in a lazy list: scroll until the award button is built
  await t.scrollUntilVisible(find.byKey(Key('quote-award-Supplier C $run')), 200,
      scrollable: find.descendant(of: find.byKey(const Key('rfq-page')), matching: find.byType(Scrollable)).first);
  await settle(t);
  await tapKey(t, Key('quote-award-Supplier C $run'));
  await tapKey(t, const Key('award-ok'));
  await pumpUntil(t, find.byKey(const Key('po-receive')));
  final (_, pos) = await a.call('GET', '/v1/purchases?filter[status]=ordered');
  final po = (pos['items'] as List).cast<Map<String, dynamic>>().firstWhere((p) => p['quote_id'] == lowest['id']);
  expect(po['po_no'], startsWith('PO'));
  expect(po['total'], 1500);

  step('procurement UI: 6 of 10 received on time; the rest a week late → on-time score drops');
  await tapKey(t, const Key('po-receive'));
  await pumpUntil(t, find.byKey(const Key('grn-recv-0')));
  await t.enterText(find.byKey(const Key('grn-recv-0')), '6');
  await tapKey(t, const Key('grn-save'));
  await pollApi(t, a, '/v1/purchases/${po['id']}', (o) => (o['receipts'] as List).length == 1, 'first goods receipt');
  final late = DateTime.parse(po['expected_on'] as String).add(const Duration(days: 7));
  final lateOn = '${late.year}-${'${late.month}'.padLeft(2, '0')}-${'${late.day}'.padLeft(2, '0')}';
  final (stG, poDone) = await a.call('POST', '/v1/purchases/${po['id']}/receipts', {
    'date': lateOn,
    'lines': [
      {'purchase_line_id': ((po['lines'] as List).single as Map)['id'], 'qty_received': 4},
    ],
  });
  expect(stG, 200, reason: '$poDone');
  expect(poDone['status'], 'received');
  final (_, supC) = await a.call('GET', '/v1/parties/${lowest['party_id']}');
  expect((supC['score'] as Map)['on_time'], 3.5, reason: 'on time (5) then 7 days late (2)');
  expect((await a.call('GET', '/v1/ledger/reports/trial-balance')).$2['difference'], 0);

  step('procurement UI: a goods receipt corrected (6 → 5), then deleted: open again (M16)');
  await popAll(t);
  await goMore(t, 'more-rfqs');
  await tapKey(t, Key('rfq-${rfq['id']}'));
  await pumpUntil(t, find.byKey(const Key('rfq-delete')));
  await settle(t);
  await t.tap(find.byKey(const Key('rfq-delete')));
  await tapKey(t, const Key('confirm-ok'));
  await pumpUntil(t, find.textContaining('A purchase order was made'));
  await noSnackBar(t);
  final poTile = find.byKey(Key('rfq-po-${po['id']}'));
  await scrollTo(t, poTile);
  await t.tap(poTile);
  await pumpUntil(t, find.byKey(const Key('po-page')));
  await settle(t);
  final first = ((poDone['receipts'] as List).first as Map)['no'];
  await tapKey(t, Key('receipt-menu-$first'));
  await tapKey(t, const Key('menu-edit'));
  await pumpUntil(t, find.byKey(const Key('grn-recv-0')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('grn-recv-0')), '5');
  await tapKey(t, const Key('grn-save'));
  await pollApi(t, a, '/v1/purchases/${po['id']}', (o) => o['status'] == 'ordered', 'one short: open again');
  expect((await o.get('/v1/items/$itemId'))['balance'], 9);
  await settle(t);
  await tapKey(t, Key('receipt-menu-$first'));
  await tapKey(t, const Key('menu-delete'));
  await tapKey(t, const Key('confirm-ok'));
  await pollApi(t, a, '/v1/purchases/${po['id']}', (o) => (o['receipts'] as List).length == 1, 'receipt deleted');
  expect((await o.get('/v1/items/$itemId'))['balance'], 4);
  expect((await a.call('GET', '/v1/ledger/reports/trial-balance')).$2['difference'], 0);
  await t.pageBack(); // PO page → RFQ page
  await settle(t);
  await t.pageBack(); // → Stock
  await settle(t);
  await goTab(t, 'Today');
}
