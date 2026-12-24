import 'dart:convert';
import 'dart:io';

import 'package:app/core/pagination/paged.dart';
import 'package:app/features/assets/application/assets_controllers.dart';
import 'package:app/features/assets/presentation/asset_specs.dart';
import 'package:app/features/harvest/application/harvest_controllers.dart';
import 'package:app/features/ledger/data/ledger_repository.dart';
import 'package:app/features/loans/data/loans_repository.dart';
import 'package:app/features/money/application/money_controllers.dart';
import 'package:app/features/records/application/records_controllers.dart';
import 'package:app/features/stock/application/stock_controllers.dart';
import 'package:app/features/team/application/team_controllers.dart';
import 'package:app/features/work/application/work_controllers.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:app/shared/data/entity_api.dart';
import 'package:app/shared/widgets/paged_list_view.dart';
import 'package:app/shared/widgets/place_picker.dart';
import 'package:app/shared/widgets/record_form.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Farm Home (blocks North, South; North has fields F1, F2; F1 has plot P1) and, with [farms] 2, Away.
class _Api extends EntityApi {
  _Api({this.farms = 1, this.rowsOf = const []}) : super(Dio());
  final int farms;
  final List<Map<String, dynamic>> rowsOf;
  final queries = <ListQuery>[];

  @override
  Future<PageData<ApiRow>> list(String path, ListQuery q, String? cursor) async {
    queries.add(q);
    return PageData([
      for (final r in rowsOf)
        if ('${r['name']}'.toLowerCase().contains(q.q.toLowerCase())) ApiRow(r),
    ]);
  }

  @override
  Future<FieldOptions> lookups(String list, String lang) async => const [('t1', 'Pump'), ('t2', 'Tractor')];

  @override
  Future<List<Map<String, dynamic>>> rows(String path) async {
    final u = Uri.parse(path);
    return switch (u.path) {
      '/v1/farms' => [
        {'id': 'home', 'name': 'Home'},
        if (farms > 1) {'id': 'away', 'name': 'Away'},
      ],
      '/v1/blocks' when path.contains('home') => [
        {'id': 'n', 'name': 'North'},
        {'id': 's', 'name': 'South'},
      ],
      '/v1/fields' when path.contains('home') => [
        {'id': 'f1', 'block_id': 'n', 'name': 'F1'},
        {'id': 'f2', 'block_id': 'n', 'name': 'F2'},
      ],
      '/v1/plots' when path.contains('=f1') || path.contains('=n') => [
        {'id': 'p1', 'field_id': 'f1', 'name': 'P1'},
      ],
      _ => const [],
    };
  }
}

Widget _app(_Api api, Widget home, {double scale = 1}) => ProviderScope(
  overrides: [entityApiProvider.overrideWithValue(api)],
  child: MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (c, child) => MediaQuery(
      data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Scaffold(body: home),
  ),
);

Future<void> _choose(WidgetTester t, String key, String text) async {
  await t.ensureVisible(find.byKey(Key(key)));
  await t.pumpAndSettle();
  await t.tap(find.byKey(Key(key)));
  await t.pumpAndSettle();
  await t.tap(find.text(text).last);
  await t.pumpAndSettle();
}

void main() {
  test('every list asks its endpoint for a sort the API test accepts', () {
    final file = File('../backend/internal/server/testdata/app_lists.json');
    final lists = (jsonDecode(file.readAsStringSync()) as Map).cast<String, dynamic>();
    final c = ProviderContainer();
    addTearDown(c.dispose);
    void check(String path, ListQuery q) {
      final want = lists[path] as Map?;
      expect(want, isNotNull, reason: '$path: add it to app_lists.json');
      expect(q.sort ?? '', want!['sort'], reason: path);
      expect((want['filters'] as Map).keys, containsAll(q.filters.keys), reason: path);
    }

    for (final p in ['items', 'purchase-requests', 'rfqs', 'purchases', 'trips', 'parties', 'approvals']) {
      check('/v1/$p', StockListController('/v1/$p').initialQuery);
    }
    for (final p in ['assets', 'meters', 'devices']) {
      check('/v1/$p', AssetListController('/v1/$p').initialQuery);
    }
    for (final p in ['people', 'worker-ledger', 'expenses', 'payments', 'budgets']) {
      check('/v1/$p', MoneyListController((path: '/v1/$p', person: null)).initialQuery);
    }
    for (final p in ['lots', 'sales']) {
      check('/v1/$p', HarvestListController('/v1/$p').initialQuery);
    }
    for (final p in ['absences', 'knowledge', 'documents', 'incidents', 'waste-records']) {
      check('/v1/$p', RecordListController('/v1/$p').initialQuery);
    }
    for (final t in ['activities', 'observations', 'schedules', 'crop_batches', 'animals', 'animal_groups']) {
      check('/v1/${t.replaceAll('_', '-')}', WorkListController(t).initialQuery);
    }
    check('/v1/loans', LoanListController().initialQuery);
    check('/v1/finance-records', FinanceListController().initialQuery);
    check('/v1/ledger/journals', JournalListController().initialQuery);
    check('/v1/org/members', MembersController().initialQuery);
  });

  Widget list(_Api api) => EntityList(
    path: '/v1/x',
    search: true,
    empty: const Text('nothing yet'),
    filters: [
      ListFilter('type', 'Type', load: () => api.lookups('asset_type', 'en')),
      const ListFilter.toggle('service_due', 'Service due'),
      const ListFilter.date('date', 'Date'),
      const ListFilter.place('Place'),
    ],
    item: (c, r) => ListTile(title: Text(r.s('name'))),
  );

  for (final (size, scale) in [(const Size(320, 568), 1.5), (const Size(1280, 800), 1.0)]) {
    testWidgets('search and filter chips change the query and clear again (${size.width} × text $scale)', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      final api = _Api(rowsOf: [{'id': '1', 'name': 'Drip pump'}]);
      await t.pumpWidget(_app(api, list(api), scale: scale));
      await t.pumpAndSettle();
      expect(find.text('Drip pump'), findsOneWidget);

      await _choose(t, 'filter-type', 'Pump');
      expect(api.queries.last.filters, {'type': 't1'});
      expect(find.text('Type: Pump'), findsOneWidget);
      await t.ensureVisible(find.byKey(const Key('filter-service_due')));
      await t.tap(find.byKey(const Key('filter-service_due')));
      await t.pumpAndSettle();
      expect(api.queries.last.filters, {'type': 't1', 'service_due': 'true'});
      await _choose(t, 'filter-date', 'This year');
      final y = DateTime.now().year;
      expect(api.queries.last.filters['date][gte'], '$y-01-01');
      expect(api.queries.last.filters['date][lte'], '$y-12-31');

      // the place sheet: a field picked directly; only the most exact level is sent
      await t.ensureVisible(find.byKey(const Key('filter-place')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('filter-place')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('filter-farm_id')), findsNothing, reason: 'one farm: nothing to choose');
      await _choose(t, 'filter-field_id', 'North › F1');
      await t.ensureVisible(find.byKey(const Key('filter-place-show')));
      await t.tap(find.byKey(const Key('filter-place-show')));
      await t.pumpAndSettle();
      expect(api.queries.last.filters['field_id'], 'f1');
      expect(api.queries.last.filters.keys, isNot(contains('block_id')));
      expect(find.text('Place: North › F1'), findsOneWidget);

      await t.enterText(find.byKey(const Key('list-search')), 'zzz');
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
      expect(api.queries.last.q, 'zzz');
      expect(api.queries.last.filters['type'], 't1', reason: 'search keeps the filters');
      expect(find.text('nothing yet'), findsNothing);
      expect(find.text('Nothing matches'), findsOneWidget);
      await t.ensureVisible(find.byKey(const Key('clear-filters')));
      await t.tap(find.byKey(const Key('clear-filters')));
      await t.pumpAndSettle();
      expect(api.queries.last, const ListQuery());
      expect(find.text('Drip pump'), findsOneWidget);
      expect(find.text('zzz'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('record form asks farm, block, field and plot; sends all four, and nothing when untouched', (t) async {
    Map<String, dynamic>? out;
    Future<void> open(_Api api, {Map<String, dynamic>? row, bool required = false}) async {
      out = null;
      await t.pumpWidget(_app(api, const SizedBox(), scale: 1)); // a fresh scope
      await t.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [entityApiProvider.overrideWithValue(api)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (c) => TextButton(
                onPressed: () async => out = await showRecordForm(
                  c,
                  title: 'x',
                  initial: row,
                  fields: [FieldSpec('place', 'Place', FieldKind.place, required: required, level: PlaceLevel.field)],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
    }

    Future<void> save() async {
      await t.tap(find.byKey(const Key('form-save')));
      await t.pumpAndSettle();
    }

    await open(_Api());
    await save();
    expect(out, {'farm_id': 'home'}, reason: 'the only farm is filled in');

    await open(_Api(farms: 2), required: true);
    await save();
    expect(find.text('Required'), findsOneWidget, reason: 'a soil test needs at least a field');
    await _choose(t, 'form-farm_id', 'Home');
    await _choose(t, 'form-block_id', 'North');
    await _choose(t, 'form-plot_id', 'F1 › P1');
    await save();
    expect(out, {'farm_id': 'home', 'block_id': 'n', 'field_id': 'f1', 'plot_id': 'p1'});

    const row = {'farm_id': 'home', 'block_id': 'n', 'field_id': 'f1', 'plot_id': 'p1'};
    await open(_Api(farms: 2), row: row);
    await save();
    expect(out, isEmpty);
    await open(_Api(farms: 2), row: row);
    await _choose(t, 'form-block_id', 'South');
    await save();
    expect(out, {'farm_id': 'home', 'block_id': 's', 'field_id': null, 'plot_id': null});
  });

  test('a meter\'s place is sent as its target', () {
    expect(AssetSpecs.toTarget({'name': 'M', 'farm_id': 'h', 'block_id': 'n', 'field_id': 'f1'}),
        {'name': 'M', 'farm_id': 'h', 'target_type': 'field', 'target_id': 'f1'});
    expect(AssetSpecs.toTarget({'farm_id': 'h'}), {'farm_id': 'h', 'target_type': ''});
    expect(AssetSpecs.toTarget({'target_id': 'asset|p'}), {'target_type': 'asset', 'target_id': 'p'});
    const fitted = {'farm_id': 'h', 'block_id': 'n', 'field_id': null, 'plot_id': null, 'target_type': 'asset', 'target_id': 'p'};
    expect(AssetSpecs.toForm(fitted)['target_id'], 'asset|p');
    expect(AssetSpecs.toTarget({'name': 'new'}, fitted), {'name': 'new'}, reason: 'the place is untouched');
    expect(AssetSpecs.toTarget({'target_id': null}, fitted), {'farm_id': 'h', 'target_type': 'block', 'target_id': 'n'},
        reason: 'taken off the machine: it stays where it was');
    expect(AssetSpecs.toForm({'target_type': 'block', 'target_id': 'n'})['target_id'], isNull);
  });
}
