// Journey: a crowded farm map. Two farms; the first with four blocks, twelve fields, plots and one of every kind of
// well, building, shed and store (plus a road and a fence). Everything is dragged around everything else at the farm,
// block and field level, also zoomed in. After each Save the server must hold exactly the expected places: what was
// dragged moved, what was not stayed, and a feature belongs to the block it now lies in.
import 'dart:math' as math;

import 'package:app/features/farm/presentation/farm_map_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

typedef _Row = Map<String, dynamic>;

final _map = find.byKey(const Key('farm-map'));

MapPainter _painter(WidgetTester t) => t.widget<CustomPaint>(_map).painter! as MapPainter;
Offset _at(WidgetTester t, Offset p) => t.getTopLeft(_map) + (p - _painter(t).origin) * _painter(t).scale;

List<Offset> _shape(_Row r) => [
  for (final p in (r['shape'] as List).cast<List<dynamic>>()) Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
];

List<List<double>> _box(double x, double y, double w, double h) => [
  [x, y], [x + w, y], [x + w, y + h], [x, y + h],
];

Future<void> _drag(WidgetTester t, Offset from, Offset to) async {
  final a = _at(t, from), b = _at(t, to);
  final g = await t.startGesture(a);
  for (var i = 1; i <= 8; i++) {
    await g.moveTo(Offset.lerp(a, b, i / 8)!);
    await t.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await settle(t);
}

Future<void> _look(WidgetTester t, String name) async {
  debugPrint('E2E SCREEN $name');
  await t.pump(const Duration(seconds: 2));
}

Future<void> farmMapManyJourney(WidgetTester t) async {
  final run = runId();
  step('setup: two farms, 4 blocks, 12 fields, 3 plots, 17 features (API)');
  final o = await newOrg('e2emany');
  await o.setPlan('large');
  final types = {
    for (final x in ((await o.get('/v1/ref/lookups/feature_type'))['items'] as List).cast<_Row>()) x['code'] as String: x['id'] as String,
  };
  final farm = await o.post('/v1/farms', {'name': 'Big $run'});
  final other = await o.post('/v1/farms', {'name': 'Second $run'});
  final blocks = <_Row>[], fields = <_Row>[], plots = <_Row>[], points = <_Row>[];
  for (final (i, n) in ['A', 'B', 'C', 'D'].indexed) {
    final b = await o.post('/v1/blocks', {
      'farm_id': farm['id'], 'name': 'Block $n', 'shape': _box(20.0 + 500 * (i % 2), 20.0 + 500 * (i ~/ 2), 460, 460),
    });
    blocks.add(b);
    for (var k = 1; k <= 3; k++) {
      fields.add(await o.post('/v1/fields', {'block_id': b['id'], 'name': '$n$k', 'area_m2': 4000 * k}));
    }
  }
  for (var k = 1; k <= 3; k++) {
    plots.add(await o.post('/v1/plots', {'field_id': fields[0]['id'], 'name': 'P$k', 'area_m2': 1000}));
  }
  // cells of a 6 × 6 grid over the farm; the features start in the first ones
  Offset cell(int i) => Offset(90.0 + 165 * (i % 6), 90.0 + 165 * (i ~/ 6));
  String? blockAt(Offset p, List<_Row> bs) => bs.where((b) {
    final s = _shape(b);
    return p.dx > s[0].dx && p.dx < s[2].dx && p.dy > s[0].dy && p.dy < s[2].dy;
  }).firstOrNull?['id'] as String?;
  const kinds = ['well', 'borewell', 'tank', 'pond', 'building', 'store', 'gate', 'shed', 'cold_store', 'solar_array', 'coop',
    'well', 'building', 'shed', 'store'];
  for (final (i, k) in kinds.indexed) {
    points.add(await o.post('/v1/features', {
      'farm_id': farm['id'], 'name': '$k ${i + 1}', 'type': types[k], 'block_id': blockAt(cell(i), blocks),
      'shape': [[cell(i).dx, cell(i).dy]],
    }));
  }
  final road = await o.post('/v1/features', {
    'farm_id': farm['id'], 'name': 'Road', 'type': types['road'], 'shape': [[500, 0], [500, 1000]],
  });
  final fence = await o.post('/v1/features', {
    'farm_id': farm['id'], 'name': 'Fence', 'type': types['fence'], 'shape': [[0, 500], [1000, 500]],
  });
  for (final (i, n) in ['X', 'Y'].indexed) {
    await o.post('/v1/blocks', {'farm_id': other['id'], 'name': 'Block $n', 'shape': _box(50.0 + 450 * i, 100, 400, 700)});
    await o.post('/v1/features', {
      'farm_id': other['id'], 'name': 'Well $n', 'type': types['well'], 'shape': [[200.0 + 450 * i, 300]],
    });
  }

  Future<Map<String, _Row>> read(_Row f) async {
    final d = await o.get('/v1/farms/${f['id']}/layout');
    return {for (final k in ['blocks', 'fields', 'plots', 'features']) for (final r in (d[k] as List).cast<_Row>()) r['id'] as String: r};
  }

  /// Every drawn place is where [want] says (first corner, 15 units: a drag snaps to the grid of 10).
  void check(Map<String, _Row> got, Map<String, Offset> want) {
    for (final e in want.entries) {
      final r = got[e.key]!;
      expect((_shape(r).first - e.value).distance, lessThan(15), reason: '${r['name']}: ${_shape(r).first}, wanted ${e.value}');
    }
  }

  await startAs(t, o.owner);
  await goMore(t, 'more-farm');
  await pumpUntil(t, find.text('Big $run'));
  expect(find.text('Second $run'), findsOneWidget);
  Future<void> openMap(_Row f) async {
    GoRouter.of(t.element(find.byKey(Key('farm-menu-${f['id']}')))).push('/more/farm/${f['id']}').ignore();
    await pumpUntil(t, _map);
    await settle(t);
  }

  Future<void> save() async {
    await tapKey(t, const Key('layout-save'));
    await pumpUntil(t, find.text('Saved'));
    await noSnackBar(t);
  }

  await openMap(farm);
  final otherBefore = await read(other);
  final want = <String, Offset>{
    for (final r in [...blocks, ...points, road, fence]) r['id'] as String: _shape(r).first,
  };

  step('farm level: 15 wells and buildings, each dragged to another free place with a block selected');
  await _look(t, 'many_start');
  await tapKey(t, const Key('edit-layout'));
  await t.tapAt(_at(t, const Offset(40, 40)));
  await settle(t);
  final rnd = math.Random(7);
  final free = [for (var i = kinds.length; i < 36; i++) i];
  final where = [for (var i = 0; i < kinds.length; i++) i];
  for (final i in [for (var i = 0; i < kinds.length; i++) i]..shuffle(rnd)) {
    final to = free.removeAt(rnd.nextInt(free.length));
    await _drag(t, want[points[i]['id']]!, cell(to));
    free.add(where[i]);
    where[i] = to;
    want[points[i]['id'] as String] = cell(to);
  }
  await _look(t, 'many_shuffled');
  await save();
  var got = await read(farm);
  check(got, want);
  for (final p in points) {
    expect(got[p['id']]!['block_id'], blockAt(want[p['id']]!, blocks), reason: '${p['name']} belongs to the block it lies in');
  }
  expect([got[road['id']]!['block_id'], got[fence['id']]!['block_id']], [null, null]);

  step('blocks swap places, over one another, each with its own wells and buildings');
  await tapKey(t, const Key('edit-layout'));
  // taken by bare ground: a finger on a well or building would (rightly) move that one
  Offset grip(_Row b) => _gripOf(t, _painter(t).shapes.firstWhere((x) => x.node.id == b['id']));
  Future<void> move(_Row b, Offset to) async {
    final d = to - want[b['id']]!, g = grip(b);
    final mine = [for (final p in points) if (got[p['id']]!['block_id'] == b['id']) p['id'] as String];
    await _drag(t, g, g + d);
    for (final id in [b['id'] as String, ...mine]) {
      want[id] = want[id]! + d;
    }
  }

  final home = [for (final b in blocks) want[b['id']]!];
  await move(blocks[0], const Offset(270, 1050)); // A out of the way, below the farm
  await move(blocks[3], home[0]); // D to A's place, across the others
  await move(blocks[0], home[3]);
  await move(blocks[1], const Offset(270, 1050));
  await move(blocks[2], home[1]);
  await move(blocks[1], home[2]);
  await _look(t, 'many_swapped');
  await save();
  got = await read(farm);
  check(got, want);

  step('zoomed in (buttons and two fingers): drag a small thing precisely, then show everything');
  await tapKey(t, const Key('edit-layout'));
  final one = points[7], from = want[one['id']]!;
  await tapKey(t, const Key('map-zoom-in'));
  final c = _at(t, from);
  final mid = t.getCenter(_map);
  await _pan(t, mid, mid + (mid - c));
  final s0 = _painter(t).scale;
  final f1 = await t.startGesture(mid - const Offset(30, 0), pointer: 91), f2 = await t.startGesture(mid + const Offset(30, 0), pointer: 92);
  for (var i = 1; i <= 8; i++) {
    await f1.moveTo(mid - Offset(30.0 + 5 * i, 0));
    await f2.moveTo(mid + Offset(30.0 + 5 * i, 0));
    await t.pump(const Duration(milliseconds: 16));
  }
  await f1.up();
  await f2.up();
  await settle(t);
  expect(_painter(t).scale, greaterThan(s0 * 1.3));
  await _look(t, 'many_zoomed');
  await _drag(t, from, from + const Offset(40, 30));
  want[one['id'] as String] = from + const Offset(40, 30);
  await tapKey(t, const Key('map-zoom-fit'));
  await save();
  got = await read(farm);
  check(got, want);

  step('inside a block: its three fields and what stands in it, around one another');
  final a = blocks[0];
  await t.tapAt(_at(t, grip(a)));
  await pumpUntil(t, find.widgetWithText(TextButton, 'Block A'));
  await settle(t);
  List<_Row> shownAreas(String kind) => [for (final x in _painter(t).shapes) if (x.kind == kind) x.node.json];
  expect(shownAreas('fields'), hasLength(3));
  final inA = [for (final p in points) if (got[p['id']]!['block_id'] == a['id']) p];
  expect({for (final x in _painter(t).shapes) if (x.node.type != types['road'] && x.node.type != types['fence'] && x.kind == 'features') x.node.id},
      {for (final p in inA) p['id']});
  await tapKey(t, const Key('edit-layout'));
  final fieldWant = <String, Offset>{};
  final a0 = want[a['id']]!;
  // the fields become 120-wide columns one by one; each is taken by its bottom right part
  for (final (i, f) in fields.take(3).indexed) {
    Placed now() => _painter(t).shapes.firstWhere((x) => x.node.id == f['id']);
    await t.tapAt(_at(t, _gripOf(t, now())));
    await settle(t);
    if (!now().auto || i > 0) expect(find.byKey(const Key('sel-edit')), findsOneWidget);
    await tapKey(t, const Key('map-tool-corners'));
    final x = a0.dx + 10 + 150 * i;
    for (final p in [Offset(x, a0.dy + 10), Offset(x + 130, a0.dy + 10), Offset(x + 130, a0.dy + 440), Offset(x, a0.dy + 440)]) {
      await t.tapAt(_at(t, p));
      await t.pump(const Duration(milliseconds: 400));
    }
    await tapKey(t, const Key('corners-done'));
    fieldWant[f['id'] as String] = Offset(x, a0.dy + 10);
    // the next one is picked from what is still free of a selection
    await t.tapAt(_at(t, a0 + const Offset(-60, 200)));
    await settle(t);
  }
  await save();
  got = await read(farm);
  check(got, {...want, ...fieldWant});
  await _look(t, 'many_block');
  await tapKey(t, const Key('edit-layout'));
  // first and last field change places over the middle one, taking along the features drawn in them
  for (final (f, dx) in [(fields[0], 300.0), (fields[2], -300.0)]) {
    final id = f['id'] as String;
    final g = _gripOf(t, _painter(t).shapes.firstWhere((x) => x.node.id == id));
    // the third lies under the first now, which is still selected: tapping there picks the next one
    for (var k = 0; k < 3 && _painter(t).selected != id; k++) {
      await t.tapAt(_at(t, g));
      await t.pump(const Duration(milliseconds: 400));
    }
    expect(_painter(t).selected, id);
    await _drag(t, g, g + Offset(dx, 0));
    for (final p in inA) {
      if (got[p['id']]!['field_id'] == id) want[p['id'] as String] = want[p['id']]! + Offset(dx, 0);
    }
    fieldWant[id] = fieldWant[id]! + Offset(dx, 0);
  }
  await save();
  got = await read(farm);
  check(got, {...want, ...fieldWant});

  step('inside a field: three plots');
  await t.tapAt(_at(t, _gripOf(t, _painter(t).shapes.firstWhere((x) => x.node.id == fields[0]['id']))));
  await pumpUntil(t, find.widgetWithText(TextButton, 'A1'));
  await settle(t);
  expect(shownAreas('plots'), hasLength(3));
  await tapKey(t, const Key('edit-layout'));
  final plotWant = <String, Offset>{
    for (final x in _painter(t).shapes) if (x.kind == 'plots') x.node.id: x.pts.first,
  };
  for (final (i, p) in plots.indexed) {
    final id = p['id'] as String;
    final g = _gripOf(t, _painter(t).shapes.firstWhere((x) => x.node.id == id));
    final d = Offset(150.0 + 10 * i, 20.0 * i);
    await _drag(t, g, g + d);
    plotWant[id] = plotWant[id]! + d;
  }
  await _look(t, 'many_plots');
  await save();
  got = await read(farm);
  check(got, {...want, ...fieldWant, ...plotWant});

  step('the second farm: untouched, and adjustable on its own');
  final otherNow = await read(other);
  expect({for (final e in otherNow.entries) e.key: e.value['shape']}, {for (final e in otherBefore.entries) e.key: e.value['shape']});
  await popAll(t);
  await goMore(t, 'more-farm');
  await pumpUntil(t, find.byKey(Key('farm-menu-${other['id']}')));
  await openMap(other);
  await tapKey(t, const Key('edit-layout'));
  final wells = otherNow.values.where((r) => r['type'] != null).toList();
  await _drag(t, _shape(wells[0]).first, const Offset(700, 600));
  await _drag(t, _shape(wells[1]).first, const Offset(150, 600));
  await save();
  final after = await read(other);
  check(after, {wells[0]['id'] as String: const Offset(700, 600), wells[1]['id'] as String: const Offset(150, 600)});
  expect({after[wells[0]['id']]!['block_id'], after[wells[1]['id']]!['block_id']}, hasLength(2));
  check(await read(farm), {...want, ...fieldWant, ...plotWant});
}

/// A point of [x] (canvas) with no well, building or road close to it and not at a corner: where to take hold of it.
Offset _gripOf(WidgetTester t, Placed x) {
  final p = _painter(t), tol = 30 / p.scale;
  final l = x.pts.map((o) => o.dx).reduce(math.min), r = x.pts.map((o) => o.dx).reduce(math.max);
  final u = x.pts.map((o) => o.dy).reduce(math.min), d = x.pts.map((o) => o.dy).reduce(math.max);
  Offset? best;
  var far = -1.0;
  for (var i = 1; i < 12; i++) {
    for (var j = 1; j < 12; j++) {
      final q = Offset(l + (r - l) * i / 12, u + (d - u) * j / 12);
      final top = p.shapes.reversed.firstWhere((s) => s.kind != 'features' && s.hit(q, 0), orElse: () => x);
      if (!x.hit(q, 0) || top.node.id != x.node.id) continue;
      final near = p.shapes.where((s) => s.kind == 'features').map((s) => s.distance(q)).fold<double>(tol * 3, math.min);
      if (near > far) {
        far = near;
        best = q;
      }
    }
  }
  return best!;
}

/// One finger on land that is not selected moves the zoomed map: from a spot without a well or building.
Future<void> _pan(WidgetTester t, Offset mid, Offset to) async {
  final d = to - mid;
  final p = _painter(t), box = t.getRect(_map).deflate(30);
  for (var x = box.left; x < box.right; x += 12) {
    for (var y = box.top; y < box.bottom - 60; y += 12) {
      final c = (Offset(x, y) - t.getTopLeft(_map)) / p.scale + p.origin;
      if (p.shapes.any((s) => s.kind == 'features' && s.hit(c, 30 / p.scale))) continue;
      final g = await t.startGesture(Offset(x, y));
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(Offset(x, y) + d * (i / 8));
        await t.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      return settle(t);
    }
  }
}
