// Journey: settings and detail pages (M10c-B9). Team list + role rename, morning summary off, the yield-drop
// threshold, a budget, the Work board + task page rename, a crop batch page from More › Farm.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> settingsPagesJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org, Helper role, Ravi, a task, a crop batch (API)');
  final o = await newOrg('e2eset');
  final a = o.api;
  final s = await o.structure(run);
  final typeId = await o.activityTypes();
  final role = await o.post('/v1/org/roles', {
    'name': 'Helper',
    'permissions': ['crops.view', 'catalog.view'],
    'see_money': false,
  });
  await o.member('Ravi', 'ravi', role['id'] as String);
  final task = await o.post('/v1/activities', {'field_id': s.field['id'], 'type': typeId('weeding'), 'title': 'Cover $run'});
  final crops = await o.get('/v1/catalog?filter[kind]=crop&filter[status]=approved&limit=1');
  final batch = await o.post('/v1/crop-batches', {
    'farm_id': s.farm['id'],
    'crop_id': ((crops['items'] as List).first as Map)['id'],
    'name': 'Batch $run',
    'start_date': DateTime.now().subtract(const Duration(days: 30)).toIso8601String().substring(0, 10),
  });
  await startAs(t, o.owner);

  step('team UI: members list + role editor rename');
  await openMore(t, 'more-team', const Key('team-add-member'));
  await pumpUntil(t, find.byKey(const Key('member-Ravi')));
  await t.tap(find.text('Roles').last);
  await pumpUntil(t, find.byType(ListTile));
  await settle(t);
  await scrollTo(t, find.byKey(const Key('role-Helper')));
  await t.tap(find.byKey(const Key('role-Helper')));
  await pumpUntil(t, find.byKey(const Key('role-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('role-name')), 'Helper $run');
  await scrollTo(t, find.byKey(const Key('role-save')));
  await t.tap(find.byKey(const Key('role-save')));
  await pollApi(t, a, '/v1/org/roles', (o) => (o['items'] as List).any((r) => (r as Map)['name'] == 'Helper $run'),
      'role rename');

  step('notifications UI: morning summary off');
  await openMore(t, 'more-notifications', const Key('notify-digest'));
  await t.tap(find.byKey(const Key('notify-digest')));
  await pollApi(t, a, '/v1/me/notifications', (o) => o['digest'] == false, 'digest off');

  step('alerts & costs UI: yield drop threshold 35 %');
  await openMore(t, 'more-alert-settings', const Key('setting-yield_drop_pct'));
  await scrollTo(t, find.byKey(const Key('setting-yield_drop_pct')));
  await typeInto(t, find.byKey(const Key('setting-yield_drop_pct')), '35');
  await scrollTo(t, find.byKey(const Key('settings-save')));
  await t.tap(find.byKey(const Key('settings-save')));
  await pollApi(t, a, '/v1/insights/settings',
      (o) => ((o['thresholds'] as Map?)?['yield_drop_pct'] as num?) == 35, 'threshold');

  step('money UI: add a budget');
  await goTab(t, 'Money');
  await t.ensureVisible(find.text('Budgets').last);
  await settle(t);
  await t.tap(find.text('Budgets').last);
  await pumpUntil(t, find.byKey(const Key('money-add-budget')));
  await settle(t);
  await t.tap(find.byKey(const Key('money-add-budget')));
  await pumpUntil(t, find.byKey(const Key('budget-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('budget-name')), 'Spray budget $run');
  await typeInto(t, find.byKey(const Key('budget-amount')), '25000');
  await t.ensureVisible(find.byKey(const Key('budget-save')));
  await settle(t);
  await t.tap(find.byKey(const Key('budget-save')));
  await pollApi(t, a, '/v1/budgets',
      (o) => (o['items'] as List).any((b) => (b as Map)['name'] == 'Spray budget $run' && b['amount'] == 25000), 'budget');

  step('work UI: board view, task page rename');
  await goTab(t, 'Work');
  await t.pump(const Duration(seconds: 2));
  await pumpUntil(t, find.byKey(const Key('task-view')));
  await t.tap(find.byIcon(Icons.view_kanban_outlined)); // the Board segment
  await pumpUntil(t, find.byKey(const Key('board-todo')));
  await settle(t);
  // open the task page by its route (row → page navigation is covered by widget tests)
  unawaited(GoRouter.of(t.element(find.byKey(const Key('task-view')))).push('/more/work/task/${task['id']}'));
  await pumpUntil(t, find.byKey(const Key('task-title')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('task-title')), 'Cover renamed $run');
  await t.tap(find.byKey(const Key('task-save')));
  await pollApi(t, a, '/v1/activities/${task['id']}', (o) => o['title'] == 'Cover renamed $run', 'task rename');

  step('farm UI: crop batch page (More › Farm since M14-B4)');
  await openFarmEntry(t, 'batches');
  await pumpUntil(t, find.byType(ListTile));
  await settle(t);
  await scrollTo(t, find.byKey(Key('batch-${batch['id']}')));
  await t.tap(find.byKey(Key('batch-${batch['id']}')));
  await pumpUntil(t, find.byKey(const Key('batch-detail')));
  expect(find.byKey(const Key('batch-log-stage')), findsOneWidget);
  expect(find.textContaining('Batch $run'), findsWidgets);

  step('names UI: the farm adds a pest, corrects it and deletes it');
  await popAll(t);
  await goMore(t, 'more-names');
  await pumpUntil(t, find.byKey(const Key('names-add')));
  await settle(t);
  await t.tap(find.byKey(const Key('names-add')));
  await pumpUntil(t, find.byKey(const Key('name-kind')));
  await settle(t);
  await t.tap(find.byKey(const Key('name-kind')));
  await settle(t);
  await t.tap(find.text('Pest').last);
  await settle(t);
  await typeInto(t, find.byKey(const Key('name-name')), 'Wevil $run');
  await tapKey(t, const Key('name-save'));
  await tapKey(t, Key('name-menu-Wevil $run'));
  await tapKey(t, const Key('menu-edit'));
  await pumpUntil(t, find.byKey(const Key('name-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('name-name')), 'Weevil $run');
  await tapKey(t, const Key('name-save'));
  await tapKey(t, Key('name-menu-Weevil $run'));
  await tapKey(t, const Key('menu-delete'));
  await tapKey(t, const Key('confirm-ok'));
  await pollApi(t, o.api, '/v1/catalog?own=1', (x) => (x['items'] as List).isEmpty, 'own name deleted');
}
