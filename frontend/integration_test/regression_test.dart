// The device regression: every journey in one build, each on its own org made through the API, so a journey never
// depends on another one and any of them can run alone.
//
//   bash tool/e2e_android.sh                                  # every journey (the default, E2E_TEST=regression)
//   E2E_ONLY=livestock,books bash tool/e2e_android.sh         # only these journeys (names or groups, see below)
//   E2E_RESUME=1 bash tool/e2e_android.sh                     # skip the journeys that passed in the last runs
//
// A failing journey does not stop the run: it is reported (E2E JOURNEY FAIL <name> after step "...") and the next
// one starts from a fresh app, so one run lists every broken journey. The script keeps the names that passed in
// build/e2e/passed.txt; after a fix, E2E_RESUME=1 runs only what is still open (docs/TESTING.md).
// Groups: `flow` (j01–j14, the old long M0–M13-B3 flow split up; CI's browser job runs these), `milestones`
// (the M13-B4+ batch files and calc).
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'calc_test.dart' as calc;
import 'e2e_support.dart';
import 'journeys/j01_admin.dart';
import 'journeys/j02_farm_tasks.dart';
import 'journeys/j03_stock_spray.dart';
import 'journeys/j04_money_workers.dart';
import 'journeys/j05_harvest_sales.dart';
import 'journeys/j06_machines_weather.dart';
import 'journeys/j07_insights.dart';
import 'journeys/j08_cover_records.dart';
import 'journeys/j09_sensors_pump.dart';
import 'journeys/j10_settings_pages.dart';
import 'journeys/j11_livestock.dart';
import 'journeys/j12_books_loans.dart';
import 'journeys/j13_procurement.dart';
import 'journeys/j14_roles.dart';
import 'journeys/j15_farm_map.dart';
import 'journeys/j16_farm_map_many.dart';
import 'm13_b4_test.dart' as m13_b4;
import 'm13_b5_test.dart' as m13_b5;
import 'm13_b6_test.dart' as m13_b6;
import 'm13_b7_test.dart' as m13_b7;
import 'm13_b8_test.dart' as m13_b8;
import 'm14_b2_test.dart' as m14_b2;
import 'm14_b3_test.dart' as m14_b3;
import 'm14_b4_test.dart' as m14_b4;

typedef Journey = Future<void> Function(WidgetTester);

/// Name → journey, in run order. A name is what E2E_ONLY / E2E_SKIP / passed.txt use.
final journeys = <String, Journey>{
  'admin': adminJourney,
  'farm_tasks': farmTasksJourney,
  'stock_spray': stockSprayJourney,
  'money_workers': moneyWorkersJourney,
  'harvest_sales': harvestSalesJourney,
  'machines_weather': machinesWeatherJourney,
  'insights': insightsJourney,
  'cover_records': coverRecordsJourney,
  'sensors_pump': sensorsPumpJourney,
  'settings_pages': settingsPagesJourney,
  'livestock': livestockJourney,
  'books_loans': booksLoansJourney,
  'procurement': procurementJourney,
  'roles': rolesJourney,
  'm13_b4': m13_b4.flow,
  'm13_b5': m13_b5.flow,
  'm13_b6': m13_b6.flow,
  'm13_b7': m13_b7.flow,
  'm13_b8': m13_b8.flow,
  'm14_b2': m14_b2.flow,
  'm14_b3': m14_b3.flow,
  'm14_b4': m14_b4.flow,
  'calc': calc.flow,
  'farm_map': farmMapJourney,
  'farm_map_many': farmMapManyJourney,
};

const _only = String.fromEnvironment('E2E_ONLY');
const _skip = String.fromEnvironment('E2E_SKIP');

List<String> _names(String csv) {
  final out = <String>[];
  for (final n in csv.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
    if (n == 'flow') {
      out.addAll(journeys.keys.take(14));
    } else if (n == 'milestones') {
      out.addAll(journeys.keys.skip(14));
    } else if (journeys.containsKey(n)) {
      out.add(n);
    } else {
      throw ArgumentError('E2E_ONLY/E2E_SKIP: no journey "$n" (have: ${journeys.keys.join(', ')}, flow, milestones)');
    }
  }
  return out;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('regression: every journey on its own org', (t) async {
    final only = _names(_only).toSet(), skip = _names(_skip).toSet();
    final todo = [for (final n in journeys.keys) if ((only.isEmpty || only.contains(n)) && !skip.contains(n)) n];
    debugPrint('E2E JOURNEYS: ${todo.join(' ')}');
    final failed = <String>[];
    for (final name in todo) {
      final started = DateTime.now();
      debugPrint('E2E JOURNEY START $name');
      try {
        await runE2E(t, journeys[name]!);
        debugPrint('E2E JOURNEY PASS $name (${DateTime.now().difference(started).inSeconds}s)');
      } on TestFailure catch (e) {
        failed.add(name);
        debugPrint('E2E JOURNEY FAIL $name (${DateTime.now().difference(started).inSeconds}s): '
            '${(e.message ?? '').replaceAll(RegExp(r'\s*\n\s*'), ' | ')}');
      }
    }
    debugPrint('E2E SUMMARY: ${todo.length - failed.length}/${todo.length} passed'
        '${failed.isEmpty ? '' : '; failed: ${failed.join(' ')}'}');
    if (failed.isNotEmpty) fail('journeys failed: ${failed.join(', ')}');
  }, timeout: Timeout.none);
}
