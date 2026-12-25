// Journey: farm and tasks (M2–M3). The owner adds a farm in the UI, block/field/plot and an overdue task come by
// API, a task is recorded from Today's + Record, Today lists both, the overdue one is ticked done, Work lists the rest.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> farmTasksJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org (API)');
  final o = await newOrg('e2efarm');
  final a = o.api;

  step('owner opens Today');
  await startAs(t, o.owner);
  await t.tap(find.text('Today').last);
  await pumpUntil(t, find.text('Nothing due today'));

  step('farm UI: add farm');
  await goMore(t, 'more-farm');
  await pumpUntil(t, find.byKey(const Key('farm-add')));
  await t.tap(find.byKey(const Key('farm-add')));
  await pumpUntil(t, find.byKey(const Key('farm-name')));
  await typeInto(t, find.byKey(const Key('farm-name')), 'Home $run');
  await typeInto(t, find.byKey(const Key('farm-area')), '2');
  await t.tap(find.byKey(const Key('farm-save')));
  await pumpUntil(t, find.textContaining('Home $run'));
  final (_, farms) = await a.call('GET', '/v1/farms?q=${Uri.encodeQueryComponent('Home $run')}');
  final farmId = ((farms['items'] as List).single as Map)['id'] as String;

  step('API block/field/plot + overdue task');
  final block = await o.post('/v1/blocks', {'farm_id': farmId, 'name': 'North'});
  final field = await o.post('/v1/fields', {'block_id': block['id'], 'name': 'Field $run'});
  final plot = await o.post('/v1/plots', {'field_id': field['id'], 'name': 'P1'});
  final typeId = await o.activityTypes();
  final lateTask = await o.post('/v1/activities', {
    'field_id': field['id'],
    'type': typeId('spray'),
    'title': 'Late spray $run',
    'due_at': DateTime.now().toUtc().subtract(const Duration(days: 2)).toIso8601String(),
  });

  step('record a task in the UI');
  await popAll(t);
  await t.tap(find.text('Today').last);
  await pumpUntil(t, find.byKey(const Key('record')));
  await t.tap(find.byKey(const Key('record')));
  await pumpUntil(t, find.byKey(const Key('record-activity')));
  await t.tap(find.byKey(const Key('record-activity')));
  await pumpUntil(t, find.byKey(const Key('record-place')));
  await t.pump(const Duration(seconds: 2)); // structure sync + activity types load
  await settle(t);
  await t.tap(find.byKey(const Key('record-place')));
  await pumpUntil(t, find.textContaining('Field $run › P1'));
  await t.tap(find.textContaining('Field $run › P1').last);
  await settle(t);
  await t.tap(find.byKey(const Key('record-type')));
  await pumpUntil(t, find.text('Irrigation'));
  await t.tap(find.text('Irrigation').last);
  await settle(t);
  await typeInto(t, find.byKey(const Key('record-title')), 'Water P1 $run');
  await t.tap(find.byKey(const Key('record-save')));
  await pumpUntil(t, find.text('Saved'));

  step('Today shows overdue + new task');
  await pumpUntil(t, find.text('Late spray $run'));
  await pumpUntil(t, find.text('Water P1 $run'));
  expect(find.textContaining('Overdue ('), findsOneWidget);
  final (_, tasks) = await a.call('GET', '/v1/activities?q=${Uri.encodeQueryComponent('Water P1 $run')}');
  final created = (tasks['items'] as List).single as Map;
  expect(created['plot_id'], plot['id']);
  expect(created['field_id'], field['id'], reason: 'ancestors derived from the plot');

  step('tick overdue task done');
  await noSnackBar(t); // "Saved" covers the bottom of the list, and the list still moves while it reloads
  await tapKey(t, Key('done-${lateTask['id']}'));
  await tapKey(t, const Key('ppe-yes')); // every spray asks about protective gear
  await settle(t);
  await pumpUntil(t, find.text('Water P1 $run'));
  expect(find.text('Late spray $run'), findsNothing);
  final done = await o.get('/v1/activities/${lateTask['id']}');
  expect(done['status'], 'done');
  expect(done['done_at'], isNotNull);

  step('Work tab lists open tasks');
  await goMore(t, 'more-work');
  await pumpUntil(t, find.text('Water P1 $run'));
  expect(find.text('Late spray $run'), findsNothing, reason: 'done tasks leave the open list');
}
