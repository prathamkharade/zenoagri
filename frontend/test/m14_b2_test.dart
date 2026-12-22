// M14-B2: the Today "+ Record" sheet per role (codes as in backend perm.Templates()).
import 'package:app/core/access/org_access.dart';
import 'package:app/features/work/presentation/record_sheet.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Set<String> _pick(List<String> mods, List<String> actions) => {
  for (final m in mods)
    for (final a in actions) '$m.$a',
};

const _all = ['view', 'create', 'edit', 'delete', 'export'];
const _rw = ['view', 'create', 'edit'];
const _field = [
  'catalog', 'structure', 'plants', 'crops', 'observations', 'activities', 'harvest', 'attendance', 'weather', //
  'tests', 'waste', 'ecology', 'risks',
];
const _moneyMods = [
  'purchases', 'sales', 'expenses', 'payments', 'budgets', 'finance_records', 'worker_money', 'parties', 'ledger', //
  'loans', 'market',
];

const _every = ['activity', 'observation', 'harvest', 'sale', 'expense', 'payment', 'attendance', 'reading', 'visitor'];

/// role → (codes, see_money, expected sheet entries in order)
final _roles = <String, (bool Function(String), bool, List<String>)>{
  'owner': ((_) => true, true, _every),
  'supervisor': (
    _pick([..._field, 'livestock'], _rw)
        .union(_pick(['people', 'stock', 'trips', 'assets', 'water', 'energy', 'alerts', 'market', 'visitors'], _rw))
        .contains,
    false,
    ['activity', 'observation', 'harvest', 'attendance', 'reading', 'visitor'],
  ),
  'field worker': (
    _pick(['activities', 'observations', 'harvest', 'attendance'], ['view', 'create']).contains,
    false,
    ['activity', 'observation', 'harvest', 'attendance'],
  ),
  'accountant': (_pick(_moneyMods, _all).contains, true, ['sale', 'expense', 'payment']),
  // a money role whose see_money was turned off keeps no money entry
  'accountant without see_money': (_pick(_moneyMods, _all).contains, false, const []),
  'storekeeper': (_pick(['purchases', 'harvest', 'assets'], ['view', 'create']).contains, false, ['harvest']),
  'viewer': ((c) => c.endsWith('.view'), false, const []),
};

void main() {
  for (final MapEntry(key: role, value: (can, money, want)) in _roles.entries) {
    test('Record options for $role', () {
      expect([for (final o in recordOptions(can, seeMoney: money)) o.key], want);
    });
  }

  for (final role in ['owner', 'field worker', 'accountant']) {
    testWidgets('Record sheet shows the entries of $role', (t) async {
      final (can, money, want) = _roles[role]!;
      await t.pumpWidget(
        ProviderScope(
          overrides: [canProvider.overrideWith((ref, code) => can(code)), seeMoneyProvider.overrideWithValue(money)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Consumer(
              builder: (c, ref, _) => Scaffold(
                body: TextButton(
                  key: const Key('open'),
                  onPressed: () => showRecordSheet(c, ref),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const Key('open')));
      await t.pumpAndSettle();
      for (final k in _every) {
        expect(find.byKey(Key('record-$k')), want.contains(k) ? findsOneWidget : findsNothing, reason: k);
      }
    });
  }
}
