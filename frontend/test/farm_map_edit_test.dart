import 'package:app/core/offline/outbox.dart';
import 'package:app/features/farm/application/farm_controllers.dart';
import 'package:app/features/farm/data/farm_repository.dart';
import 'package:app/features/farm/domain/plot_grid.dart';
import 'package:app/features/farm/domain/treemap.dart';
import 'package:app/features/farm/presentation/farm_map_page.dart';
import 'package:app/features/farm/presentation/plot_grid_page.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// The farm map as a farmer uses it: draw a block that is not a rectangle, place wells, rename, delete, undo.

List<List<double>> _sq(double x, double y, double s) => [[x, y], [x + s, y], [x + s, y + s], [x, y + s]];

class _MapRepo extends FarmRepository {
  _MapRepo() : super(Dio(), Outbox(Dio()));
  final rows = <String, List<Map<String, dynamic>>>{'blocks': [], 'fields': [], 'plots': [], 'features': []};
  final deleted = <(String, Map<String, dynamic>)>[];
  int version = 1, _n = 0;
  PackedGrid? grid;
  final bulks = <(List<String>, String, String?)>[];

  Map<String, dynamic> row(String id) => rows.values.expand((x) => x).firstWhere((r) => r['id'] == id);

  @override
  Future<FarmLayout> layout(String farmId) async => FarmLayout.fromJson({
    'farm': {'id': 'f', 'name': 'Farm', 'layout_version': version, 'canvas': {'w': 1000, 'h': 1000, 'grid': 10}},
    for (final e in rows.entries) e.key: [for (final r in e.value) {...r}],
  });

  @override
  Future<FarmLayout> saveLayout(String farmId, int v, List<({String kind, Node node})> changed, {
    Map<String, FeatureLink> links = const {},
    Size? canvas,
    double? grid,
  }) async {
    for (final c in changed) {
      row(c.node.id)['shape'] = c.node.json['shape'];
      if (links[c.node.id] case final k?) row(c.node.id).addAll({'block_id': k.block, 'field_id': k.field});
    }
    version++;
    return layout(farmId);
  }

  @override
  Future<Node> create(String table, Map<String, dynamic> body) async {
    final r = {'id': 'new${++_n}', 'version': 1, ...body};
    rows[table]!.add(r);
    return Node(r);
  }

  @override
  Future<Node> update(String table, String id, Map<String, dynamic> body) async => Node(row(id)..addAll(body));

  @override
  Future<void> delete(String table, String id) async {
    deleted.add((table, row(id)));
    rows[table]!.removeWhere((r) => r['id'] == id);
  }

  @override
  Future<Node> restore(String table, String id) async {
    final r = deleted.firstWhere((x) => x.$2['id'] == id).$2;
    rows[table]!.add(r);
    return Node(r);
  }

  @override
  Future<List<Map<String, dynamic>>> lookups(String key) async => [
    {'id': 'tw', 'code': 'well', 'labels': {'en': 'Well'}},
    {'id': 'tr', 'code': 'road', 'labels': {'en': 'Road'}},
  ];

  @override
  Future<PackedGrid> plants(String plotId) async => grid!;
  @override
  Future<bool> bulk(String plotId, List<String> ids, String action, {String? blockedReason, String? varietyId, String? plantedOn}) async {
    bulks.add((ids, action, varietyId));
    return true;
  }

  @override
  Future<List<Map<String, dynamic>>> catalog(String kind) async => [{'id': 'v1', 'name': 'Bhagwa'}];
}

Future<void> _open(WidgetTester t, _MapRepo repo, Widget page) async {
  t.view.physicalSize = const Size(390, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [farmRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: page,
      ),
    ),
  );
  await t.pumpAndSettle();
}

/// Canvas point → screen, from what the painter is showing.
Offset _at(WidgetTester t, double x, double y) {
  final f = find.byKey(const Key('farm-map'));
  final p = t.widget<CustomPaint>(f).painter! as MapPainter;
  return t.getTopLeft(f) + (Offset(x, y) - p.origin) * p.scale;
}

Future<void> _key(WidgetTester t, String key) async {
  await t.ensureVisible(find.byKey(Key(key)));
  await t.pumpAndSettle();
  await t.tap(find.byKey(Key(key)));
  await t.pumpAndSettle();
}

Future<void> _dragTo(WidgetTester t, Offset from, Offset to) async {
  final g = await t.startGesture(from);
  for (var i = 1; i <= 10; i++) {
    await g.moveTo(Offset.lerp(from, to, i / 10)!);
    await t.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await t.pumpAndSettle();
}

Offset _pt(Map<String, dynamic> r, [int i = 0]) => Offset((r['shape'][i][0] as num).toDouble(), (r['shape'][i][1] as num).toDouble());

void main() {
  testWidgets('add a block, tap its seven corners, save', (t) async {
    final repo = _MapRepo();
    await _open(t, repo, const FarmMapPage(farmId: 'f'));
    await _key(t, 'map-add');
    await _key(t, 'add-area');
    await t.enterText(find.byKey(const Key('node-name')), 'F Block');
    await _key(t, 'node-save');
    const outline = [(100.0, 100.0), (800.0, 100.0), (900.0, 800.0), (450.0, 850.0), (430.0, 650.0), (230.0, 660.0), (110.0, 450.0)];
    for (final (x, y) in outline) {
      await t.tapAt(_at(t, x, y));
      await t.pump(const Duration(milliseconds: 400));
    }
    await _key(t, 'corners-done');
    await _key(t, 'layout-save');
    final shape = repo.rows['blocks']!.single['shape'] as List;
    expect([for (final p in shape) ((p as List)[0], p[1])], outline);
  });

  testWidgets('two wells added in a block: apart, only in that block, and each can be dragged', (t) async {
    final repo = _MapRepo();
    repo.rows['blocks']!.addAll([
      {'id': 'a', 'name': 'A', 'version': 1, 'shape': _sq(0, 0, 400)},
      {'id': 'b', 'name': 'B', 'version': 1, 'shape': _sq(500, 0, 400)},
    ]);
    await _open(t, repo, const FarmMapPage(farmId: 'f'));
    await t.tapAt(_at(t, 200, 200));
    await t.pumpAndSettle();
    // nothing drawn in the block yet: add by the button
    for (final name in ['Well 1', 'Well 2']) {
      if (find.byKey(const Key('map-add')).evaluate().isEmpty) {
        await t.tapAt(_at(t, 20, 380)); // empty land: unselect, the Add button is back
        await t.pumpAndSettle();
      }
      await _key(t, 'map-add');
      await _key(t, 'add-feature');
      await t.enterText(find.byKey(const Key('node-name')), name);
      await _key(t, 'node-type');
      await t.tap(find.text('Well').last);
      await t.pumpAndSettle();
      await _key(t, 'node-save');
    }
    final [w1, w2] = repo.rows['features']!;
    expect([w1['block_id'], w2['block_id']], ['a', 'a']);
    expect((_pt(w1) - _pt(w2)).distance, greaterThan(30));

    // drag the first one without selecting it first; the map must not move under the finger
    await _dragTo(t, _at(t, _pt(w1).dx, _pt(w1).dy), _at(t, 60, 60));
    await _key(t, 'layout-save');
    expect((_pt(w1) - const Offset(60, 60)).distance, lessThan(15));

    final s = LayoutState(base: await repo.layout('f'));
    expect(placeShapes(s, blockId: 'a').where((x) => x.kind == 'features'), hasLength(2));
    expect(placeShapes(s, blockId: 'b').where((x) => x.kind == 'features'), isEmpty);
    expect(placeShapes(s).where((x) => x.kind == 'features'), hasLength(2));
  });

  testWidgets('hold a block: rename, delete, undo', (t) async {
    final repo = _MapRepo();
    repo.rows['blocks']!.add({'id': 'a', 'name': 'Wrong', 'version': 3, 'shape': _sq(0, 0, 400)});
    repo.rows['fields']!.add({'id': 'x', 'block_id': 'a', 'name': 'F1', 'version': 1});
    await _open(t, repo, const FarmMapPage(farmId: 'f'));
    await t.longPressAt(_at(t, 200, 200));
    await t.pumpAndSettle();
    await _key(t, 'place-edit');
    await t.enterText(find.byKey(const Key('node-name')), 'C Block');
    await _key(t, 'node-save');
    expect(repo.row('a')['name'], 'C Block');

    await t.longPressAt(_at(t, 200, 200));
    await t.pumpAndSettle();
    await _key(t, 'place-delete');
    expect(find.textContaining('1 place inside it'), findsOneWidget);
    await _key(t, 'place-delete-confirm');
    expect(repo.rows['blocks'], isEmpty);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(repo.rows['blocks'], hasLength(1));
    expect(find.byKey(const Key('farm-map')), findsOneWidget);
  });

  testWidgets('moving a block takes its field and well along; switching off asks before dropping it', (t) async {
    final repo = _MapRepo();
    repo.rows['blocks']!.addAll([
      {'id': 'a', 'name': 'A', 'version': 1, 'shape': _sq(100, 100, 300)},
      {'id': 'b', 'name': 'B', 'version': 1, 'shape': _sq(600, 600, 300)},
    ]);
    repo.rows['fields']!.add({'id': 'x', 'block_id': 'a', 'name': 'F1', 'version': 1, 'shape': _sq(150, 150, 100)});
    repo.rows['features']!.add({'id': 'w', 'name': 'Well', 'type': 'tw', 'version': 1, 'shape': [[380, 380]]});
    await _open(t, repo, const FarmMapPage(farmId: 'f'));
    await _key(t, 'edit-layout');
    await _dragTo(t, _at(t, 250, 250), _at(t, 350, 250));
    await _key(t, 'edit-layout');
    await _key(t, 'map-keep');
    expect(_pt(repo.row('a')), const Offset(200, 100));
    expect(_pt(repo.row('x')), const Offset(250, 150));
    expect(_pt(repo.row('w')), const Offset(480, 380));
    expect(_pt(repo.row('b')), const Offset(600, 600));
  });

  testWidgets('crowded: a well on the selected block is dragged, not the block; the nearest of two; zoom; new owner', (t) async {
    final repo = _MapRepo();
    repo.rows['blocks']!.addAll([
      {'id': 'a', 'name': 'A', 'version': 1, 'shape': _sq(0, 0, 450)},
      {'id': 'b', 'name': 'B', 'version': 1, 'shape': _sq(500, 0, 450)},
    ]);
    repo.rows['features']!.addAll([
      {'id': 'w', 'name': 'Well', 'type': 'tw', 'block_id': 'a', 'version': 1, 'shape': [[200, 200]]},
      {'id': 'x', 'name': 'Near', 'type': 'tw', 'block_id': 'a', 'version': 1, 'shape': [[240, 200]]},
      {'id': 'r', 'name': 'Road', 'type': 'tr', 'block_id': 'a', 'version': 1, 'shape': [[100, 400], [900, 400]]},
    ]);
    await _open(t, repo, const FarmMapPage(farmId: 'f'));
    await _key(t, 'edit-layout');
    await t.tapAt(_at(t, 350, 80));
    await t.pumpAndSettle(); // block A selected
    final before = t.getSize(find.byKey(const Key('farm-map')));
    await _dragTo(t, _at(t, 190, 200), _at(t, 690, 200));
    expect(t.getSize(find.byKey(const Key('farm-map'))), before);
    await _key(t, 'layout-save');
    expect([_pt(repo.row('w')), _pt(repo.row('x')), _pt(repo.row('a'))], const [Offset(700, 200), Offset(240, 200), Offset.zero]);
    expect(repo.row('w')['block_id'], 'b', reason: 'belongs to the block it was dragged into');
    expect(repo.row('x')['block_id'], 'a');
    expect(repo.row('r')['block_id'], isNull, reason: 'a road across two blocks goes with neither');

    // two fingers zoom about the point between them; a drag then still lands where the finger is
    await _key(t, 'edit-layout');
    final c = _at(t, 240, 200);
    final f1 = await t.startGesture(c - const Offset(20, 0), pointer: 7), f2 = await t.startGesture(c + const Offset(20, 0), pointer: 8);
    for (var i = 1; i <= 10; i++) {
      await f1.moveTo(c - Offset(20.0 + 5 * i, 0));
      await f2.moveTo(c + Offset(20.0 + 5 * i, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await f1.up();
    await f2.up();
    await t.pumpAndSettle();
    expect((_at(t, 240, 200) - c).distance, lessThan(8));
    expect(find.byKey(const Key('map-zoom-fit')), findsOneWidget);
    expect(_pt((await repo.layout('f')).features.firstWhere((n) => n.id == 'x').json), const Offset(240, 200));
    await _dragTo(t, _at(t, 240, 200), _at(t, 300, 260));
    await _key(t, 'map-zoom-fit');
    await _key(t, 'layout-save');
    expect(_pt(repo.row('x')), const Offset(300, 260));
    expect(_pt(repo.row('a')), Offset.zero);
  });

  testWidgets('a block parked on another one leaves the wells there when it moves on', (t) async {
    final repo = _MapRepo();
    repo.rows['blocks']!.addAll([
      {'id': 'b', 'name': 'B', 'version': 1, 'shape': _sq(500, 100, 300)},
      {'id': 'a', 'name': 'A', 'version': 1, 'shape': _sq(100, 100, 300)},
    ]);
    repo.rows['features']!.addAll([
      {'id': 'wa', 'name': 'WA', 'type': 'tw', 'block_id': 'a', 'version': 1, 'shape': [[150, 350]]},
      {'id': 'wb', 'name': 'WB', 'type': 'tw', 'block_id': 'b', 'version': 1, 'shape': [[750, 150]]},
    ]);
    await _open(t, repo, const FarmMapPage(farmId: 'f'));
    await _key(t, 'edit-layout');
    await _dragTo(t, _at(t, 250, 250), _at(t, 650, 250));
    await _dragTo(t, _at(t, 650, 250), _at(t, 650, 650));
    await _key(t, 'layout-save');
    expect([_pt(repo.row('a')), _pt(repo.row('wa'))], const [Offset(500, 500), Offset(550, 750)]);
    expect([_pt(repo.row('b')), _pt(repo.row('wb'))], const [Offset(500, 100), Offset(750, 150)]);
  });

  testWidgets('select plants 1 to 2 of rows 1 to 2 and set their variety', (t) async {
    final repo = _MapRepo()
      ..grid = PackedGrid.fromJson({
        'plot_id': 'p',
        'layout': {'rows': 3, 'per_row': 4, 'code_prefix': 'P', 'numbering': 'snake'},
        'ids': [for (var i = 0; i < 12; i++) 'id$i'],
        'row': [for (var i = 0; i < 12; i++) i ~/ 4 + 1],
        'pos': [for (var i = 0; i < 12; i++) i % 4 + 1],
        for (final k in ['kind', 'status']) k: List.filled(12, 0),
        for (final k in ['health', 'variety']) k: List.filled(12, -1),
      });
    await _open(t, repo, const PlotGridPage(plotId: 'p'));
    await _key(t, 'grid-select-range');
    await t.enterText(find.byKey(const Key('range-row0')), '1');
    await t.enterText(find.byKey(const Key('range-row1')), '2');
    await t.enterText(find.byKey(const Key('range-from')), '1');
    await t.enterText(find.byKey(const Key('range-to')), '2');
    await _key(t, 'range-select');
    await _key(t, 'bulk-actions');
    await _key(t, 'bulk-set_variety');
    await _key(t, 'set-variety-v1');
    // snake: row 2 is numbered from the other end, so its plants 1–2 are the last two
    expect(repo.bulks.single.$1, ['id0', 'id1', 'id6', 'id7']);
    expect(repo.bulks.single.$2, 'set_variety');
    expect(repo.bulks.single.$3, 'v1');
  });

  test('shapes not drawn yet keep clear of drawn ones; nothing moves off the canvas', () {
    const parent = Rect.fromLTWH(0, 0, 1000, 1000);
    for (final d in const [Rect.fromLTWH(0, 0, 400, 1000), Rect.fromLTWH(0, 0, 1000, 1000)]) {
      expect(freeSpace(parent, [d]).overlaps(d), isFalse);
    }
    final m = moveTogether({'a': const [Offset(20, 50)], 'b': const [Offset(60, 90)]}, const Offset(-100, 10));
    expect(m, {'a': const [Offset(0, 60)], 'b': const [Offset(40, 100)]});
  });
}
