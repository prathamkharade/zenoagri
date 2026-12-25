// Journey: workers and their money. A worker added in People & access, advance 5000 then 2000 paid back in Money
// (balance 3000), attendance marked and corrected in the calendar, an entry edited, a login given to the worker and
// deleted, then the worker deleted with their records.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> moneyWorkersJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org (API)');
  final o = await newOrg('e2ewage');
  await startAs(t, o.owner);

  Future<void> tapOn(Key k) async {
    await pumpUntil(t, find.byKey(k));
    await settle(t);
    await t.ensureVisible(find.byKey(k));
    await settle(t);
    await t.tap(find.byKey(k));
    await settle(t);
  }

  Future<void> teamTab(String tab) async {
    await goMore(t, 'more-team');
    await tapOn(Key('team-tab-$tab'));
  }

  step('team UI: add worker');
  await teamTab('workers');
  await tapOn(const Key('team-add-worker'));
  await pumpUntil(t, find.byKey(const Key('worker-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('worker-name')), 'Ramesh $run');
  await typeInto(t, find.byKey(const Key('worker-wage')), '400');
  await t.tap(find.byKey(const Key('worker-save')));
  await pumpUntil(t, find.text('Ramesh $run'));
  await goTab(t, 'Money');
  await pumpUntil(t, find.byKey(Key('worker-Ramesh $run')));
  await settle(t);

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

  await t.tap(find.byKey(Key('worker-Ramesh $run')));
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

  step('money UI: a loan dated the 1st of the month, then deleted again');
  await t.tap(find.byKey(const Key('ledger-give')));
  await pumpUntil(t, find.byKey(const Key('money-kind')));
  await settle(t);
  await t.tap(find.byKey(const Key('money-kind')));
  await settle(t);
  await t.tap(find.text('Loan').last);
  await settle(t);
  await typeInto(t, find.byKey(const Key('money-amount')), '700');
  await tapKey(t, const Key('money-date'));
  await t.tap(find.text('1').last);
  await t.tap(find.text('OK'));
  await settle(t);
  await tapKey(t, const Key('money-save'));
  final loans = await pollApi(t, o.api, '/v1/worker-ledger?filter[person_id]=${ramesh['id']}&filter[kind]=loan',
      (o) => (o['items'] as List).length == 1, 'dated loan');
  final loan = (loans['items'] as List).single as Map;
  expect('${loan['date']}', endsWith('-01'));
  await tapKey(t, Key('entry-menu-${loan['id']}'));
  await tapKey(t, const Key('menu-delete'));
  await tapKey(t, const Key('confirm-ok'));
  await pollApi(t, o.api, '/v1/people/${ramesh['id']}', (o) => o['balance'] == 3000, 'loan deleted');

  step('money UI: attendance');
  await t.tap(find.byTooltip('Back'));
  await tapKey(t, const Key('workers-take-attendance')); // M15: no Attendance button above the tabs
  await pumpUntil(t, find.byKey(Key('att-Ramesh $run-present')));
  await settle(t);
  await t.tap(find.byKey(Key('att-Ramesh $run-present')));
  await settle(t);
  await t.tap(find.byKey(const Key('att-save')));
  await pumpUntil(t, find.text('Attendance saved'));
  final att = await o.get('/v1/attendance?filter[person_id]=${ramesh['id']}');
  expect(((att['items'] as List).single as Map)['status'], 'present');

  step('team UI: the calendar shows the mark; tapping the day corrects it');
  await teamTab('attendance');
  await settle(t);
  await t.tap(find.text('Calendar'));
  await tapOn(Key('att-day-${DateTime.now().day}'));
  await tapOn(const Key('att-pick-half'));
  await pollApi(t, o.api, '/v1/attendance?filter[person_id]=${ramesh['id']}',
      (x) => ((x['items'] as List).single as Map)['status'] == 'half', 'corrected day');
  await pumpUntil(t, find.text('Days worked: 0.5'));

  step('team UI: edit a money entry');
  await teamTab('workers');
  await tapOn(Key('team-worker-Ramesh $run'));
  final advance = (ledger['items'] as List).firstWhere((x) => (x as Map)['kind'] == 'advance') as Map;
  await tapOn(Key('entry-menu-${advance['id']}'));
  await tapOn(const Key('menu-edit'));
  await pumpUntil(t, find.byKey(const Key('entry-amount')));
  await typeInto(t, find.byKey(const Key('entry-amount')), '4000');
  await tapOn(const Key('entry-save'));
  await pollApi(t, o.api, '/v1/people/${ramesh['id']}', (x) => x['balance'] == 2000, 'balance follows the edit');
  await settle(t);
  await t.tap(find.byTooltip('Back').last);

  step('team UI: the worker becomes a member, then the login is deleted');
  await teamTab('members');
  await tapOn(const Key('team-add-member'));
  await tapOn(const Key('member-worker'));
  await t.tap(find.text('Ramesh $run').last);
  await settle(t);
  await typeInto(t, find.byKey(const Key('member-login')), 'ramesh');
  await tapOn(const Key('member-role'));
  await t.tap(find.text('Field worker').last);
  await settle(t);
  await tapOn(const Key('member-age'));
  await tapOn(const Key('member-save'));
  await tapOn(const Key('member-done'));
  await tapOn(Key('member-menu-Ramesh $run'));
  await tapOn(const Key('menu-delete'));
  await tapOn(const Key('confirm-ok'));
  await pollApi(t, o.api, '/v1/people/${ramesh['id']}', (x) => x['username'] == null, 'login deleted, worker kept');

  step('team UI: delete the worker with their records');
  await teamTab('workers');
  await tapOn(Key('worker-menu-Ramesh $run'));
  await tapOn(const Key('menu-delete'));
  await tapOn(const Key('worker-delete-records'));
  await tapOn(const Key('confirm-ok'));
  await pollApi(t, o.api, '/v1/people', (x) => (x['items'] as List).isEmpty, 'worker deleted');
  final rest = await o.get('/v1/worker-ledger?filter[person_id]=${ramesh['id']}');
  expect(rest['items'], isEmpty);
}
