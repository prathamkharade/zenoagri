// M14-B6: a farmer's day on the demo farm, timed end to end — Today → record a harvest → sell part of it → pay a
// worker, all through the new navigation (Today's Record sheet, Money › Workers). Prints "E2E FARMER DAY <s> s".
// Needs the demo farm, which the runner resets for this test:
//   E2E_TEST=farmer_day bash tool/e2e_android.sh
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'e2e_support.dart';

const _demoPassword = String.fromEnvironment('E2E_DEMO_PASSWORD');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets("M14-B6: a farmer's day on the demo farm", (t) => runE2E(t, _flow));
}

Future<void> _flow(WidgetTester t) async {
  expect(_demoPassword.length >= 12, true, reason: 'pass --dart-define=E2E_DEMO_PASSWORD');
  final a = await Api.login('demo.reviewer', _demoPassword);
  await startApp();
  await signIn(t, 'demo.reviewer', _demoPassword);
  await pumpUntil(t, find.byKey(const Key('record')), timeout: const Duration(seconds: 60));
  await settle(t);
  final clock = Stopwatch()..start();
  final laps = <String>[];
  void lap(String what) => laps.add('$what ${(clock.elapsedMilliseconds / 1000).toStringAsFixed(1)}s');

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

  Future<Map<String, dynamic>> waitFor(String path, bool Function(Map<String, dynamic>) ok) async {
    for (var i = 0; i < 50; i++) {
      await t.pump(const Duration(milliseconds: 200));
      final (_, r) = await a.call('GET', path);
      final hit = (r['items'] as List? ?? const []).cast<Map<String, dynamic>>().where(ok).firstOrNull;
      if (hit != null) return hit;
    }
    throw TestFailure('nothing at $path');
  }

  Future<void> backToToday() async {
    await popAll(t);
    await noSnackBar(t);
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(t);
    await t.tap(navTab('Today'));
    await settle(t);
    await pumpUntil(t, find.byKey(const Key('record')));
    await settle(t);
  }

  step('Today → Record → harvest 57 kg from Mango orchard › M1');
  await tapKey(const Key('record'));
  await tapKey(const Key('record-harvest'));
  await pumpUntil(t, find.byKey(const Key('lot-place')));
  await t.pump(const Duration(seconds: 1));
  await pick(const Key('lot-place'), 'Mango orchard › M1');
  await t.enterText(find.byKey(const Key('lot-qty')), '57');
  await tapKey(const Key('lot-save'));
  final lot = await waitFor('/v1/lots', (x) => x['qty'] == 57);
  lap('harvest');

  step('Today → Record → sell 20 kg of lot ${lot['code']}');
  await backToToday();
  await tapKey(const Key('record'));
  await tapKey(const Key('record-sale'));
  await pumpUntil(t, find.byKey(const Key('sale-lot')));
  await settle(t);
  await pick(const Key('sale-lot'), '${lot['code']} ·');
  await t.enterText(find.byKey(const Key('sale-qty')), '20');
  await t.enterText(find.byKey(const Key('sale-price')), '60');
  await tapKey(const Key('sale-save'));
  await waitFor('/v1/sales',
      (x) => (x['lines'] as List? ?? const []).any((l) => (l as Map)['lot_id'] == lot['id']));
  lap('sale');

  step('Money › Workers → Ganesh → Pay wages');
  await backToToday();
  await t.tap(navTab('Money'));
  await settle(t);
  await pumpUntil(t, find.text('Ganesh'));
  await t.tap(find.text('Ganesh').first);
  await tapKey(const Key('ledger-pay-wages'));
  if (find.byKey(const Key('wages-next')).evaluate().isNotEmpty) await tapKey(const Key('wages-next'));
  await pumpUntil(t, find.byKey(const Key('money-amount')), timeout: const Duration(seconds: 30));
  await settle(t);
  final amount = t.widget<TextField>(find.byKey(const Key('money-amount'))).controller?.text ?? '';
  if (amount.trim().isEmpty) await t.enterText(find.byKey(const Key('money-amount')), '450');
  await tapKey(const Key('money-save'));
  await waitFor('/v1/worker-ledger', (x) => x['kind'] == 'wage_paid');
  lap('wages paid');

  clock.stop();
  debugPrint('E2E FARMER DAY ${(clock.elapsedMilliseconds / 1000).toStringAsFixed(1)} s (${laps.join(', ')})');
}
