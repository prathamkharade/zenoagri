// Journey: the farm map as at the first real-farm demo (2026-12-24). A block that is not a rectangle is tapped corner
// by corner, two wells land apart and one is dragged, a road is a line, the block is reshaped, renamed, deleted and
// brought back with Undo; plants are marked by row and plant range and the grid is started over.
import 'package:app/features/farm/presentation/farm_map_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

final _map = find.byKey(const Key('farm-map'));

MapPainter _painter(WidgetTester t) => t.widget<CustomPaint>(_map).painter! as MapPainter;

/// Canvas point → screen point, from what the map is showing now.
Offset _at(WidgetTester t, Offset p) => t.getTopLeft(_map) + (p - _painter(t).origin) * _painter(t).scale;

Offset _pt(Map<String, dynamic> row, [int i = 0]) {
  final p = (row['shape'] as List)[i] as List;
  return Offset((p[0] as num).toDouble(), (p[1] as num).toDouble());
}

Future<void> _drag(WidgetTester t, Offset from, Offset to) async {
  final a = _at(t, from), b = _at(t, to);
  final g = await t.startGesture(a);
  for (var i = 1; i <= 12; i++) {
    await g.moveTo(Offset.lerp(a, b, i / 12)!);
    await t.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await settle(t);
}

/// Holds the screen so a person (or screencap) can see it.
Future<void> _look(WidgetTester t, String name) async {
  debugPrint('E2E SCREEN $name');
  await t.pump(const Duration(seconds: 2));
}

/// A sheet opened by a hold cancels that touch. The test binding drops such framework-made events unless device
/// events are let through, and the map's hold detector then waits for ever for the end of the first hold.
Future<void> farmMapJourney(WidgetTester t) async {
  final binding = t.binding;
  if (binding is! LiveTestWidgetsFlutterBinding) return _journey(t);
  binding.shouldPropagateDevicePointerEvents = true;
  try {
    await _journey(t);
  } finally {
    binding.shouldPropagateDevicePointerEvents = false;
  }
}

Future<void> _journey(WidgetTester t) async {
  final run = runId();
  step('setup: org with an empty farm (API); owner opens its map');
  final o = await newOrg('e2emap');
  final farm = await o.post('/v1/farms', {'name': 'Demo $run'});
  Future<Map<String, dynamic>> layout() => o.get('/v1/farms/${farm['id']}/layout');
  Future<Map<String, dynamic>> only(String table) async => ((await layout())[table] as List).single as Map<String, dynamic>;
  await startAs(t, o.owner);
  await goMore(t, 'more-farm');
  await pumpUntil(t, find.byKey(const Key('map-add')));

  Future<void> add(String what, String name, {String? type}) async {
    await tapKey(t, const Key('map-add'));
    await tapKey(t, Key(what));
    await pumpUntil(t, find.byKey(const Key('node-name')));
    await typeInto(t, find.byKey(const Key('node-name')), name);
    if (type != null) {
      await tapKey(t, const Key('node-type')); // its key appears once the types are loaded
      await pumpUntil(t, find.text(type));
      await t.tap(find.text(type).last);
      await settle(t);
    }
    await tapKey(t, const Key('node-save'));
    await pumpUntil(t, find.byKey(const Key('sel-edit'))); // created, selected and in edit mode
    await settle(t);
  }

  Future<void> tapCorners(List<Offset> pts) async {
    for (final p in pts) {
      await t.tapAt(_at(t, p));
      await t.pump(const Duration(milliseconds: 400));
    }
    await tapKey(t, const Key('corners-done'));
  }

  Future<void> save() async {
    await tapKey(t, const Key('layout-save'));
    await pumpUntil(t, find.text('Saved'));
    await noSnackBar(t);
  }

  step('add a block and tap its seven corners');
  await add('add-area', 'F Blok');
  const outline = [
    Offset(200, 50), Offset(850, 70), Offset(920, 700), Offset(530, 740), Offset(510, 580), Offset(320, 590), Offset(220, 390),
  ];
  await tapCorners(outline);
  await _look(t, 'map_corners');
  await save();
  var block = await only('blocks');
  expect([for (var i = 0; i < 7; i++) _pt(block, i)], outline);
  expect(block['shape'], hasLength(7));

  step('a road along the block is a line');
  await add('add-feature', 'Main road', type: 'Road');
  await tapCorners(const [Offset(100, 240), Offset(280, 620), Offset(430, 900)]);
  await save();
  expect((await only('features'))['shape'], hasLength(3));

  step('two wells inside the block: apart, linked to it, and one is dragged');
  await t.tapAt(_at(t, const Offset(600, 300)));
  await settle(t);
  await add('add-feature', 'Well 1', type: 'Well');
  await t.tapAt(_at(t, const Offset(230, 660))); // empty land: nothing selected, Add is back
  await settle(t);
  await add('add-feature', 'Well 2', type: 'Well');
  Future<Map<String, dynamic>> feature(String name) async => ((await layout())['features'] as List).cast<Map<String, dynamic>>().singleWhere((f) => f['name'] == name);
  final w1 = await feature('Well 1'), w2 = await feature('Well 2');
  expect([w1['block_id'], w2['block_id']], [block['id'], block['id']]);
  expect((_pt(w1) - _pt(w2)).distance, greaterThan(30));
  await _drag(t, _pt(w1), const Offset(420, 190));
  await save();
  expect((_pt(await feature('Well 1')) - const Offset(420, 190)).distance, lessThan(15));
  expect(_pt(await feature('Well 2')), _pt(w2));

  step('back to the farm: drag a corner of the block');
  await t.tap(find.widgetWithText(TextButton, 'Demo $run'));
  await settle(t);
  await tapKey(t, const Key('edit-layout'));
  await t.tapAt(_at(t, const Offset(700, 450)));
  await settle(t);
  await _drag(t, outline[1], const Offset(900, 120));
  await _look(t, 'map_edit');
  await save();
  block = await only('blocks');
  expect((_pt(block, 1) - const Offset(900, 120)).distance, lessThan(15));
  expect(_pt(block, 2), outline[2], reason: 'the other corners stay');

  step('hold the block: rename');
  await t.longPressAt(_at(t, const Offset(700, 450)));
  await tapKey(t, const Key('place-edit'));
  await pumpUntil(t, find.byKey(const Key('node-name')));
  await typeInto(t, find.byKey(const Key('node-name')), 'F Block');
  await tapKey(t, const Key('node-save'));
  // the dialog and the keyboard are gone and the map has its full height again
  await pumpUntil(t, find.byWidgetPredicate((w) => w is CustomPaint && w.painter is MapPainter && (w.painter! as MapPainter).shapes.any((x) => x.node.name == 'F Block')));
  await t.pump(const Duration(seconds: 1));
  await settle(t);
  expect(find.byKey(const Key('node-name')), findsNothing);
  expect((await only('blocks'))['name'], 'F Block');

  step('hold the block: delete, then Undo');
  await o.post('/v1/fields', {'block_id': block['id'], 'name': 'Inside'});
  await t.longPressAt(_at(t, const Offset(700, 450)));
  await tapKey(t, const Key('place-delete'));
  await tapKey(t, const Key('place-delete-confirm'));
  await pumpUntil(t, find.text('F Block deleted'));
  expect((await layout())['blocks'], isEmpty);
  await _look(t, 'map_undo');
  await t.tap(find.text('Undo'));
  await pollApi(t, o.api, '/v1/farms/${farm['id']}/layout', (d) => (d['blocks'] as List).length == 1, 'block restored');
  final field = await only('fields');
  expect(field['name'], 'Inside');
  await settle(t);

  step('delete a well from its own menu');
  await noSnackBar(t);
  await t.tapAt(_at(t, _pt(await feature('Well 2'))));
  await tapKey(t, const Key('place-delete'));
  await tapKey(t, const Key('place-delete-confirm'));
  await pumpUntil(t, find.text('Well 2 deleted'));
  expect(((await layout())['features'] as List).map((f) => (f as Map<String, dynamic>)['name']), unorderedEquals(['Main road', 'Well 1']));
  await noSnackBar(t);

  step('plants: rows 2 to 3, plants 4 to 6, marked dead');
  final plot = await o.post('/v1/plots', {'field_id': field['id'], 'name': 'P1'});
  await goMore(t, 'more-farm'); // reads the farm again
  await pumpUntil(t, _map);
  await tapKey(t, const Key('map-menu'));
  await tapKey(t, const Key('map-all-farms'));
  await pumpUntil(t, find.byKey(Key('farm-menu-${farm['id']}')));
  final (stG, g) = await o.api.call('POST', '/v1/plots/${plot['id']}/grid', {'rows': 5, 'per_row': 8});
  expect(stG, 201, reason: '$g');
  GoRouter.of(t.element(find.byKey(Key('farm-menu-${farm['id']}')))).push('/more/farm/plot/${plot['id']}?title=P1').ignore();
  await pumpUntil(t, find.byKey(const Key('plot-grid')));
  await tapKey(t, const Key('grid-select-range'));
  for (final (k, v) in [('row0', '2'), ('row1', '3'), ('from', '4'), ('to', '6')]) {
    await typeInto(t, find.byKey(Key('range-$k')), v);
  }
  await tapKey(t, const Key('range-select'));
  await _look(t, 'grid_range');
  await tapKey(t, const Key('bulk-actions'));
  await tapKey(t, const Key('bulk-dead'));
  final path = '/v1/plots/${plot['id']}/plants';
  final p = await pollApi(t, o.api, path, (d) => (d['status'] as List).where((s) => s == 2).length == 6, 'six dead plants');
  for (var i = 0; i < 40; i++) {
    final hit = [2, 3].contains(p['row'][i]) && [4, 5, 6].contains(p['pos'][i]);
    expect(p['status'][i], hit ? 2 : 0, reason: 'row ${p['row'][i]} plant ${p['pos'][i]}');
  }

  step('a gap is planted again; the count adds up');
  await noSnackBar(t);
  final one = (p['ids'] as List).first as String;
  await o.api.call('POST', '$path/bulk', {'ids': [one], 'action': 'vacant'});
  await tapKey(t, const Key('grid-menu')); // saving the texts reads the grid again
  await tapKey(t, const Key('grid-texts'));
  await typeInto(t, find.byKey(const Key('grid-text-top')), 'Near bandh');
  await tapKey(t, const Key('grid-texts-save'));
  await pumpUntil(t, find.text('Saved')); // shown once the grid is read again
  await pollApi(t, o.api, path, (d) => (d['layout'] as Map)['label_top'] == 'Near bandh', 'text saved');
  await noSnackBar(t);
  await t.tapAt(t.getTopLeft(find.byKey(const Key('plot-grid'))) + const Offset(12, 12));
  await tapKey(t, const Key('bulk-actions'));
  await tapKey(t, const Key('bulk-plant'));
  await pollApi(t, o.api, path, (d) => (d['kind'] as List).every((k) => k == 0) && !(d['ids'] as List).contains(one), 'a new plant in the gap');
  await noSnackBar(t);
  await tapKey(t, const Key('grid-counts'));
  await pumpUntil(t, find.text('40 places − 0 vacant − 0 blocked = 40 plants'));
  Navigator.of(t.element(find.byKey(const Key('count-plants')))).pop();
  await settle(t);

  step('row 1 at the bottom: plants stay, numbers turn');
  final before = await o.get(path);
  await tapKey(t, const Key('grid-menu'));
  await tapKey(t, const Key('grid-row1'));
  await tapKey(t, const Key('grid-row1-bottom'));
  final turned = await pollApi(t, o.api, path, (d) => (d['layout'] as Map)['row1'] == 'bottom', 'row 1 at the bottom');
  for (var i = 0; i < 40; i++) {
    final k = (turned['ids'] as List).indexOf(before['ids'][i]);
    expect(turned['row'][k], 6 - (before['row'][i] as int));
  }
  await _look(t, 'grid_row1_bottom');

  step('wrong grid: start over');
  await noSnackBar(t);
  await tapKey(t, const Key('grid-menu'));
  await tapKey(t, const Key('grid-start-over'));
  await tapKey(t, const Key('grid-start-over-confirm'));
  await pumpUntil(t, find.byKey(const Key('grid-rows')));
  await typeInto(t, find.byKey(const Key('grid-rows')), '3');
  await typeInto(t, find.byKey(const Key('grid-per-row')), '4');
  FocusManager.instance.primaryFocus?.unfocus();
  await settle(t);
  await tapKey(t, const Key('grid-generate'));
  await pumpUntil(t, find.byKey(const Key('plot-grid')));
  expect((await o.get(path))['ids'], hasLength(12));
}
