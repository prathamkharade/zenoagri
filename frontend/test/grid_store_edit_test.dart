// Plant grid: row 1 at the bottom, side texts, planting in gaps, counts, old grids without these settings.
// Store: an entry and an item are edited and deleted; entries of other records are not.
import 'dart:io';

import 'package:app/core/access/org_access.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/features/farm/data/farm_repository.dart';
import 'package:app/features/farm/domain/plot_grid.dart';
import 'package:app/features/farm/presentation/grid_painter.dart';
import 'package:app/features/farm/presentation/plot_grid_page.dart';
import 'package:app/features/stock/data/stock_repository.dart';
import 'package:app/features/stock/presentation/item_page.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 3 rows of 4: place 1 of row 1 is a gap (its old plant was dead), row 1 also has a sick and a blocked place, row 2 a dead plant.
PackedGrid _grid([Map<String, dynamic> layout = const {}]) => PackedGrid.fromJson({
  'plot_id': 'p1',
  'plants_version': 1,
  'layout': {'rows': 3, 'per_row': 4, 'code_prefix': 'B', ...layout},
  'ids': [for (var i = 0; i < 12; i++) 'id$i'],
  'row': [for (var i = 0; i < 12; i++) i ~/ 4 + 1],
  'pos': [for (var i = 0; i < 12; i++) i % 4 + 1],
  'kind': [1, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  'status': [2, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0],
  'health': List.filled(12, -1),
  'variety': [0, 0, -1, 0, 0, 0, 0, 0, -1, -1, -1, -1],
  'varieties': ['v1'],
  'flagged': [0, 1],
});

class _Farm extends FarmRepository {
  _Farm(this.grid) : super(Dio(), Outbox(Dio()));
  PackedGrid grid;
  final bulks = <(List<String>, String)>[];
  final views = <Map<String, dynamic>>[];

  @override
  Future<PackedGrid> plants(String plotId) async => grid;
  @override
  Future<Map<String, String>> varietyNames() async => {'v1': 'Alphonso'};
  @override
  Future<bool> bulk(String plotId, List<String> ids, String action, {String? blockedReason, String? varietyId, String? plantedOn}) async {
    bulks.add((ids, action));
    return true;
  }

  @override
  Future<void> saveGridView(String plotId, Map<String, dynamic> body) async {
    views.add(body);
    grid = _grid({...grid.layout, ...body});
  }
}

class _Stock extends StockRepository {
  _Stock() : super(Dio());
  final calls = <(String, String, Object?)>[];

  @override
  Future<PageData<StockRow>> list(String path, ListQuery q, String? cursor, {Map<String, String> extra = const {}}) async =>
      PageData(switch (path) {
        '/v1/features' => [
          StockRow({'id': 'st1', 'name': 'Main store'}),
          StockRow({'id': 'st2', 'name': 'Field shed'}),
        ],
        '/v1/stock-moves' => [
          StockRow({'id': 'm1', 'kind': 'issue', 'qty': -5, 'unit_cost': 6, 'date': '2026-12-01', 'notes': '', 'store_id': 'gone', 'version': 3}),
          StockRow({'id': 'm2', 'kind': 'transfer', 'qty': 8, 'date': '2026-12-02', 'notes': '', 'store_id': 'st2', 'other_store_id': 'st1', 'version': 1}),
          StockRow({'id': 'm3', 'kind': 'purchase_in', 'qty': 50, 'date': '2026-11-30', 'notes': '', 'ref_entity': 'purchases', 'version': 1}),
        ],
        _ => <StockRow>[],
      });

  @override
  Future<StockRow> get(String path) async =>
      StockRow({'id': 'i1', 'name': 'Urea', 'unit': 'kg', 'balance': 45, 'store_id': 'st1', 'stores': [], 'version': 1});
  @override
  Future<StockRow> editMove(String id, Map<String, dynamic> body) async {
    calls.add(('edit', id, body));
    return StockRow({'id': 'i1'});
  }

  @override
  Future<StockRow> deleteMove(String id) async {
    calls.add(('delete', id, null));
    return StockRow({'id': 'i1'});
  }

  @override
  Future<void> deleteItem(String id, {bool writeOff = false}) async => calls.add(('item', id, writeOff));
}

class _Access extends OrgAccessController {
  @override
  Future<OrgAccess> build() async => const OrgAccess(isOwner: true, seeMoney: true, codes: {});
}

Future<void> _pump(WidgetTester t, Widget page, {_Farm? farm, _Stock? stock}) async {
  t.view.physicalSize = const Size(500, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        if (farm != null) farmRepositoryProvider.overrideWithValue(farm),
        if (stock != null) stockRepositoryProvider.overrideWithValue(stock),
        orgAccessProvider.overrideWith(_Access.new),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(onPressed: () => Navigator.push(c, MaterialPageRoute<void>(builder: (_) => page)), child: const Text('open')),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.tap(f);
  await t.pumpAndSettle();
}

Finder _key(String k) => find.byKey(Key(k));
String _count(WidgetTester t, String k) =>
    t.widgetList<Text>(find.descendant(of: _key('count-$k'), matching: find.byType(Text))).last.data!;

void main() {
  setUpAll(() async => LocalCache.initAt(Directory.systemTemp.createTempSync('gridstore').path));

  test('row 1 at the bottom: lines, hits and rectangles count from the other end', () {
    final top = _grid(), g = _grid({'row1': 'bottom', 'stagger': true});
    expect(top.row1AtBottom, isFalse, reason: 'an old grid has nothing saved');
    expect(top.indexAtPoint(const Offset(1.5, 0.5)), 1);
    expect(g.cellOrigin(1, 1), const Offset(0, 2));
    expect(g.cellOrigin(2, 1), const Offset(0.5, 1), reason: 'every second line from the top is shifted');
    expect(g.indexAtPoint(const Offset(1.5, 2.5)), 1);
    expect(g.indexAtPoint(const Offset(1.5, 0.5)), 9);
    expect(g.inRect(const Rect.fromLTRB(0.1, 0.1, 1.9, 0.9)), [8, 9]);
    expect(PlotGridPainter.rowNumberStep(0.6), 1);
    expect(PlotGridPainter.rowNumberStep(3), 5);
    expect(PlotGridPainter.rowNumberStep(60), 100);
  });

  test('counts: gaps and blocked places are not plants; each place counts once', () {
    final c = _grid().counts();
    expect((c.places, c.vacant, c.blocked, c.plants), (12, 1, 1, 10));
    expect((c.healthy, c.sick, c.dead, c.flagged), (8, 1, 1, 1));
    expect(c.byVariety, [6]);
    expect(c.noVariety, 4);
  });

  testWidgets('the numbers and texts move and zoom with the grid; tapping still hits the right plant', (t) async {
    final farm = _Farm(_grid({'row1': 'bottom', 'label_top': 'Near bandh'}));
    await _pump(t, const PlotGridPage(plotId: 'p1'), farm: farm);
    final origin = t.getTopLeft(_key('plot-grid'));
    await t.dragFrom(origin + const Offset(60, 200), const Offset(40, 30));
    await t.pumpAndSettle();
    final moved = t.getTopLeft(_key('plot-grid'));
    expect(moved, isNot(origin));
    await _tap(t, find.byType(FilterChip)); // drag-select mode does not disturb a tap
    await t.tapAt(moved + const Offset(12, 60)); // third line = row 1
    await t.pumpAndSettle();
    expect(find.text('Act on 1 selected'), findsOneWidget);
    await _tap(t, _key('bulk-actions'));
    expect(find.text('Add a new plant in the gap'), findsOneWidget);
    await _tap(t, _key('bulk-plant'));
    expect(farm.bulks.single.$1, ['id0']);
    expect(farm.bulks.single.$2, 'plant');
    expect((farm.grid.kind[0], farm.grid.status[0]), (PackedGrid.kTree, PackedGrid.sAlive));
  });

  testWidgets('no gap selected: no add-plant action', (t) async {
    await _pump(t, const PlotGridPage(plotId: 'p1'), farm: _Farm(_grid()));
    await t.tapAt(t.getTopLeft(_key('plot-grid')) + const Offset(36, 12));
    await t.pumpAndSettle();
    await _tap(t, _key('bulk-actions'));
    expect(_key('bulk-plant'), findsNothing);
    expect(_key('bulk-dead'), findsOneWidget);
  });

  testWidgets('menu: row 1 and the texts are saved; plant count adds up', (t) async {
    final farm = _Farm(_grid());
    await _pump(t, const PlotGridPage(plotId: 'p1'), farm: farm);
    await _tap(t, _key('grid-menu'));
    await _tap(t, _key('grid-row1'));
    await _tap(t, _key('grid-row1-bottom'));
    await _tap(t, _key('grid-menu'));
    await _tap(t, _key('grid-texts'));
    await t.enterText(_key('grid-text-top'), ' Near bandh ');
    await _tap(t, _key('grid-texts-save'));
    expect(farm.views, [
      {'row1': 'bottom'},
      {'label_top': 'Near bandh', 'label_bottom': ''},
    ]);
    await _tap(t, _key('grid-counts'));
    expect(_count(t, 'plants'), '10');
    expect(find.text('12 places − 1 vacant − 1 blocked = 10 plants'), findsOneWidget);
    expect((_count(t, 'healthy'), _count(t, 'sick'), _count(t, 'dead')), ('8', '1', '1'));
    expect(find.text('Alphonso'), findsOneWidget);
  });

  testWidgets('entry: only what changed is sent; a deleted store stays on it', (t) async {
    final stock = _Stock();
    await _pump(t, const ItemPage(itemId: 'i1'), stock: stock);
    await _tap(t, _key('entry-m1'));
    expect(t.widget<TextField>(_key('move-qty')).controller!.text, '5');
    await t.enterText(_key('move-qty'), '7');
    await _tap(t, _key('move-save'));
    await _tap(t, _key('entry-m2'));
    await t.enterText(_key('move-qty'), '6');
    await _tap(t, _key('move-save'));
    expect('${stock.calls}', '${[
      ('edit', 'm1', {'qty': 7, 'version': 3}),
      ('edit', 'm2', {'qty': 6, 'version': 1}),
    ]}');
  });

  testWidgets('entry deleted after a question; an entry of a purchase only explains itself', (t) async {
    final stock = _Stock();
    await _pump(t, const ItemPage(itemId: 'i1'), stock: stock);
    expect(_key('entry-menu-m3'), findsNothing);
    await _tap(t, _key('entry-m3'));
    expect(find.textContaining('made by a purchase'), findsOneWidget);
    await _tap(t, _key('entry-menu-m1'));
    await _tap(t, find.text('Delete entry'));
    expect(stock.calls, isEmpty);
    await _tap(t, _key('confirm-delete'));
    expect(stock.calls.single, ('delete', 'm1', null));
  });

  testWidgets('item deleted: stock left is named and written off, the page closes', (t) async {
    final stock = _Stock();
    await _pump(t, const ItemPage(itemId: 'i1'), stock: stock);
    await _tap(t, _key('item-menu'));
    await _tap(t, _key('item-delete'));
    expect(find.textContaining('45 kg'), findsWidgets);
    await _tap(t, _key('confirm-delete'));
    expect(stock.calls.single, ('item', 'i1', true));
    expect(find.text('open'), findsOneWidget);
  });
}
