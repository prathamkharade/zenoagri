// Journey: harvest, trace and sales (M6). A plot sprayed with a no-PHI product (API) is harvested in the UI, the
// lot's code typed into the scanner opens its trace with the spray, the label has a QR and Print, 20 of 50 are sold
// in the UI, and the sale line traces back to the plot and the spray (API).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> harvestSalesJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org, farm › East › P2 with a spray (API)');
  final o = await newOrg('e2elot');
  final a = o.api;
  final farm = await o.post('/v1/farms', {'name': 'Home $run'});
  final block = await o.post('/v1/blocks', {'farm_id': farm['id'], 'name': 'North'});
  final east = await o.post('/v1/fields', {'block_id': block['id'], 'name': 'East $run'});
  final p2 = await o.post('/v1/plots', {'field_id': east['id'], 'name': 'P2'});
  final typeId = await o.activityTypes();
  final spray2 = await o.post('/v1/activities', {
    'plot_id': p2['id'],
    'type': typeId('spray'),
    'title': 'East spray $run',
  });
  final (stS, _) = await a.call('PATCH', '/v1/activities/${spray2['id']}', {
    'status': 'done',
    'version': spray2['version'],
    'chem': {'ppe_confirmed': true},
  });
  expect(stS, 200);
  await startAs(t, o.owner);

  step('harvest UI: record a lot');
  await goMore(t, 'more-harvest');
  await pumpUntil(t, find.byKey(const Key('harvest-record')));
  await settle(t);
  await noSnackBar(t);
  for (var i = 0; i < 3 && find.byKey(const Key('lot-place')).evaluate().isEmpty; i++) {
    await t.tap(find.byKey(const Key('harvest-record')));
    await t.pump(const Duration(seconds: 2));
    await settle(t);
  }
  await pumpUntil(t, find.byKey(const Key('lot-place')));
  await t.pump(const Duration(seconds: 2));
  await settle(t);
  await t.tap(find.byKey(const Key('lot-place')));
  await pumpUntil(t, find.textContaining('East $run › P2'));
  await t.tap(find.textContaining('East $run › P2').last);
  await settle(t);
  await typeInto(t, find.byKey(const Key('lot-qty')), '50');
  await t.tap(find.byKey(const Key('lot-save')));
  final lots = await pollApi(t, a, '/v1/lots', (o) => (o['items'] as List).isNotEmpty, 'lot');
  final lot = (lots['items'] as List).single as Map;
  expect(lot['qty_left'], 50);
  await pumpUntil(t, find.byKey(Key('lot-${lot['code']}')));

  step('scan UI: the label code opens the lot (typed: no label in front of the emulator camera)');
  await t.tap(find.byKey(const Key('harvest-scan')));
  await pumpUntil(t, find.byKey(const Key('lot-scan-code')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('lot-scan-code')), '${lot['code']}');
  await t.tap(find.byKey(const Key('lot-scan-go')));

  step('trace UI shows the spray');
  await pumpUntil(t, find.byKey(const Key('trace-list')));
  await pumpUntil(t, find.textContaining('P2'));
  await t.scrollUntilVisible(
    find.byKey(Key('trace-spray-${spray2['id']}')),
    150,
    scrollable: find.descendant(of: find.byKey(const Key('trace-list')), matching: find.byType(Scrollable)),
  );

  step('lot label UI: QR label with a Print button');
  await t.tap(find.byKey(const Key('lot-actions')));
  await settle(t);
  await t.ensureVisible(find.text('Label').last);
  await settle(t);
  await t.tap(find.text('Label').last);
  await pumpUntil(t, find.byKey(const Key('lot-label-print')));
  expect(find.byKey(const Key('lot-qr')), findsOneWidget);
  await t.tap(find.text('Close').last); // the system print dialog itself is outside the app
  await settle(t);

  step('sales UI: sell 20 from the lot');
  await settle(t); // the lot page's route transition can still show two Back buttons
  await t.tap(find.byTooltip('Back').last);
  await pumpUntil(t, find.text('Sales'));
  await settle(t);
  await t.tap(find.text('Sales'));
  await pumpUntil(t, find.byKey(const Key('harvest-new-sale')));
  await settle(t);
  await noSnackBar(t);
  await t.tap(find.byKey(const Key('harvest-new-sale')));
  await pumpUntil(t, find.byKey(const Key('sale-qty')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('sale-qty')), '20');
  await typeInto(t, find.byKey(const Key('sale-price')), '30');
  await t.tap(find.byKey(const Key('sale-save')));
  await pumpUntil(t, find.textContaining('${lot['code']} 20'));
  final lotAfter = await o.get('/v1/lots/${lot['id']}');
  expect(lotAfter['qty_left'], 30);
  expect(lotAfter['status'], 'part_sold');

  step('API sale-line trace');
  final sales = await o.get('/v1/sales');
  final sale = (sales['items'] as List).single as Map;
  expect(sale['total'], 600);
  final line = (sale['lines'] as List).single as Map;
  final (stT, tr) = await a.call('GET', '/v1/sale-lines/${line['id']}/trace');
  expect(stT, 200, reason: '$tr');
  expect((tr['sources'] as List).map((s) => (s as Map)['plot_id']), contains(p2['id']));
  expect((tr['sprays'] as List).map((c) => (c as Map)['activity_id']), [spray2['id']]);

  step('sale UI: correct the quantity, then delete the sale; the lot gets its weight back');
  await t.tap(find.textContaining('${lot['code']} 20').first);
  await pumpUntil(t, find.byKey(const Key('sale-edit')));
  await settle(t);
  await t.tap(find.byKey(const Key('sale-edit')));
  await pumpUntil(t, find.byKey(const Key('sale-qty')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('sale-qty')), '25');
  await t.tap(find.byKey(const Key('sale-save')));
  await pollApi(t, a, '/v1/lots/${lot['id']}', (o) => o['qty_left'] == 25, 'corrected sale');
  await pumpUntil(t, find.byKey(const Key('sale-delete')));
  await settle(t);
  await t.tap(find.byKey(const Key('sale-delete')));
  await pumpUntil(t, find.byKey(const Key('confirm-ok')));
  await settle(t);
  await t.tap(find.byKey(const Key('confirm-ok')));
  await pollApi(t, a, '/v1/lots/${lot['id']}', (o) => o['qty_left'] == 50, 'deleted sale');

  step('lot UI: 5 marked spoiled, corrected to 3, then taken back (M16)');
  await popAll(t);
  await goMore(t, 'more-harvest');
  await tapKey(t, Key('lot-${lot['code']}'));
  await pumpUntil(t, find.byKey(const Key('lot-actions')));
  await settle(t);
  await t.tap(find.byKey(const Key('lot-actions')));
  await settle(t);
  await t.tap(find.text('Mark spoiled').last);
  await pumpUntil(t, find.byKey(const Key('lot-move-qty')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('lot-move-qty')), '5');
  await t.tap(find.byKey(const Key('lot-move-save')));
  await pollApi(t, a, '/v1/lots/${lot['id']}', (o) => o['qty_left'] == 45, 'spoiled');
  await pumpUntil(t, find.byKey(const Key('lot-move-menu-spoil')));
  await tapKey(t, const Key('lot-move-menu-spoil'));
  await tapKey(t, const Key('menu-edit'));
  await pumpUntil(t, find.byKey(const Key('lotmove-qty')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('lotmove-qty')), '3');
  await tapKey(t, const Key('lotmove-save'));
  await pollApi(t, a, '/v1/lots/${lot['id']}', (o) => o['qty_left'] == 47, 'corrected spoiled weight');
  await settle(t);
  await tapKey(t, const Key('lot-move-menu-spoil'));
  await tapKey(t, const Key('menu-delete'));
  await tapKey(t, const Key('confirm-ok'));
  await pollApi(t, a, '/v1/lots/${lot['id']}', (o) => o['qty_left'] == 50, 'spoiled taken back');

  step('sale UI: a return corrected, then deleted (M16)');
  final sale2 = await o.post('/v1/sales', {
    'lines': [
      {'lot_id': lot['id'], 'qty': 20, 'price': 30},
    ],
  });
  final line2 = (sale2['lines'] as List).single as Map;
  await o.post('/v1/sales/${sale2['id']}/returns', {'sale_line_id': line2['id'], 'qty': 5, 'credit': 150});
  await popAll(t);
  await goMore(t, 'more-harvest');
  await pumpUntil(t, find.text('Sales'));
  await settle(t);
  await t.tap(find.text('Sales'));
  await pumpUntil(t, find.textContaining('${lot['code']} 20'));
  await settle(t);
  await t.tap(find.textContaining('${lot['code']} 20').first);
  await pumpUntil(t, find.byKey(const Key('sale-detail')));
  await settle(t);
  final ret = find.byWidgetPredicate((w) => w.key is ValueKey && '${(w.key! as ValueKey).value}'.startsWith('return-menu-'));
  await scrollTo(t, ret);
  await t.tap(ret);
  await settle(t);
  await tapKey(t, const Key('menu-edit'));
  await pumpUntil(t, find.byKey(const Key('return-qty')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('return-qty')), '2');
  await typeInto(t, find.byKey(const Key('return-credit')), '60');
  await tapKey(t, const Key('return-save'));
  await pollApi(t, a, '/v1/sales/${sale2['id']}', (o) => o['total'] == 540, 'corrected return');
  expect((await o.get('/v1/lots/${lot['id']}'))['qty_left'], 32);
  await settle(t);
  await scrollTo(t, ret);
  await t.tap(ret);
  await settle(t);
  await tapKey(t, const Key('menu-delete'));
  await tapKey(t, const Key('confirm-ok'));
  await pollApi(t, a, '/v1/sales/${sale2['id']}', (o) => o['total'] == 600, 'deleted return');
  expect((await o.get('/v1/lots/${lot['id']}'))['qty_left'], 30);
  expect((await o.get('/v1/ledger/reports/trial-balance'))['difference'], 0);
}
