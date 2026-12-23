// M14-B4 end-to-end: Money's labelled entries and Farm in More. Attendance for the whole crew taken offline from
// Workers › Take attendance, replayed when the network returns; Loans and Books opened from their labelled entries
// (no bare icons); a one-farm account opens its map from More › Farm in one tap, and Crop batches / Nursery are
// reached from the map's menu. Self-contained: its own org and farm (by API), the owner signs in through the UI.
// Run alone (~2 min after the build):
//   E2E_TEST=m14_b4 bash tool/e2e_android.sh
import 'package:app/core/network/api_client.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'e2e_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('M14-B4: Money entries, offline attendance, one-farm map', (t) => runE2E(t, flow));
}

/// Every request fails as a connection error while installed: the app is offline.
final _offline = InterceptorsWrapper(
  onRequest: (o, h) => h.reject(DioException(requestOptions: o, type: DioExceptionType.connectionError)),
);

Future<void> flow(WidgetTester t) async {
  final run = DateTime.now().millisecondsSinceEpoch % 100000000;
  await startApp();

  step('setup: org with one farm and three workers (API); sign in (UI)');
  final admin = await Api.loginAdmin();
  final (_, regions) = await admin.call('GET', '/v1/ref/regions?country=IN');
  final mh = (regions['items'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['name'] == 'Maharashtra');
  final (stO, org) = await admin.call('POST', '/v1/admin/orgs', {
    'code': 'e2emoney$run',
    'name': 'E2E money $run',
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

  final farm = await post('/v1/farms', {'name': 'Only farm $run'});
  final crew = [for (final n in ['Asha', 'Bala', 'Chandu']) await post('/v1/people', {'name': '$n $run', 'type': 'daily'})];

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

  Future<void> goMoney() async {
    await popAll(t);
    await noSnackBar(t);
    await t.tap(navTab('Money'));
    await settle(t);
    await popAll(t);
  }

  // ===== Money: only tabs (M15)
  step('Money: Workers · Expenses · Payments · Dues · Budgets · Loans · Insurance & schemes, nothing above them');
  await goMoney();
  await pumpUntil(t, find.byKey(const Key('money-tab-finance')));
  expect([for (final w in t.widgetList<Tab>(find.byType(Tab))) w.text],
      ['Workers', 'Expenses', 'Payments', 'Dues', 'Budgets', 'Loans', 'Insurance & schemes']);
  for (final k in ['money-attendance', 'money-budgets', 'money-loans', 'money-books']) {
    expect(find.byKey(Key(k)), findsNothing, reason: k);
  }

  step('Workers › Take attendance: whole crew marked offline, one save, replayed online');
  await tapKey(const Key('workers-take-attendance'));
  await pumpUntil(t, find.byKey(Key('att-Chandu $run-present')));
  final container = ProviderScope.containerOf(t.element(find.byKey(const Key('att-save'))));
  final dio = container.read(dioProvider);
  dio.interceptors.insert(0, _offline);
  try {
    await t.tap(find.byKey(Key('att-Asha $run-present')));
    await t.tap(find.byKey(Key('att-Bala $run-half')));
    await t.ensureVisible(find.byKey(Key('att-Chandu $run-absent')));
    await settle(t);
    await t.tap(find.byKey(Key('att-Chandu $run-absent')));
    await settle(t);
    await t.tap(find.byKey(const Key('att-save')));
    await pumpUntil(t, find.textContaining('Saved on this phone'));
    final (_, none) = await a.call('GET', '/v1/attendance?filter[person_id]=${crew[0]['id']}');
    expect(none['items'], isEmpty, reason: 'nothing reached the server while offline');
  } finally {
    dio.interceptors.remove(_offline);
  }
  await container.read(outboxProvider).flush();
  final want = {crew[0]['id']: 'present', crew[1]['id']: 'half', crew[2]['id']: 'absent'};
  for (final e in want.entries) {
    var ok = false;
    for (var i = 0; i < 50 && !ok; i++) {
      await t.pump(const Duration(milliseconds: 200));
      final (_, o) = await a.call('GET', '/v1/attendance?filter[person_id]=${e.key}');
      final items = (o['items'] as List? ?? const []).cast<Map<String, dynamic>>();
      ok = items.length == 1 && items.single['status'] == e.value;
    }
    expect(ok, isTrue, reason: 'attendance ${e.value} for ${e.key} after the replay');
  }

  step('Money › Budgets / Loans / Insurance & schemes tabs; More › Books; More › Team › Attendance');
  await goMoneyTab(t, 'budgets');
  await pumpUntil(t, find.byKey(const Key('money-add-budget')));
  await goMoneyTab(t, 'loans');
  await pumpUntil(t, find.byKey(const Key('loans-add')));
  await goMoneyTab(t, 'finance');
  await pumpUntil(t, find.byKey(const Key('finance-add')));
  await goMore(t, 'more-books');
  await pumpUntil(t, find.byKey(const Key('books-tab-reports')));
  await goMore(t, 'more-team');
  await tapKey(const Key('team-tab-attendance'));
  await pumpUntil(t, find.byKey(Key('att-Chandu $run-absent')));

  // ===== Farm: one farm → its map in one tap; Crop batches and Nursery from the map's menu
  step('More › Farm: one farm opens its map directly');
  await goMore(t, 'more-farm');
  try {
    await pumpUntil(t, find.byKey(const Key('map-menu'))); // the map page (an empty farm shows no canvas yet)
  } catch (_) {
    debugPrint('E2E SCREEN: ${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().take(40).join(' | ')}');
    rethrow;
  }
  expect(find.text('Only farm $run'), findsWidgets);
  expect(find.byKey(const Key('farm-add')), findsNothing, reason: 'no list in between');

  step('Farm map menu: Crop batches, Nursery, All farms');
  await tapKey(const Key('map-menu'));
  await tapKey(const Key('map-batches'));
  await pumpUntil(t, find.text('Crop batches'));
  await t.pageBack();
  await settle(t);
  await tapKey(const Key('map-menu'));
  await tapKey(const Key('map-nursery'));
  await pumpUntil(t, find.text('Nursery'));
  await t.pageBack();
  await settle(t);
  await tapKey(const Key('map-menu'));
  await tapKey(const Key('map-all-farms'));
  await pumpUntil(t, find.byKey(const Key('farm-batches')));
  expect(find.text('Only farm $run'), findsOneWidget);
  expect(farm['id'], isNotNull);

  step('Work: Tasks · Observations · Schedules (batches and nursery moved to Farm)');
  await goMore(t, 'more-work');
  await pumpUntil(t, find.byKey(const Key('task-view')));
  expect([for (final w in t.widgetList<Tab>(find.byType(Tab))) w.text], ['Tasks', 'Observations', 'Schedules']);
}
