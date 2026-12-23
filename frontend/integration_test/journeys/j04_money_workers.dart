// Journey: workers and their money (M5). A worker added in Money, advance 5000 then 2000 paid back (balance 3000,
// both ledger rows kept), attendance marked present.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> moneyWorkersJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org (API)');
  final o = await newOrg('e2ewage');
  await startAs(t, o.owner);

  step('money UI: add worker');
  await goTab(t, 'Money');
  await pumpUntil(t, find.byKey(const Key('money-add-worker')));
  await settle(t);
  await t.tap(find.byKey(const Key('money-add-worker')));
  await pumpUntil(t, find.byKey(const Key('worker-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('worker-name')), 'Ramesh $run');
  await typeInto(t, find.byKey(const Key('worker-wage')), '400');
  await t.tap(find.byKey(const Key('worker-save')));
  await pumpUntil(t, find.text('Ramesh $run'));

  step('money UI: give 5000, received 2000');
  Future<void> money(String button, String amount, String shows) async {
    await t.tap(find.byKey(Key(button)));
    await pumpUntil(t, find.byKey(const Key('money-amount')));
    await settle(t);
    await typeInto(t, find.byKey(const Key('money-amount')), amount);
    await t.tap(find.byKey(const Key('money-save')));
    await pumpUntil(t, find.textContaining(shows));
    await settle(t);
  }

  await t.tap(find.text('Ramesh $run'));
  await pumpUntil(t, find.byKey(const Key('ledger-give')));
  await settle(t);
  await money('ledger-give', '5000', 'Advance');
  await money('ledger-received', '2000', 'Paid back');
  await pumpUntil(t, find.textContaining('3,000'));
  expect(find.textContaining('Owes'), findsOneWidget);
  final people = await o.get('/v1/people?q=${Uri.encodeQueryComponent('Ramesh $run')}');
  final ramesh = (people['items'] as List).single as Map;
  expect(ramesh['balance'], 3000);
  final ledger = await o.get('/v1/worker-ledger?filter[person_id]=${ramesh['id']}');
  expect((ledger['items'] as List).length, 2, reason: 'both entries kept');

  step('money UI: attendance');
  await t.tap(find.byTooltip('Back'));
  await pumpUntil(t, find.text('Attendance'));
  await settle(t);
  await t.tap(find.text('Attendance'));
  await pumpUntil(t, find.byKey(Key('att-Ramesh $run-present')));
  await settle(t);
  await t.tap(find.byKey(Key('att-Ramesh $run-present')));
  await settle(t);
  await t.tap(find.byKey(const Key('att-save')));
  await pumpUntil(t, find.text('Attendance saved'));
  final att = await o.get('/v1/attendance?filter[person_id]=${ramesh['id']}');
  expect(((att['items'] as List).single as Map)['status'], 'present');
}
