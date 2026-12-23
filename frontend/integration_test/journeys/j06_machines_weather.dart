// Journey: machines, meters and weather (M7, M10c pages). A tractor added in the UI, an oil-change plan and an hours
// meter by API, a 248 h reading in the UI opens the service task, a breakdown puts it in repair, today's rain is
// typed in; the asset page shows its plan and the meter page its chart.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> machinesWeatherJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org with a farm (API)');
  final o = await newOrg('e2emach');
  final a = o.api;
  await o.post('/v1/farms', {'name': 'Home $run'});
  await startAs(t, o.owner);

  Future<void> openMachines() => openMore(t, 'more-assets', const Key('assets-add'));

  step('machines UI: add a tractor');
  await openMachines();
  await t.tap(find.byKey(const Key('assets-add')));
  await pumpUntil(t, find.byKey(const Key('asset-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('asset-name')), 'Tractor $run');
  await typeInto(t, find.byKey(const Key('asset-hours')), '240');
  await t.tap(find.byKey(const Key('assets-save')));
  await pumpUntil(t, find.byKey(Key('asset-Tractor $run')));
  final assetList = await o.get('/v1/assets');
  final tractor = (assetList['items'] as List).single as Map;
  expect(tractor['hour_meter'], 240);
  expect(tractor['farm_id'], isNotNull);

  step('API oil-change plan + hours meter');
  final plan = await o.post('/v1/maintenance-plans', {
    'asset_id': tractor['id'],
    'name': 'Oil change',
    'every_hours': 250,
    'lead_hours': 5,
  });
  expect(plan['open_activity_id'], isNull, reason: '240 h is not due yet');
  await o.post('/v1/meters', {
    'kind': 'machine_hours',
    'name': 'Hours $run',
    'unit': 'h',
    'target_type': 'asset',
    'target_id': tractor['id'],
  });

  step('meters UI: reading 248 opens a service task');
  await openMachines();
  await t.tap(find.text('Meters'));
  await pumpUntil(t, find.byKey(Key('meter-Hours $run')));
  await settle(t);
  await t.tap(find.byKey(Key('meter-reading-Hours $run'))); // the row opens the meter page; + adds a reading
  await pumpUntil(t, find.byKey(const Key('reading-value')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('reading-value')), '248');
  await t.tap(find.byKey(const Key('assets-save')));
  final p = await pollApi(t, a, '/v1/maintenance-plans/${plan['id']}', (o) => o['open_activity_id'] != null, 'service task');
  final task = await o.get('/v1/activities/${p['open_activity_id']}');
  expect(task['status'], 'todo');
  expect(task['title'], contains('Oil change'));
  await pumpUntil(t, find.textContaining('248 h'));

  step('machines UI: service due + report breakdown');
  await openMachines();
  await pumpUntil(t, find.text('Service due'));
  await t.tap(find.byKey(Key('asset-Tractor $run')));
  await pumpUntil(t, find.byKey(const Key('asset-breakdown')));
  await settle(t);
  await t.tap(find.byKey(const Key('asset-breakdown')));
  await pumpUntil(t, find.byKey(const Key('breakdown-desc')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('breakdown-desc')), 'Hydraulic leak');
  await t.tap(find.text('Machine has stopped'));
  await settle(t);
  await t.tap(find.text('Save').last);
  await pumpUntil(t, find.text('In repair'));
  expect((await o.get('/v1/assets/${tractor['id']}'))['status'], 'in_repair');
  final bds = await o.get('/v1/breakdowns');
  expect(((bds['items'] as List).single as Map)['activity_id'], isNotNull, reason: 'repair task');

  step('weather UI: add today\'s rain');
  await t.tap(find.text('Weather'));
  await pumpUntil(t, find.byKey(const Key('weather-add')));
  await settle(t);
  await noSnackBar(t);
  await t.tap(find.byKey(const Key('weather-add')));
  await pumpUntil(t, find.byKey(const Key('weather-rain')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('weather-rain')), '7');
  await t.tap(find.byKey(const Key('weather-save')));
  await pumpUntil(t, find.textContaining('7 mm'));
  final w = await o.get('/v1/weather');
  final today = (w['days'] as List).first as Map;
  expect(today['source'], 'manual');
  expect(today['rain_mm'], 7);

  step('machines UI: asset page with its plan');
  await openMachines();
  await t.tap(find.byKey(Key('asset-Tractor $run')));
  await pumpUntil(t, find.byKey(const Key('asset-open')));
  await settle(t);
  await t.tap(find.byKey(const Key('asset-open')));
  await pumpUntil(t, find.byKey(const Key('asset-edit')));
  await settle(t);
  await scrollTo(t, find.text('Oil change'));
  expect(find.text('Oil change'), findsWidgets);

  step('meters UI: meter page chart');
  await openMachines();
  await t.tap(find.text('Meters'));
  await pumpUntil(t, find.byKey(Key('meter-Hours $run')));
  await settle(t);
  await t.tap(find.byKey(Key('meter-Hours $run')));
  await pumpUntil(t, find.byKey(const Key('meter-bucket')));
  await pumpUntil(
      t, find.byWidgetPredicate((w) => w.key == const Key('meter-chart') || w.key == const Key('meter-no-data')));
}
