// M14-B2 end-to-end: the Today hub. Weather and alerts cards and "All tasks" open their screens; the one
// "+ Record" sheet records one of each — work, observation, harvest, sale, expense, money given, attendance,
// meter reading, visitor — each through its existing form, and each is found in its own list afterwards.
// Self-contained: its own farm (by API), the owner signs in through the UI.
// Run alone (~2 min after the build):
//   E2E_TEST=m14_b2 bash tool/e2e_android.sh
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'e2e_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('M14-B2: Today hub and one Record sheet', (t) => runE2E(t, _flow));
}

Future<void> _flow(WidgetTester t) async {
  final run = DateTime.now().millisecondsSinceEpoch % 100000000;
  final today = DateTime.now().toIso8601String().substring(0, 10);
  await startApp();

  step('setup: farm, field + plot, a worker, a buyer, a hand-read meter, today\'s rain (API); sign in (UI)');
  final admin = await Api.loginAdmin();
  final (_, regions) = await admin.call('GET', '/v1/ref/regions?country=IN');
  final mh = (regions['items'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['name'] == 'Maharashtra');
  final (stO, org) = await admin.call('POST', '/v1/admin/orgs', {
    'code': 'e2etoday$run',
    'name': 'E2E today $run',
    'country_code': 'IN',
    'region_id': mh['id'],
    'owner': {'name': 'Owner', 'login': 'owner'},
    'age_confirmed': true,
  });
  expect(stO, 201, reason: '$org');
  final owner = (org['owner'] as Map).cast<String, dynamic>();
  final temp = await Api.login(owner['username'] as String, owner['temporary_password'] as String);
  final (stP, _) = await temp.call('POST', '/v1/auth/password/change', {
    'current_password': owner['temporary_password'],
    'new_password': e2eNewPassword,
  });
  expect(stP, 204);
  final a = await Api.login(owner['username'] as String, e2eNewPassword);
  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body) async {
    final (st, r) = await a.call('POST', path, body);
    expect(st, 201, reason: '$path $r');
    return r;
  }

  final farm = await post('/v1/farms', {'name': 'Today farm'});
  final block = await post('/v1/blocks', {'farm_id': farm['id'], 'name': 'North'});
  final field = await post('/v1/fields', {'block_id': block['id'], 'name': 'East $run'});
  await post('/v1/plots', {'field_id': field['id'], 'name': 'P1'});
  final worker = await post('/v1/people', {'name': 'Ramu $run', 'type': 'daily'});
  await post('/v1/parties', {'kind': 'buyer', 'name': 'Mandi $run', 'credit_days': 0});
  final meter = await post('/v1/meters', {'kind': 'water_flow', 'name': 'Well $run', 'unit': 'l'});
  final (stW, w) = await a.call('POST', '/v1/weather', {'farm_id': farm['id'], 'date': today, 'rain_mm': 4});
  expect(stW, anyOf(200, 201), reason: '$w');

  await signIn(t, owner['username'] as String, e2eNewPassword);
  await pumpUntil(t, find.text('More'));
  await settle(t);

  Future<void> tapKey(Key k) async {
    await pumpUntil(t, find.byKey(k));
    await t.ensureVisible(find.byKey(k));
    await settle(t);
    await t.tap(find.byKey(k));
    await settle(t);
  }

  Future<void> pick(Key field, String option) async {
    await tapKey(field);
    await pumpUntil(t, find.textContaining(option).last);
    await t.tap(find.textContaining(option).last);
    await settle(t);
  }

  Future<void> backToToday() async {
    await popAll(t);
    await noSnackBar(t);
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(t);
    await t.tap(navTab('Today'));
    await settle(t);
    await popAll(t);
    await pumpUntil(t, find.byKey(const Key('record')));
    await settle(t);
  }

  Future<void> record(String kind) async {
    await backToToday();
    await tapKey(const Key('record'));
    await tapKey(Key('record-$kind'));
  }

  Future<List<Map<String, dynamic>>> waitFor(String path, bool Function(Map<String, dynamic>) ok) async {
    for (var i = 0; i < 50; i++) {
      await t.pump(const Duration(milliseconds: 200));
      final (_, r) = await a.call('GET', path);
      final hits = (r['items'] as List? ?? const []).cast<Map<String, dynamic>>().where(ok).toList();
      if (hits.isNotEmpty) return hits;
    }
    throw TestFailure('nothing at $path');
  }

  // ===== Today cards
  step('Today: weather card opens Weather, alerts card opens the inbox, All tasks opens Work');
  await pumpUntil(t, find.byKey(const Key('today-weather')));
  expect(
    find.descendant(of: find.byKey(const Key('today-weather')), matching: find.textContaining('4 mm')),
    findsOneWidget,
  );
  await tapKey(const Key('today-weather'));
  await pumpUntil(t, find.text('Weather'));
  await pumpUntil(t, find.textContaining('4 mm'));
  await backToToday();
  await tapKey(const Key('today-alerts'));
  await pumpUntil(t, find.text('Alerts'));
  final alertsTab = t.widget<TabBar>(find.byType(TabBar));
  expect(alertsTab.controller!.index, alertsTab.tabs.length - 1, reason: 'opens at the alerts tab');
  await backToToday();
  await tapKey(const Key('today-all-tasks'));
  await pumpUntil(t, find.text('Work'));
  await backToToday();

  // ===== one of each from the Record sheet
  step('Record: work done or task');
  await record('activity');
  await pumpUntil(t, find.byKey(const Key('record-place')));
  await t.pump(const Duration(seconds: 1));
  await pick(const Key('record-place'), 'East $run › P1');
  await pick(const Key('record-type'), 'Weeding');
  await t.enterText(find.byKey(const Key('record-title')), 'Weed P1 $run');
  await tapKey(const Key('record-save'));
  await waitFor('/v1/activities', (x) => x['title'] == 'Weed P1 $run');

  step('Record: observation');
  await record('observation');
  await pumpUntil(t, find.byKey(const Key('record-place')));
  await t.pump(const Duration(seconds: 1));
  await pick(const Key('record-place'), 'East $run › P1');
  await tapKey(const Key('record-save'));
  await waitFor('/v1/observations', (x) => x['kind'] == 'pest');

  step('Record: harvest');
  await record('harvest');
  await pumpUntil(t, find.byKey(const Key('lot-place')));
  await t.pump(const Duration(seconds: 1));
  await pick(const Key('lot-place'), 'East $run › P1');
  await t.enterText(find.byKey(const Key('lot-qty')), '40');
  await tapKey(const Key('lot-save'));
  final lot = (await waitFor('/v1/lots', (x) => x['qty'] == 40)).single;

  step('Record: sale of 10 from the lot');
  await record('sale');
  await pumpUntil(t, find.byKey(const Key('sale-qty')));
  await settle(t);
  await t.enterText(find.byKey(const Key('sale-qty')), '10');
  await t.enterText(find.byKey(const Key('sale-price')), '25');
  await tapKey(const Key('sale-save'));
  await waitFor('/v1/sales', (x) => (x['lines'] as List? ?? const []).isNotEmpty);

  step('Record: expense');
  await record('expense');
  await pumpUntil(t, find.byKey(const Key('money-amount')));
  await t.enterText(find.byKey(const Key('money-amount')), '650');
  await pick(const Key('money-category'), 'Fuel');
  await tapKey(const Key('money-save'));
  await waitFor('/v1/expenses', (x) => x['amount'] == 650);

  step('Record: give money to the buyer\'s account');
  await record('payment');
  await pumpUntil(t, find.byKey(const Key('payment-party')));
  await settle(t);
  await pick(const Key('payment-party'), 'Mandi $run');
  await t.enterText(find.byKey(const Key('payment-amount')), '300');
  await tapKey(const Key('payment-save'));
  await waitFor('/v1/payments', (x) => x['amount'] == 300);

  step('Record: attendance for the crew');
  await record('attendance');
  await tapKey(Key('att-Ramu $run-present'));
  await tapKey(const Key('att-save'));
  await pumpUntil(t, find.text('Attendance saved'));
  await waitFor('/v1/attendance?filter[person_id]=${worker['id']}', (x) => x['status'] == 'present');

  step('Record: meter reading (the only hand-read meter opens straight away)');
  await record('reading');
  await pumpUntil(t, find.byKey(const Key('reading-value')));
  await settle(t);
  await t.enterText(find.byKey(const Key('reading-value')), '1200');
  await tapKey(const Key('reading-save'));
  await waitFor('/v1/meters/${meter['id']}/readings', (x) => x['value'] == 1200);

  step('Record: visitor check-in');
  await record('visitor');
  await pumpUntil(t, find.byKey(const Key('visit-name')));
  await settle(t);
  await t.enterText(find.byKey(const Key('visit-name')), 'Seed rep $run');
  await pick(const Key('visit-purpose'), 'Buyer / trader');
  await pick(const Key('visit-farm_id'), 'Today farm');
  await t.ensureVisible(find.byKey(const Key('visit-vehicle_no'))); // the form is a lazy list: build its end
  await settle(t);
  await t.scrollUntilVisible(find.byKey(const Key('visit-ack')), 200, scrollable: find.byType(Scrollable).last);
  await tapKey(const Key('visit-ack'));
  await tapKey(const Key('visit-save'));
  await waitFor('/v1/visits?filter[on_site]=true', (x) => x['name'] == 'Seed rep $run');

  // ===== each one in its own list (UI)
  step('lists: lot and sale in Harvest & sales, visitor in the register, task in Work');
  await goMore(t, 'more-harvest');
  await pumpUntil(t, find.byKey(Key('lot-${lot['code']}')));
  await t.tap(find.text('Sales'));
  await pumpUntil(t, find.textContaining('${lot['code']} 10'));
  await goMore(t, 'more-gate');
  await pumpUntil(t, find.byKey(Key('visit-Seed rep $run')));
  await goMore(t, 'more-work');
  await pumpUntil(t, find.textContaining('Weed P1 $run'));

  step('lists: expense and payment in Money');
  await popAll(t);
  await t.tap(navTab('Money'));
  await settle(t);
  await t.tap(find.text('Expenses'));
  await pumpUntil(t, find.textContaining('650'));
  await t.tap(find.text('Payments'));
  await pumpUntil(t, find.textContaining('300'));
}
