// Journey: stock and sprays (M4). Item added in the Store, a storekeeper's purchase waits for approval, the owner
// approves and receives it; a spray uses 10 l at FIFO and its PHI blocks a harvest (API and UI); a spray recorded in
// the UI copies the label PHI, ticking it done asks for PPE.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> stockSprayJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org, farm › field › plot, storekeeper (API)');
  final o = await newOrg('e2estock');
  final a = o.api;
  final s = await o.structure(run);
  final typeId = await o.activityTypes();
  final (skUser, _) = await o.member('Sanjay', 'sanjay', 'Storekeeper');
  await startAs(t, o.owner);

  step('stock UI: add item');
  await openStore(t);
  await pumpUntil(t, find.byKey(const Key('stock-add-item')));
  await settle(t);
  await t.tap(find.byKey(const Key('stock-add-item')));
  await pumpUntil(t, find.byKey(const Key('item-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('item-name')), 'Spraymax $run');
  await t.tap(find.byKey(const Key('item-category')));
  await pumpUntil(t, find.text('Pesticide'));
  await t.tap(find.text('Pesticide').last);
  await settle(t);
  await t.tap(find.text('kg').last); // unit picker
  await pumpUntil(t, find.text('l'));
  await t.tap(find.text('l').last);
  await settle(t);
  await t.tap(find.byKey(const Key('item-save')));
  await pumpUntil(t, find.text('Spraymax $run'));
  expect(find.text('0 l in stock'), findsOneWidget);
  final (_, items) = await a.call('GET', '/v1/items?q=${Uri.encodeQueryComponent('Spraymax $run')}');
  final itemId = ((items['items'] as List).single as Map)['id'] as String;

  step('API approvals on + storekeeper purchase');
  // approvals on, purchase rule ≥ 10 000; the storekeeper (reports to the owner) buys 100 l @ 150 → pending
  final org = await o.get('/v1/org');
  var (st, _) = await a.call('PATCH', '/v1/org/settings', {'approval_enabled': true, 'version': org['version']});
  expect(st, 200);
  await o.post('/v1/approval-rules', {'kind': 'purchase', 'min_amount': 10000});
  final keeper = await Api.login(skUser, e2eNewPassword);
  final (st7, purchase) = await keeper.call('POST', '/v1/purchases', {
    'submit': true,
    'lines': [
      {'item_id': itemId, 'qty': 100, 'price': 150},
    ],
  });
  expect(st7, 201, reason: '$purchase');
  expect(purchase['status'], 'pending');
  (st, _) = await keeper.call('POST', '/v1/purchases/${purchase['id']}/receive', {});
  expect(st, 409, reason: 'cannot receive before approval');

  step('approvals UI: owner approves');
  await goMore(t, 'more-approvals');
  await pumpUntil(t, find.textContaining('Requested by Sanjay'));
  await t.tap(find.byKey(Key('approve-${purchase['approval_id']}')));
  await pumpUntil(t, find.text('Nothing waiting for you'));
  expect((await o.get('/v1/purchases/${purchase['id']}'))['status'], 'approved');

  step('stock UI: receive purchase');
  await openStore(t);
  await pumpUntil(t, find.text('Purchases'));
  await settle(t);
  await t.ensureVisible(find.text('Purchases'));
  await settle(t);
  await t.tap(find.text('Purchases'));
  await pumpUntil(t, find.byKey(Key('receive-${purchase['id']}')));
  await settle(t);
  await t.tap(find.byKey(Key('receive-${purchase['id']}')));
  await pumpUntil(t, find.textContaining('Received'));
  await t.ensureVisible(find.text('Items'));
  await settle(t);
  await t.tap(find.text('Items'));
  await pumpUntil(t, find.text('100 l in stock'));

  step('API spray with input + PHI blocks harvest');
  final cat = await o.post('/v1/catalog', {
    'kind': 'pesticide',
    'name': 'E2E-phi $run',
    'attrs': {'phi_days': 7, 'rei_hours': 24},
  });
  final spray = await o.post('/v1/activities', {
    'field_id': s.field['id'],
    'type': typeId('spray'),
    'title': 'PHI spray $run',
    'chem': {'product_id': cat['id']},
  });
  await o.post('/v1/activity-inputs/${spray['id']}', {'item_id': itemId, 'qty': 10});
  final (st9, sprayDone) = await a.call('PATCH', '/v1/activities/${spray['id']}', {
    'status': 'done',
    'version': spray['version'],
    'chem': {'product_id': cat['id'], 'ppe_confirmed': true},
  });
  expect(st9, 200, reason: '$sprayDone');
  final inputs = await o.get('/v1/activity-inputs/${spray['id']}');
  expect(((inputs['items'] as List).single as Map)['cost'], 1500, reason: '10 l × 150 FIFO');
  final (st10, harvest) = await a.call('POST', '/v1/activities', {
    'plot_id': s.plot['id'],
    'type': typeId('harvest'),
    'due_at': DateTime.now().toUtc().add(const Duration(days: 2)).toIso8601String(),
  });
  expect(st10, 422, reason: '$harvest');
  expect((harvest['error'] as Map)['code'], 'phi_active');
  expect((harvest['error'] as Map)['message'], contains('E2E-phi $run'));

  step('stock UI shows the issue');
  await openStore(t);
  await pumpUntil(t, find.text('90 l in stock'));

  step('record a spray in the UI');
  Future<void> openRecord(String type) async {
    await popAll(t);
    await t.tap(find.text('Today').last);
    await pumpUntil(t, find.byKey(const Key('record')));
    await settle(t);
    await noSnackBar(t);
    // A tap during a closing dialog's animation (e.g. the PPE prompt) can be swallowed: retry a few times.
    for (var i = 0; i < 4 && find.byKey(const Key('record-activity')).evaluate().isEmpty; i++) {
      await t.tap(find.byKey(const Key('record')));
      for (var j = 0; j < 15 && find.byKey(const Key('record-activity')).evaluate().isEmpty; j++) {
        await t.pump(const Duration(milliseconds: 200));
      }
    }
    await pumpUntil(t, find.byKey(const Key('record-activity')));
    await t.tap(find.byKey(const Key('record-activity')));
    await pumpUntil(t, find.byKey(const Key('record-place')));
    await t.pump(const Duration(seconds: 2));
    await settle(t);
    await t.tap(find.byKey(const Key('record-place')));
    await pumpUntil(t, find.textContaining('Field $run › P1'));
    await t.tap(find.textContaining('Field $run › P1').last);
    await settle(t);
    await t.tap(find.byKey(const Key('record-type')));
    await pumpUntil(t, find.text(type));
    await t.ensureVisible(find.text(type).last); // the type menu scrolls on a phone
    await settle(t);
    await t.tap(find.text(type).last);
    await settle(t);
  }

  await openRecord('Spray');
  await pumpUntil(t, find.byKey(const Key('record-product')));
  await t.tap(find.byKey(const Key('record-product')));
  await pumpUntil(t, find.text('E2E-phi $run'));
  await t.tap(find.text('E2E-phi $run').last);
  await settle(t);
  expect(find.textContaining('Wait 7 days before harvest'), findsOneWidget);
  await typeInto(t, find.byKey(const Key('record-dose')), '1.5');
  await typeInto(t, find.byKey(const Key('record-title')), 'UI spray $run');
  await t.tap(find.byKey(const Key('record-save')));
  await pumpUntil(t, find.text('UI spray $run'));
  final uiSprays = await pollApi(t, a, '/v1/activities?q=${Uri.encodeQueryComponent('UI spray $run')}',
      (o) => (o['items'] as List).isNotEmpty, 'UI spray'); // the row shows from the Outbox first
  final uiSpray = (uiSprays['items'] as List).single as Map;
  expect((uiSpray['chem'] as Map)['product_id'], cat['id']);
  expect((uiSpray['chem'] as Map)['phi_days'], 7, reason: 'label PHI copied by the server');

  step('tick spray done: PPE prompt');
  await noSnackBar(t);
  await t.scrollUntilVisible(find.byKey(Key('done-${uiSpray['id']}')), 150, scrollable: find.byType(Scrollable).first);
  await settle(t);
  await t.tap(find.byKey(Key('done-${uiSpray['id']}')));
  await pumpUntil(t, find.byKey(const Key('ppe-yes')));
  await t.tap(find.byKey(const Key('ppe-yes')));
  await settle(t);
  final sprayed = await o.get('/v1/activities/${uiSpray['id']}');
  expect(sprayed['status'], 'done');
  expect((sprayed['chem'] as Map)['ppe_confirmed'], true);

  step('harvest in UI refused inside PHI');
  await openRecord('Harvest');
  await typeInto(t, find.byKey(const Key('record-title')), 'Pick P1 $run');
  await t.tap(find.byKey(const Key('record-save')));
  await pumpUntil(t, find.textContaining('waiting period (PHI)'));
  expect(find.byKey(const Key('record-save')), findsOneWidget, reason: 'the form stays open to change the date');
  final picks = await o.get('/v1/activities?q=${Uri.encodeQueryComponent('Pick P1 $run')}');
  expect(picks['items'], isEmpty);
}
