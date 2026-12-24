// Journey: machines, meters and weather (M7, M10c pages). A tractor added in the UI, an oil-change plan and an hours
// meter by API, a 248 h reading in the UI opens the service task, a breakdown puts it in repair, today's rain is
// typed in; the asset page shows its plan and the meter page its chart.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

/// Waits until a row has left the list (search or filter applied).
Future<void> pumpGone(WidgetTester t, Finder f) async {
  for (var i = 0; i < 100 && f.evaluate().isNotEmpty; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(f, findsNothing);
}

Future<void> machinesWeatherJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org with a farm (API)');
  final o = await newOrg('e2emach');
  final a = o.api;
  final farm = await o.post('/v1/farms', {'name': 'Home $run'});
  final block = await o.post('/v1/blocks', {'farm_id': farm['id'], 'name': 'North'});
  final field = await o.post('/v1/fields', {'block_id': block['id'], 'name': 'Mango'});
  await o.post('/v1/parties', {'kind': 'supplier', 'name': 'Agro Mart'});
  await o.post('/v1/parties', {'kind': 'buyer', 'name': 'City Fruits'});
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

  step('machines UI: a pump on one field, found by search and by place');
  await t.tap(find.byKey(const Key('assets-add')));
  await pumpUntil(t, find.byKey(const Key('asset-field_id')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('asset-name')), 'Pump $run');
  await scrollTo(t, find.byKey(const Key('asset-field_id')));
  await t.tap(find.byKey(const Key('asset-field_id')));
  await settle(t);
  await t.tap(find.text('North › Mango').last);
  await settle(t);
  await t.tap(find.byKey(const Key('assets-save')));
  await pumpUntil(t, find.byKey(Key('asset-Pump $run')));
  final pump = ((await o.get('/v1/assets?q=pump'))['items'] as List).single as Map;
  expect([pump['block_id'], pump['field_id']], [block['id'], field['id']]);
  await t.enterText(find.byKey(const Key('list-search')), 'tractor');
  await pumpGone(t, find.byKey(Key('asset-Pump $run')));
  expect(find.byKey(Key('asset-Tractor $run')), findsOneWidget);
  await t.enterText(find.byKey(const Key('list-search')), '');
  await pumpUntil(t, find.byKey(Key('asset-Pump $run')));
  await settle(t);
  await t.tap(find.byKey(const Key('filter-place')));
  await pumpUntil(t, find.byKey(const Key('filter-block_id')));
  await settle(t);
  await t.tap(find.byKey(const Key('filter-block_id')));
  await settle(t);
  await t.tap(find.text('North').last);
  await settle(t);
  await t.tap(find.byKey(const Key('filter-place-show')));
  await pumpGone(t, find.byKey(Key('asset-Tractor $run')));
  expect(find.byKey(Key('asset-Pump $run')), findsOneWidget);

  step('vendors & parties: opens, search and type filter');
  await openMore(t, 'more-parties', find.text('Agro Mart'));
  await t.enterText(find.byKey(const Key('list-search')), 'fruits');
  await pumpGone(t, find.text('Agro Mart'));
  expect(find.text('City Fruits'), findsOneWidget);
  await t.enterText(find.byKey(const Key('list-search')), '');
  await pumpUntil(t, find.text('Agro Mart'));
  await settle(t);
  await t.tap(find.byKey(const Key('filter-kind')));
  await pumpUntil(t, find.byKey(const Key('filter-opt-supplier')));
  await settle(t);
  await t.tap(find.byKey(const Key('filter-opt-supplier')));
  await pumpGone(t, find.text('City Fruits'));
  expect(find.text('Agro Mart'), findsOneWidget);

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
  await pumpUntil(t, find.widgetWithText(ListTile, 'Service due')); // the filter chip has the same words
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
