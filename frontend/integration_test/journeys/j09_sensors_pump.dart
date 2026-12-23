// Journey: sensors and pump control (M10, M10b, M10c pages). On the large plan a soil sensor is added in the UI (token
// shown once), the "device" posts dry soil → reading + alert in the sheet and the inbox; a pump with tank interlocks:
// start refused while the tank is unknown, tank full → start 30 min with a confirm, tank low → automatic stop, the
// sheet lists the audit rows; the device page, ingest keys and vendor clouds open.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> sensorsPumpJourney(WidgetTester t) async {
  final run = runId();
  step('API admin plan with sensors');
  final o = await newOrg('e2esens');
  await o.post('/v1/farms', {'name': 'Home $run'});
  await o.setPlan('large');
  await startAs(t, o.owner);

  Future<void> openSensors(Finder ready) async {
    await openMore(t, 'more-assets', const Key('assets-add'));
    await t.ensureVisible(find.text('Sensors'));
    await settle(t);
    await t.tap(find.text('Sensors'));
    await pumpUntil(t, ready);
    await settle(t);
  }

  step('sensors UI: add a soil sensor, token shown once');
  await openSensors(find.byKey(const Key('sensor-add')));
  await t.tap(find.byKey(const Key('sensor-add')));
  await pumpUntil(t, find.byKey(const Key('sensor-model')));
  await settle(t);
  await t.tap(find.byKey(const Key('sensor-model')));
  await settle(t);
  await t.scrollUntilVisible(find.textContaining('Soil moisture + temperature'), 100,
      scrollable: find.byType(Scrollable).last);
  await settle(t);
  await t.tap(find.textContaining('Soil moisture + temperature').last);
  await settle(t);
  final devEui = '70b3d5${run.toString().padLeft(10, '0')}';
  await typeInto(t, find.byKey(const Key('sensor-ext')), devEui);
  await typeInto(t, find.byKey(const Key('sensor-name')), 'Soil $run');
  await t.tap(find.byKey(const Key('sensor-save')));
  await pumpUntil(t, find.byKey(const Key('sensor-token')));
  final token = (find.byKey(const Key('sensor-token')).evaluate().single.widget as SelectableText).data!;
  expect(token, startsWith('dv_'));
  await t.tap(find.byKey(const Key('sensor-token-done')));
  await pumpUntil(t, find.byKey(Key('sensor-Soil $run')));
  final devs = await o.get('/v1/devices');
  final dev = (devs['items'] as List).cast<Map<String, dynamic>>().single;
  expect(dev['ext_id'], devEui);
  expect(dev.containsKey('token'), isFalse, reason: 'the token is never listed');

  step('device posts dry soil -> reading + alert');
  final ts = DateTime.now().toUtc();
  final (stIng, ing) = await Api.ingest(token, {
    'battery': 87,
    'readings': [
      for (var i = 2; i >= 0; i--)
        {
          'ts': ts.subtract(Duration(minutes: i)).toIso8601String(),
          'values': {'moisture_15': 9.5, 'moisture_45': 28, 'temp_15': 24.5, 'ec_15': 0.6},
        },
    ],
  });
  expect(stIng, 202, reason: '$ing');
  expect(ing['accepted'], 12, reason: '$ing');
  for (var i = 0;; i++) {
    await t.pump(const Duration(milliseconds: 200));
    if (((await o.get('/v1/alerts?rule=reading_out_of_range'))['items'] as List).isNotEmpty) break;
    if (i == 75) throw TestFailure('no reading_out_of_range alert (worker job sensors.alerts)');
  }

  step('sensors UI: sheet shows the dry reading');
  await openSensors(find.byKey(Key('sensor-Soil $run')));
  expect(find.descendant(of: find.byKey(Key('sensor-Soil $run')), matching: find.text('Battery 87%')), findsOneWidget);
  await t.tap(find.byKey(Key('sensor-Soil $run')));
  await pumpUntil(t, find.byKey(const Key('sensor-metric-moisture_15')));
  await settle(t);
  expect(find.descendant(of: find.byKey(const Key('sensor-metric-moisture_15')), matching: find.text('9.5 %')),
      findsOneWidget);
  expect(find.text('Alert below 15'), findsOneWidget);
  await t.tapAt(const Offset(10, 10)); // close the sheet
  await settle(t);

  step('alerts UI: dry soil alert');
  await openMore(t, 'more-insights', const Key('insights-recompute'));
  await t.tap(find.text('Alerts'));
  await pumpUntil(t, find.textContaining('Soil $run'));
  expect(find.textContaining('9.5 %, below 15'), findsOneWidget);

  step('API pump + tank + interlocks');
  final models = await o.get('/v1/sensor-models');
  String modelId(String code) =>
      (models['items'] as List).cast<Map<String, dynamic>>().singleWhere((m) => m['code'] == code)['id'] as String;
  final pump = await o.post('/v1/devices', {
    'model_id': modelId('pump_controller'),
    'ext_id': 'a84041${run.toString().padLeft(10, '0')}',
    'name': 'Pump $run',
  });
  final tank = await o.post('/v1/devices', {
    'model_id': modelId('tank_level_ultrasonic'),
    'ext_id': 'b84041${run.toString().padLeft(10, '0')}',
    'name': 'Tank $run',
  });
  final tankMeter = (tank['meters'] as List).cast<Map<String, dynamic>>().single['id'];
  for (final il in [
    {'name': 'Tank low', 'kind': 'block', 'op': 'below', 'value': 50},
    {'name': 'Tank empty', 'kind': 'stop', 'op': 'below', 'value': 30},
  ]) {
    await o.post('/v1/interlocks', {'device_id': pump['id'], 'meter_id': tankMeter, ...il});
  }
  final pumpTok = pump['token'] as String, tankTok = tank['token'] as String;
  Future<void> post(String tok, Map<String, num> values) async {
    final (st, out) = await Api.ingest(tok, {
      'readings': [
        {'ts': DateTime.now().toUtc().toIso8601String(), 'values': values},
      ],
    });
    expect(st, 202, reason: '$out');
  }

  final sheetList = find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first;
  Future<void> openPumpSheet() async {
    await openSensors(find.byType(ListTile));
    await t.scrollUntilVisible(find.byKey(Key('sensor-Pump $run')), 200, scrollable: find.byType(Scrollable).last);
    await settle(t);
    await t.tap(find.byKey(Key('sensor-Pump $run')));
    await pumpUntil(t, find.byType(BottomSheet));
    await settle(t);
    await t.scrollUntilVisible(find.byKey(const Key('command-start')), 120, scrollable: sheetList);
    await settle(t);
  }

  Future<void> startPump() async {
    await t.tap(find.byKey(const Key('command-start')));
    await pumpUntil(t, find.byKey(const Key('command-minutes')));
    await typeInto(t, find.byKey(const Key('command-minutes')), '30');
    await t.tap(find.byKey(const Key('command-next')));
    await settle(t);
  }

  step('pump UI: start refused while the tank level is unknown');
  await openPumpSheet();
  expect(find.text('No recent reading: blocked to be safe'), findsOneWidget);
  await startPump();
  await pumpUntil(t, find.textContaining('Blocked by interlock: Tank low'));
  await t.tapAt(const Offset(10, 10));
  await settle(t);
  await noSnackBar(t);

  step('pump UI: tank full -> start for 30 min -> confirm');
  await post(tankTok, {'level': 120});
  await openPumpSheet();
  await startPump();
  await pumpUntil(t, find.byKey(const Key('command-confirm')));
  expect(find.text('Start pump for 30 min'), findsOneWidget);
  await t.tap(find.byKey(const Key('command-confirm')));
  await settle(t);
  final (_, q) = await Api.device(pumpTok, 'GET', '/v1/ingest/commands');
  final queued = (q['items'] as List).cast<Map<String, dynamic>>();
  expect(queued.map((x) => x['command']), ['start'], reason: '$q');
  expect(queued.single['payload_hex'], '01001e');
  final (stAck, ack) =
      await Api.device(pumpTok, 'POST', '/v1/ingest/commands/${queued.single['id']}/ack', {'ok': true});
  expect(stAck, 204, reason: '$ack');
  await post(pumpTok, {'state': 1, 'power': 3.2});

  step('tank runs low -> automatic stop');
  await post(tankTok, {'level': 20});
  final stops = await o.get('/v1/commands?filter[device_id]=${pump['id']}&filter[source]=interlock');
  final stop = (stops['items'] as List).cast<Map<String, dynamic>>().single;
  expect(stop['command'], 'stop');
  expect(stop['interlock_name'], 'Tank empty');
  final (_, q2) = await Api.device(pumpTok, 'GET', '/v1/ingest/commands');
  expect(((q2['items'] as List).single as Map)['command'], 'stop');
  await post(pumpTok, {'state': 0, 'power': 0});

  step('pump UI: audit rows');
  await t.tapAt(const Offset(10, 10));
  await settle(t);
  await openPumpSheet();
  await t.scrollUntilVisible(find.byKey(Key('command-row-${stop['id']}')), 120, scrollable: sheetList);
  await settle(t);
  expect(find.descendant(of: find.byKey(Key('command-row-${stop['id']}')), matching: find.text('stop · done')),
      findsOneWidget);
  expect(
    find.descendant(of: find.byKey(Key('command-row-${stop['id']}')), matching: find.byIcon(Icons.shield_outlined)),
    findsOneWidget,
  );
  expect(find.text('start · done'), findsOneWidget);
  expect(find.text('start · blocked'), findsOneWidget);
  await t.tapAt(const Offset(10, 10));
  await settle(t);

  step('sensors UI: device page, ingest keys, vendor clouds');
  await openSensors(find.byKey(Key('sensor-Soil $run')));
  await t.tap(find.byKey(Key('sensor-Soil $run')));
  await pumpUntil(t, find.byKey(const Key('sensor-open')));
  await settle(t);
  await t.tap(find.byKey(const Key('sensor-open')));
  await pumpUntil(t, find.byKey(const Key('device-metric-moisture_15')));
  await settle(t);
  await t.tap(find.byTooltip('Back').last);
  await settle(t);
  await t.tap(find.byTooltip('Ingest keys'));
  await pumpUntil(t, find.byKey(const Key('key-add')));
  await settle(t);
  await t.tap(find.byTooltip('Back').last);
  await settle(t);
  await t.tap(find.byTooltip('Vendor clouds'));
  await pumpUntil(t, find.byKey(const Key('vendor-add')));
  await settle(t);
}
