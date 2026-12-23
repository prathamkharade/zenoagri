// Journey: roles on the phone. A field worker sees only their own task and ticks it done; a viewer sees farm and
// tasks but cannot add; an accountant sees money, not farm or work, and the server refuses a task (the server side of
// every role × module is TestRoleMatrix).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> rolesJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org, farm › block, livestock on (API)');
  final o = await newOrg('e2erole');
  final a = o.api;
  final s = await o.structure(run);
  final block = s.block, field = s.field;
  final typeId = await o.activityTypes();
  await o.setPlan('large'); // five members: more than the default plan's seats
  await o.modulesOn(['livestock']);
  Future<(String, String)> member(String name, String login, String role) => o.member(name, login, role);
  await startAs(t, o.owner);

  final nav = find.byWidgetPredicate((w) => w is NavigationBar || w is NavigationRail);
  Future<List<String>> tabs() async {
    await pumpUntil(t, nav);
    await settle(t);
    final shown = [
      for (final l in ['Today', 'Store', 'Money', 'Animals', 'More'])
        if (find.descendant(of: nav, matching: find.text(l)).evaluate().isNotEmpty) l,
    ];
    debugPrint('E2E TABS: $shown');
    return shown;
  }
  Future<void> switchUser(String username) async {
    await goTab(t, 'More');
    await signOutFromSettings(t);
    await signIn(t, username, e2eNewPassword);
    await pumpUntil(t, nav);
    await settle(t);
  }

  step('roles UI: a field worker sees only their own task and ticks it done');
  final (fwUser, fwId) = await member('Kiran', 'kiran$run', 'Field worker');
  // a field of its own: the first field was sprayed earlier and is inside its re-entry interval (rei_active)
  final (stRf, roleField) = await a.call('POST', '/v1/fields', {'block_id': block['id'], 'name': 'Roles $run'});
  expect(stRf, 201, reason: '$roleField');
  final (stOwn, ownTask) = await a.call('POST', '/v1/activities', {
    'field_id': roleField['id'], 'type': typeId('weeding'), 'title': 'Kiran weeds $run', 'assignee_id': fwId,
    'due_at': DateTime.now().toUtc().toIso8601String(),
  });
  expect(stOwn, 201, reason: '$ownTask');
  final (stOther, otherTask) = await a.call('POST', '/v1/activities', {
    'field_id': roleField['id'], 'type': typeId('weeding'), 'title': 'Not Kiran $run',
    'due_at': DateTime.now().toUtc().toIso8601String(),
  });
  expect(stOther, 201, reason: '$otherTask');
  await switchUser(fwUser);
  expect(await tabs(), ['Today', 'Money', 'Animals', 'More'],
      reason: 'Money = attendance; Farm and Work are in More; livestock is on again (previous step); no stock');
  await goTab(t, 'Work');
  await pumpUntil(t, find.text('Kiran weeds $run'));
  expect(find.text('Not Kiran $run'), findsNothing, reason: 'visibility=assigned: only their own tasks');
  await t.tap(find.byKey(Key('done-${ownTask['id']}')));
  await settle(t);
  await pollApi(t, a, '/v1/activities/${ownTask['id']}', (o) => o['status'] == 'done', 'worker ticked the task done');
  await goTab(t, 'Farm');
  await settle(t);
  expect(find.byKey(const Key('farm-add')), findsNothing, reason: 'no structure.create');

  step('roles UI: a viewer sees farm and tasks but cannot add anything');
  final (viewerUser, _) = await member('Meena', 'meena$run', 'Viewer');
  await switchUser(viewerUser);
  expect(await tabs(), ['Today', 'Store', 'Money', 'Animals', 'More']);
  expect(find.byKey(const Key('record')), findsNothing, reason: 'Today: no + Record');
  await goTab(t, 'Work');
  await pumpUntil(t, find.text('Not Kiran $run'));
  expect(find.byKey(Key('done-${otherTask['id']}')), findsNothing, reason: 'no activities.edit');
  expect(find.byType(FloatingActionButton), findsNothing);
  await goTab(t, 'Farm');
  await pumpUntil(t, find.textContaining('Home $run'));
  expect(find.byKey(const Key('farm-add')), findsNothing);

  step('roles UI: an accountant sees money, not farm or work; the server refuses a task');
  final (acctUser, _) = await member('Sunita', 'sunita$run', 'Accountant');
  await switchUser(acctUser);
  expect(await tabs(), ['Today', 'Store', 'Money', 'Animals', 'More'], reason: 'no stock.view, but purchases.view still opens Store');
  expect(find.byKey(const Key('more-farm')), findsNothing);
  // M14-B2: + Record offers the accountant its money entries only, never work
  await t.tap(find.byKey(const Key('record')));
  await pumpUntil(t, find.byKey(const Key('record-expense')));
  expect(find.byKey(const Key('record-activity')), findsNothing);
  expect(find.byKey(const Key('record-harvest')), findsNothing);
  await t.tapAt(const Offset(10, 10)); // close the sheet
  await settle(t);
  final acct = await Api.login(acctUser, e2eNewPassword);
  expect((await acct.call('POST', '/v1/activities', {'field_id': field['id'], 'type': typeId('weeding'), 'title': 'x'})).$1,
      403);
  expect((await acct.call('GET', '/v1/expenses')).$1, 200);
  await goTab(t, 'Money');
  await pumpUntil(t, find.byKey(const Key('money-books')));
  expect((await acct.call('GET', '/v1/ledger/reports/trial-balance')).$1, 200, reason: 'accountant reads the books');

}
