// Journey: cover and records (M9, M10c). Ravi has a cover plan (Sanjay) and a task due today; marking Ravi away in
// the UI moves the task to Sanjay; an incident is reported; removing the absence gives the task back; a risk added.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> coverRecordsJourney(WidgetTester t) async {
  final run = runId();
  step('API cover plan + task for Ravi due today');
  final o = await newOrg('e2ecov');
  final a = o.api;
  final s = await o.structure(run);
  final typeId = await o.activityTypes();
  final (_, raviId) = await o.member('Ravi', 'ravi', 'Field worker');
  final (_, sanjayId) = await o.member('Sanjay', 'sanjay', 'Storekeeper');
  await o.post('/v1/cover-plans', {
    'user_id': raviId,
    'backups': [sanjayId],
    'handover_notes': 'Pump key in the store',
  });
  // due at 12:00 IST on the device's today, so the org-local day equals the day the date picker defaults to
  final now = DateTime.now();
  final coverTask = await o.post('/v1/activities', {
    'field_id': s.field['id'],
    'type': typeId('weeding'),
    'title': 'Cover $run',
    'assignee_id': raviId,
    'due_at': DateTime.utc(now.year, now.month, now.day, 6, 30).toIso8601String(),
  });
  await startAs(t, o.owner);

  step('records UI: mark Ravi away');
  await openMore(t, 'more-records', const Key('records-away'));
  await t.tap(find.byKey(const Key('records-away')));
  await pumpUntil(t, find.byKey(const Key('away-person')));
  await settle(t);
  await t.tap(find.byKey(const Key('away-person')));
  await settle(t);
  await t.tap(find.text('Ravi').last);
  await settle(t);
  await t.tap(find.byKey(const Key('away-save')));
  await pumpUntil(t, find.text('1 task moved to Sanjay'));
  expect((await o.get('/v1/activities/${coverTask['id']}'))['assignee_id'], sanjayId,
      reason: 'the task went to the backup');
  await pumpUntil(t, find.byKey(const Key('absence-Ravi')));
  expect(
    find.descendant(of: find.byKey(const Key('absence-Ravi')), matching: find.textContaining('Cover: Sanjay')),
    findsOneWidget,
  );

  step('records UI: report an incident');
  await noSnackBar(t);
  await t.tap(find.text('Incidents'));
  await pumpUntil(t, find.byKey(const Key('records-incident')));
  await settle(t);
  await t.tap(find.byKey(const Key('records-incident')));
  await pumpUntil(t, find.byKey(const Key('incident-desc')));
  await t.enterText(find.byKey(const Key('incident-desc')), 'Fence broken $run');
  await t.tap(find.byKey(const Key('incident-save')));
  await pumpUntil(t, find.textContaining('Fence broken $run'));
  final incs = await o.get('/v1/incidents');
  expect((incs['items'] as List).where((x) => (x as Map)['description'] == 'Fence broken $run'), hasLength(1));

  step('API removing the absence gives the task back');
  final abs = await o.get('/v1/absences?filter[user_id]=$raviId');
  final (stD, _) = await a.call('DELETE', '/v1/absences/${((abs['items'] as List).single as Map)['id']}');
  expect(stD, 204);
  expect((await o.get('/v1/activities/${coverTask['id']}'))['assignee_id'], raviId);

  step('records UI: add a risk');
  await openMore(t, 'more-records', const Key('records-away'));
  await t.ensureVisible(find.text('Risks'));
  await settle(t);
  await t.tap(find.text('Risks'));
  await pumpUntil(t, find.byKey(const Key('records-add-risks')));
  await settle(t);
  await t.tap(find.byKey(const Key('records-add-risks')));
  await pumpUntil(t, find.byKey(const Key('risks-description')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('risks-description')), 'Pump house flooding $run');
  await t.ensureVisible(find.byKey(const Key('risks-save')));
  await settle(t);
  await t.tap(find.byKey(const Key('risks-save')));
  await pumpUntil(t, find.text('Pump house flooding $run'));
  await pollApi(t, a, '/v1/risks',
      (o) => (o['items'] as List).any((r) => (r as Map)['description'] == 'Pump house flooding $run'), 'risk');
}
