import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../core/format/area_units.dart';
import '../../../core/format/org_format.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../application/farm_controllers.dart';
import '../data/farm_repository.dart';
import '../domain/treemap.dart';
import 'place_dialogs.dart';
import 'plot_grid_page.dart';

/// Feature types drawn as an open line instead of a closed outline (lookup codes of `feature_type`).
const lineFeatureCodes = {'road', 'canal', 'river', 'fence', 'pole_line'};

/// A shape placed on the schematic canvas: drawn by the owner, or auto-laid out
/// as a treemap by area when nothing is drawn (RULES §7).
class Placed {
  Placed(this.kind, this.node, this.pts, {this.auto = false, this.line = false});
  final String kind; // blocks | fields | plots | features
  final Node node;
  final List<Offset> pts;
  final bool auto;
  final bool line; // road, canal, fence…: open line

  bool get isPoint => pts.length == 1;

  /// 0 inside an outline; else how far [p] is from the point or line.
  double distance(Offset p) => line || pts.length < 3
      ? lineDistance(pts, p)
      : polyContains(pts, p)
      ? 0
      : double.infinity;

  /// Lines are long: they answer to half the tolerance, or a road would take the taps meant for what is beside it.
  bool hit(Offset p, double tol) => distance(p) <= (isPoint ? tol : tol / 2);
}

/// Every area at one level under a parent; the ones never drawn share the parent's free space by area.
List<Placed> _layer(LayoutState s, String kind, List<Node> nodes, Rect parent) {
  final undrawn = nodes.where((n) => s.shapeOf(n) == null).toList();
  final space = freeSpace(parent, [
    for (final n in nodes)
      if (s.shapeOf(n) case final p?) polyBounds(p),
  ]);
  final rects = squarify(
    [for (final n in undrawn) n.areaM2 ?? 0],
    space.deflate(space.shortestSide * 0.02),
    gap: space.shortestSide * 0.01,
  );
  return [
    for (final n in nodes)
      if (s.shapeOf(n) case final p?) Placed(kind, n, p) else Placed(kind, n, rectPoly(rects[undrawn.indexOf(n)]), auto: true),
  ];
}

/// A well, building or road belongs to the area it is drawn in. One linked to [area] but drawn outside every area
/// (just over the edge) still belongs to it.
bool _featureIn(LayoutState s, Node f, Placed area, List<Placed> siblings) {
  final pts = s.shapeOf(f);
  if (pts == null) return false;
  bool touches(Placed x) => pts.any((p) => polyContains(x.pts, p));
  final owner = area.kind == 'blocks' ? f.blockId : f.fieldId;
  final others = siblings.where((x) => x.node.id != area.node.id);
  // where areas lie on top of each other it stays with its own: a block parked on another takes nothing along
  if (touches(area)) return owner == area.node.id || !others.any((x) => x.node.id == owner && touches(x));
  return owner == area.node.id && !others.any(touches);
}

/// The levels from the farm down to the opened block/field: areas of each level, with the opened one.
List<({List<Placed> areas, Placed? open})> mapLevels(LayoutState s, {String? blockId, String? fieldId}) {
  final b = s.base;
  final blocks = _layer(s, 'blocks', b.blocks, Offset.zero & b.canvas);
  final block = blocks.where((x) => x.node.id == blockId).firstOrNull;
  if (block == null) return [(areas: blocks, open: null)];
  final fields = _layer(s, 'fields', b.fields.where((f) => f.blockId == blockId).toList(), polyBounds(block.pts));
  final field = fields.where((x) => x.node.id == fieldId).firstOrNull;
  if (field == null) return [(areas: blocks, open: block), (areas: fields, open: null)];
  final plots = _layer(s, 'plots', b.plots.where((p) => p.fieldId == fieldId).toList(), polyBounds(field.pts));
  return [(areas: blocks, open: block), (areas: fields, open: field), (areas: plots, open: null)];
}

/// Resolves every visible shape at the current drill level.
List<Placed> placeShapes(LayoutState s, {String? blockId, String? fieldId, Set<String> lineTypes = const {}}) {
  final levels = mapLevels(s, blockId: blockId, fieldId: fieldId);
  final opened = levels.where((x) => x.open != null).toList();
  return [
    ...levels.last.areas,
    for (final f in s.base.features)
      if (s.shapeOf(f) case final p? when opened.every((x) => _featureIn(s, f, x.open!, x.areas)))
        Placed('features', f, p, line: p.length > 1 && lineTypes.contains(f.type)),
  ];
}

/// The block and field each well, building, road… is drawn in, for those where it differs from what is stored: it is
/// deleted with them. Wholly inside one area = linked to it; crossing areas (a road) = to none; outside all of them
/// = the old link stays.
Map<String, FeatureLink> featureLinks(LayoutState s) {
  final b = s.base;
  String? within(List<Offset> pts, Iterable<Node> areas, String? old) {
    var touches = false;
    for (final a in [...areas.where((x) => x.id == old), ...areas.where((x) => x.id != old)]) {
      final poly = s.shapeOf(a);
      if (poly == null) {
        if (a.id == old) return old; // never drawn: nothing to compare with
        continue;
      }
      final n = pts.where((p) => polyContains(poly, p)).length;
      if (n == pts.length) return a.id;
      touches |= n > 0;
    }
    return touches ? null : old;
  }

  final out = <String, FeatureLink>{};
  for (final f in b.features) {
    final pts = s.shapeOf(f);
    if (pts == null) continue;
    final block = within(pts, b.blocks, f.blockId);
    final field = block == null
        ? null
        : within(pts, b.fields.where((x) => x.blockId == block), block == f.blockId ? f.fieldId : null);
    if (block != f.blockId || field != f.fieldId) out[f.id] = (block: block, field: field);
  }
  return out;
}

/// Drawn shapes inside a block or field: they move with it.
Map<String, List<Offset>> shapesInside(LayoutState s, Placed area, List<Placed> siblings) {
  final b = s.base;
  final inside = [
    if (area.kind == 'blocks') ...b.fields.where((x) => x.blockId == area.node.id),
    if (area.kind == 'blocks') ...b.plots.where((x) => x.blockId == area.node.id),
    if (area.kind == 'fields') ...b.plots.where((x) => x.fieldId == area.node.id),
    if (area.kind == 'blocks' || area.kind == 'fields') ...b.features.where((f) => _featureIn(s, f, area, siblings)),
  ];
  return {
    for (final n in inside)
      n.id: ?s.shapeOf(n),
  };
}

class FarmMapPage extends ConsumerStatefulWidget {
  const FarmMapPage({super.key, required this.farmId});
  final String farmId;
  @override
  ConsumerState<FarmMapPage> createState() => _FarmMapPageState();
}

class _FarmMapPageState extends ConsumerState<FarmMapPage> {
  String? _block, _field;
  bool _edit = false;
  String? _selected; // node id being edited
  _Tool _tool = _Tool.move;
  List<Offset>? _stroke; // free drawing in progress (canvas units)
  List<Offset> _corners = const []; // outline being tapped corner by corner

  // drag in progress: where it began, the shapes as they were, the dragged corner (null = whole shape)
  Offset? _from;
  Map<String, List<Offset>> _origin = const {};
  int? _vertex;

  // what the canvas shows; held still during a drag, otherwise the map would rescale under the finger
  Rect _frame = Rect.zero;
  bool get _hold => _held != null;
  ({Offset origin, double scale})? _held;
  double _scale = 1;

  // zoom (1 = everything fits) and the canvas point in the middle of the screen (null = middle of the frame)
  static const _maxZoom = 8.0;
  double _zoom = 1;
  Offset? _centre;
  Size _view = Size.zero;

  // fingers on the map: one drags a shape (or the map), two zoom
  int _fingers = 0;
  Offset _down = Offset.zero;
  bool _pinched = false;
  ({double zoom, Offset at})? _pinch;
  bool _panning = false;

  Map<String, String> _typeCodes = const {}; // feature type id → code
  Set<String> get _lineTypes => {for (final e in _typeCodes.entries) if (lineFeatureCodes.contains(e.value)) e.key};

  FarmLayoutController get _ctl => ref.read(farmLayoutProvider(widget.farmId).notifier);
  LayoutState? get _state => ref.read(farmLayoutProvider(widget.farmId)).value;

  /// Finger-sized tolerance in canvas units.
  double get _tol => 24 / _scale;

  @override
  void initState() {
    super.initState();
    ref
        .read(farmRepositoryProvider)
        .lookups('feature_type')
        .then(
          (v) => mounted
              ? setState(() => _typeCodes = {for (final t in v) t['id'] as String: t['code'] as String? ?? ''})
              : null,
          onError: (_) {},
        );
  }

  Offset get _origin0 => _held?.origin ?? (_centre ?? _frame.center) - _view.center(Offset.zero) / _scale;
  Offset _toCanvas(Offset local) => local / _scale + _origin0;
  double get _fitScale {
    final w = _view.width / _frame.width, h = _view.height / _frame.height;
    final s = w < h ? w : h;
    return s > 0 && s.isFinite ? s : 1;
  }

  /// Everything in view again.
  void _fit() {
    _zoom = 1;
    _centre = null;
  }

  /// Zooms so that canvas point [at] sits under screen point [local].
  void _zoomTo(double zoom, Offset at, Offset local) => setState(() {
    _zoom = zoom.clamp(1, _maxZoom);
    if (_zoom == 1) return _fit();
    _scale = _fitScale * _zoom;
    _moveCentre(at + (_view.center(Offset.zero) - local) / _scale);
  });

  void _moveCentre(Offset c) =>
      _centre = Offset(c.dx.clamp(_frame.left, _frame.right), c.dy.clamp(_frame.top, _frame.bottom));

  void _zoomBy(double f) {
    final mid = _view.center(Offset.zero);
    _zoomTo(_zoom * f, _toCanvas(mid), mid);
  }

  void _gestureStart(ScaleStartDetails d, List<Placed> shapes, LayoutState s) {
    if (d.pointerCount > 1) {
      _pinched = true;
      _pinch = (zoom: _zoom, at: _toCanvas(d.localFocalPoint));
      return;
    }
    if (_pinched) return; // one finger left over from a pinch
    // from where the finger went down, not where it was recognised as a drag: a corner or a well is smaller than that
    if (_edit && _dragStart(shapes, _toCanvas(_down), s)) return;
    _panning = _zoom > 1;
  }

  void _gestureUpdate(ScaleUpdateDetails d) {
    if (_pinch case final p?) {
      _zoomTo(p.zoom * d.scale, p.at, d.localFocalPoint);
    } else if (_panning) {
      setState(() => _moveCentre((_centre ?? _frame.center) - d.focalPointDelta / _scale));
    } else {
      _dragUpdate(_toCanvas(d.localFocalPoint));
    }
  }

  void _gestureEnd() {
    if (_pinch == null && !_panning) _dragEnd();
    _pinch = null;
    _panning = false;
  }

  List<Placed> _shapes(LayoutState s) => placeShapes(s, blockId: _block, fieldId: _field, lineTypes: _lineTypes);

  Placed? _selectedIn(List<Placed> shapes) => shapes.where((x) => x.node.id == _selected).firstOrNull;

  bool _isLine(Placed p) => p.kind == 'features' && _lineTypes.contains(p.node.type);
  int _minCorners(Placed p) => p.kind != 'features' ? 3 : (_isLine(p) ? 2 : 1);

  void _select(String? id, {_Tool? tool}) => setState(() {
    if (id != _selected) _corners = const [];
    _selected = id;
    if (tool != null) _tool = tool;
  });

  Future<bool> _save() async {
    final l = AppLocalizations.of(context);
    if (!_finishCorners()) return false;
    try {
      final ok = await _ctl.save(links: _state == null ? const {} : featureLinks(_state!));
      if (!mounted) return ok;
      showError(context, ok ? l.saved : l.layoutConflict);
      if (ok) _leaveEdit();
      return ok;
    } catch (e) {
      if (mounted) showError(context, ApiException.from(e).message);
      return false;
    }
  }

  void _leaveEdit() => setState(() {
    _edit = false;
    _selected = null;
    _corners = const [];
    _tool = _Tool.move;
  });

  /// Leaving with unsaved shapes: save, discard or stay. True = nothing unsaved any more.
  Future<bool> _settle() async {
    if (!(_state?.dirty ?? false) && _corners.isEmpty) {
      _leaveEdit();
      return true;
    }
    final l = AppLocalizations.of(context);
    final pick = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(l.unsavedMapQ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogCtx), child: Text(l.cancel)),
          TextButton(key: const Key('map-discard'), onPressed: () => Navigator.pop(dialogCtx, false), child: Text(l.discardChanges)),
          FilledButton(key: const Key('map-keep'), onPressed: () => Navigator.pop(dialogCtx, true), child: Text(l.save)),
        ],
      ),
    );
    if (pick == null || !mounted) return false;
    if (pick) return _save();
    _ctl.discard();
    _leaveEdit();
    return true;
  }

  Future<void> _add() async {
    final l = AppLocalizations.of(context);
    final kind = _field != null ? 'plots' : (_block != null ? 'fields' : 'blocks');
    if (_state == null) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('add-area'),
              leading: const Icon(Icons.crop_square),
              title: Text(switch (kind) {
                'plots' => l.addPlot,
                'fields' => l.addField,
                _ => l.addBlock,
              }),
              onTap: () => Navigator.pop(sheetCtx, kind),
            ),
            ListTile(
              key: const Key('add-feature'),
              leading: const Icon(Icons.water_drop_outlined),
              title: Text(l.addFeature),
              onTap: () => Navigator.pop(sheetCtx, 'features'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    final res = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => PlaceDialog(kind: choice, repo: ref.read(farmRepositoryProvider), unit: ref.read(orgAreaUnitProvider)),
    );
    final s = _state;
    if (res == null || !mounted || s == null) return;
    final body = {
      ...res,
      ...switch (choice) {
        'blocks' => {'farm_id': widget.farmId},
        'fields' => {'block_id': _block},
        'plots' => {'field_id': _field},
        // linked to the block/field it is added in
        _ => {'farm_id': widget.farmId, 'block_id': ?_block, 'field_id': ?_field},
      },
      if (choice == 'features')
        'shape': [
          [for (final p in [_freeSpot(s)]) ...[p.dx, p.dy]],
        ],
    };
    try {
      final n = await _ctl.add(choice, body);
      if (!mounted || !ref.read(canProvider('structure.edit'))) return;
      // straight to giving it a shape (areas, roads) or its place (wells, buildings)
      setState(() {
        _edit = true;
        _fit();
      });
      _select(n.id, tool: choice != 'features' || _lineTypes.contains(res['type']) ? _Tool.corners : _Tool.move);
    } catch (e) {
      if (mounted) showError(context, ApiException.from(e).message);
    }
  }

  /// Near the middle of what is shown, inside the opened area and clear of the other wells and buildings.
  Offset _freeSpot(LayoutState s) {
    final frame = _frame.isEmpty ? Offset.zero & s.base.canvas : _frame;
    final open = mapLevels(s, blockId: _block, fieldId: _field).reversed.map((x) => x.open).nonNulls.firstOrNull;
    final area = open == null ? frame : polyBounds(open.pts);
    final step = area.shortestSide * 0.12;
    final taken = [for (final x in _shapes(s)) if (x.kind == 'features') ...x.pts];
    final spots = [
      for (var i = -4; i <= 4; i++)
        for (var j = -4; j <= 4; j++) area.center + Offset(i * step, j * step),
    ]..sort((a, b) => (a - area.center).distance.compareTo((b - area.center).distance));
    final free = spots.where(
      (p) =>
          area.contains(p) &&
          (open == null || polyContains(open.pts, p)) &&
          !taken.any((t) => (t - p).distance < step * 0.9),
    );
    return onCanvas(free.firstOrNull ?? area.center);
  }

  Future<void> _editDetails(Placed p) async {
    final n = await editPlace(context, ref, p.kind, p.node);
    if (n != null) await _refresh();
  }

  Future<void> _delete(Placed p) async {
    final s = _state;
    if (s == null) return;
    final id = p.node.id;
    final inside = switch (p.kind) {
      'blocks' => [...s.base.fields, ...s.base.plots, ...s.base.features].where((x) => x.blockId == id).length,
      'fields' => [...s.base.plots, ...s.base.features].where((x) => x.fieldId == id).length,
      'plots' => s.base.features.where((x) => x.json['plot_id'] == id).length,
      _ => 0,
    };
    final ctl = _ctl;
    if (!await deletePlace(context, ref, p.kind, p.node, inside: inside, onRestored: ctl.refreshBase)) return;
    if (mounted) _select(null);
    await _refresh();
  }

  Future<void> _refresh() async {
    try {
      await _ctl.refreshBase();
    } catch (e) {
      if (mounted) showError(context, ApiException.from(e).message);
    }
  }

  Future<void> _menu(String v) async {
    if (v.startsWith('/')) return unawaited(context.push(v));
    final farm = _state?.base.farm;
    if (farm == null) return;
    final farms = ref.read(farmsProvider.notifier);
    if (v == 'edit') {
      if (await editPlace(context, ref, 'farms', farm) == null) return;
      unawaited(farms.refresh());
      await _refresh();
    } else if (await deletePlace(context, ref, 'farms', farm, onRestored: farms.refresh)) {
      unawaited(farms.refresh());
      if (mounted) context.pushReplacement('/more/farm?all=1');
    }
  }

  /// Hold a shape (or tap a well/building): what can be done with it.
  Future<void> _options(Placed p) async {
    final canEdit = ref.read(canProvider('structure.edit'));
    final pick = await placeSheet(
      context,
      p.node,
      open: p.kind != 'features',
      edit: canEdit,
      shape: canEdit,
      delete: ref.read(canProvider('structure.delete')),
    );
    if (!mounted) return;
    switch (pick) {
      case 'open':
        _open(p);
      case 'edit':
        await _editDetails(p);
      case 'shape':
        setState(() => _edit = true);
        _select(p.node.id, tool: _Tool.move);
      case 'delete':
        await _delete(p);
    }
  }

  void _open(Placed p) {
    switch (p.kind) {
      case 'blocks':
        setState(() {
          _block = p.node.id;
          _fit();
        });
      case 'fields':
        setState(() {
          _field = p.node.id;
          _fit();
        });
      case 'plots':
        context.push('/more/farm/plot/${p.node.id}?title=${Uri.encodeComponent(plotTitle(p.node))}');
    }
  }

  /// Shapes under the finger: wells, buildings and roads first, the nearest first; then the areas.
  List<Placed> _hits(List<Placed> shapes, Offset p) {
    final hit = shapes.reversed.where((x) => x.hit(p, _tol));
    return [
      ...hit.where((x) => x.kind == 'features').toList()..sort((a, b) => a.distance(p).compareTo(b.distance(p))),
      ...hit.where((x) => x.kind != 'features'),
    ];
  }

  /// Snaps to a corner of another shape close by (neighbours share a border), else to the grid.
  Offset _snap(Offset p, LayoutState s, List<Placed> shapes) {
    final near = [
      for (final x in shapes)
        if (x.node.id != _selected && x.kind != 'features') ...x.pts,
    ].where((c) => (c - p).distance < _tol / 2);
    return near.firstOrNull ?? onCanvas(snap(p, s.base.grid));
  }

  /// Automatic shapes on the way down to the opened area, fixed where they are now.
  Map<String, List<Offset>> _implied(LayoutState s) => {
    for (final x in mapLevels(s, blockId: _block, fieldId: _field))
      for (final p in x.areas)
        if (p.auto && p.node.id != _selected) p.node.id: [for (final o in p.pts) onCanvas(o)],
  };

  void _setShape(LayoutState s, List<Offset> pts) => _ctl.setShapes({_selected!: pts}, implied: _implied(s));

  void _tap(List<Placed> shapes, Offset p, LayoutState s) {
    final hits = _hits(shapes, p);
    if (!_edit) {
      final hit = hits.firstOrNull;
      if (hit == null) return;
      hit.kind == 'features' ? unawaited(_options(hit)) : _open(hit);
      return;
    }
    final sel = _selectedIn(shapes);
    if (sel != null && _tool == _Tool.corners) {
      if (_corners.length >= 3 && !_isLine(sel) && (_corners.first - p).distance < _tol) {
        _finishCorners(); // back at the first corner: closed
      } else {
        setState(() => _corners = [..._corners, _snap(p, s, shapes)]);
      }
      return;
    }
    if (sel != null && (_tool == _Tool.addPoint || _tool == _Tool.removePoint)) {
      final min = _minCorners(sel);
      final next = _tool == _Tool.addPoint
          ? insertVertex(sel.pts, _snap(p, s, shapes), _tol)
          : removeVertex(sel.pts, p, _tol, min: min);
      if (next != null) {
        _setShape(s, next);
      } else if (_tool == _Tool.removePoint && sel.kind != 'features' && sel.pts.length <= min) {
        showError(context, AppLocalizations.of(context).minThreePoints);
      }
      return;
    }
    // tapping again where shapes lie on top of each other picks the next one below
    final at = hits.indexWhere((x) => x.node.id == _selected);
    _select(hits.isEmpty ? null : hits[(at + 1) % hits.length].node.id);
  }

  /// Applies the tapped outline. False when it has too few corners (the user is told).
  bool _finishCorners() {
    if (_corners.isEmpty) return true;
    final s = _state;
    final sel = s == null ? null : _selectedIn(_shapes(s));
    if (s == null || sel == null) return true;
    if (_corners.length < _minCorners(sel)) {
      showError(context, AppLocalizations.of(context).minThreePoints);
      return false;
    }
    _setShape(s, _corners);
    setState(() {
      _corners = const [];
      _tool = _Tool.move;
    });
    return true;
  }

  /// False when there is nothing to drag at [p].
  bool _dragStart(List<Placed> shapes, Offset p, LayoutState s) {
    var sel = _selectedIn(shapes);
    if (_tool == _Tool.draw) {
      if (sel != null) {
        setState(() {
          _held = (origin: _origin0, scale: _scale);
          _stroke = [p];
        });
      }
      return sel != null;
    }
    if (_tool != _Tool.move) return false;
    final hits = _hits(shapes, p);
    final held = (origin: _origin0, scale: _scale); // before selecting: that can change the height of the map
    _vertex = null;
    if (sel != null && sel.pts.length > 1) {
      // a small shed keeps a middle to be moved by, and a well beside a corner wins when it is nearer
      var best = sel.pts.length > 2 ? math.min(_tol, polyBounds(sel.pts).shortestSide * 0.3) : _tol;
      for (final x in hits) {
        if (x.isPoint) best = math.min(best, x.distance(p));
      }
      for (var i = 0; i < sel.pts.length; i++) {
        final d = (sel.pts[i] - p).distance;
        if (d < best) {
          best = d;
          _vertex = i;
        }
      }
    }
    if (_vertex == null) {
      // any shape can be dragged without selecting it first; a well or building on the selected block goes before it
      final top = hits.firstOrNull;
      if (top == null) return false;
      if (sel == null || !sel.hit(p, _tol) || (sel.kind != 'features' && top.kind == 'features')) {
        // zoomed in, an area fills the screen: a finger on it moves the map unless it was selected first
        if (_zoom > 1 && top.kind != 'features') return false;
        sel = top;
        _select(top.node.id);
      }
    }
    final siblings = mapLevels(s, blockId: _block, fieldId: _field).last.areas;
    _origin = {sel!.node.id: sel.pts, if (_vertex == null) ...shapesInside(s, sel, siblings)};
    _from = p;
    setState(() => _held = held);
    _ctl.setShapes(_origin, implied: _implied(s)); // one undo step per drag
    return true;
  }

  void _dragUpdate(Offset p) {
    final s = _state;
    if (s == null) return;
    if (_stroke != null) {
      setState(() => _stroke = [..._stroke!, p]);
      return;
    }
    final from = _from, id = _selected;
    if (from == null || id == null) return;
    if (_vertex case final v?) {
      _ctl.setShapes({id: [..._origin[id]!]..[v] = _snap(p, s, _shapes(s))}, commit: false);
    } else {
      _ctl.setShapes(moveTogether(_origin, snap(p - from, s.base.grid)), commit: false);
    }
  }

  void _dragEnd() {
    final stroke = _stroke, s = _state;
    _from = null;
    setState(() {
      _held = null;
      _stroke = null;
    });
    if (stroke == null || s == null) return;
    final sel = _selectedIn(_shapes(s));
    if (sel == null) return;
    final unit = _frame.shortestSide;
    final pts = strokeToPolygon(stroke, unit * 0.01, unit * 0.005, line: _isLine(sel));
    if (pts != null) _setShape(s, [for (final x in pts) onCanvas(snap(x, s.base.grid))]);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final async = ref.watch(farmLayoutProvider(widget.farmId));
    final s = async.value;
    final canEdit = ref.watch(canProvider('structure.edit')), canDelete = ref.watch(canProvider('structure.delete'));
    final canCreate = ref.watch(canProvider('structure.create'));
    final sel = _edit && s != null ? _selectedIn(_shapes(s)) : null;
    return PopScope(
      canPop: !_edit || (!(s?.dirty ?? false) && _corners.isEmpty),
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !await _settle()) return;
        await WidgetsBinding.instance.endOfFrame;
        if (context.mounted) await Navigator.of(context).maybePop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(s?.base.farm.name ?? l.farm),
          // The edit switch stays in the bar; undo/redo/save sit in a second row while editing, because on phones
          // (and with large text) all of them in one bar pushed the switch off-screen and edit mode could not be left.
          actions: [
            if (canEdit)
              Tooltip(
                message: l.editLayout,
                child: Row(
                  children: [
                    if (MediaQuery.sizeOf(context).width >= 600) Text(l.editLayout),
                    if (MediaQuery.sizeOf(context).width < 600) const Icon(Icons.edit_outlined),
                    Switch(
                      key: const Key('edit-layout'),
                      value: _edit,
                      onChanged: (v) => v ? setState(() => _edit = true) : unawaited(_settle()),
                    ),
                  ],
                ),
              ),
            if (!_edit)
              PopupMenuButton<String>(
                key: const Key('map-menu'),
                onSelected: _menu,
                itemBuilder: (_) => [
                  PopupMenuItem(key: const Key('map-batches'), value: '/more/farm/batches', child: Text(l.cropBatches)),
                  PopupMenuItem(key: const Key('map-nursery'), value: '/more/farm/nursery', child: Text(l.nursery)),
                  PopupMenuItem(key: const Key('map-all-farms'), value: '/more/farm?all=1', child: Text(l.allFarms)),
                  if (s != null && canEdit)
                    PopupMenuItem(key: const Key('map-edit-farm'), value: 'edit', child: Text(l.editFarm)),
                  if (s != null && canDelete)
                    PopupMenuItem(key: const Key('map-delete-farm'), value: 'delete', child: Text(l.deleteThisFarm)),
                ],
              ),
          ],
          bottom: !_edit
              ? null
              : PreferredSize(
                  preferredSize: const Size.fromHeight(kToolbarHeight),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: l.undo,
                        onPressed: _corners.isNotEmpty
                            ? () => setState(() => _corners = _corners.sublist(0, _corners.length - 1))
                            : s?.undo.isNotEmpty == true
                            ? _ctl.undo
                            : null,
                        icon: const Icon(Icons.undo),
                      ),
                      IconButton(
                        tooltip: l.redo,
                        onPressed: _corners.isEmpty && s?.redo.isNotEmpty == true ? _ctl.redo : null,
                        icon: const Icon(Icons.redo),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final (t, icon, tip) in [
                                (_Tool.move, Icons.open_with, l.toolMove),
                                (_Tool.corners, Icons.pentagon_outlined, l.toolCorners),
                                (_Tool.draw, Icons.gesture, l.toolDraw),
                                (_Tool.addPoint, Icons.add_circle_outline, l.toolAddPoint),
                                (_Tool.removePoint, Icons.remove_circle_outline, l.toolRemovePoint),
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(right: Tokens.xs),
                                  child: ChoiceChip(
                                    key: Key('map-tool-${t.name}'),
                                    avatar: Icon(icon, size: 18),
                                    label: Text(tip),
                                    showCheckmark: false,
                                    selected: _tool == t,
                                    onSelected: (_) => setState(() {
                                      _tool = t;
                                      _corners = const [];
                                    }),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Tokens.sm),
                        child: FilledButton(key: const Key('layout-save'), onPressed: _save, child: Text(l.save)),
                      ),
                    ],
                  ),
                ),
        ),
        // while editing, the bottom bar holds Add or the actions of the selected shape: always there, so that the
        // map keeps its size
        floatingActionButton: !canCreate || _edit
            ? null
            : FloatingActionButton.extended(
                heroTag: null,
                key: const Key('map-add'),
                onPressed: _add,
                icon: const Icon(Icons.add),
                label: Text(l.add),
              ),
        bottomNavigationBar: _edit ? _editBar(sel, l, canCreate, canDelete) : null,
        body: switch (async) {
          AsyncValue(:final value?) => _body(value, l, canEdit),
          AsyncError(:final error) => Center(child: Text(ApiException.from(error).message)),
          _ => const Center(child: CircularProgressIndicator()),
        },
      ),
    );
  }

  Widget _editBar(Placed? sel, AppLocalizations l, bool canCreate, bool canDelete) => Material(
    color: Theme.of(context).colorScheme.surfaceContainer,
    child: SafeArea(
      top: false,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: Tokens.md, vertical: Tokens.xs),
        child: Row(
          children: sel == null
              ? [
                  if (canCreate)
                    TextButton.icon(
                      key: const Key('map-add'),
                      onPressed: _add,
                      icon: const Icon(Icons.add),
                      label: Text(l.add),
                    )
                  else
                    const SizedBox(height: kMinInteractiveDimension),
                ]
              : _corners.isNotEmpty
              ? [
                  FilledButton.icon(
                    key: const Key('corners-done'),
                    onPressed: _corners.length < _minCorners(sel) ? null : _finishCorners,
                    icon: const Icon(Icons.check),
                    label: Text(l.done),
                  ),
                  TextButton(onPressed: () => setState(() => _corners = const []), child: Text(l.clearSelection)),
                  Text(l.cornersCount(_corners.length)),
                ]
              : [
                  TextButton.icon(
                    key: const Key('sel-edit'),
                    onPressed: () => _editDetails(sel),
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(l.editDetails),
                  ),
                  if (canDelete)
                    TextButton.icon(
                      key: const Key('sel-delete'),
                      style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                      onPressed: () => _delete(sel),
                      icon: const Icon(Icons.delete_outline),
                      label: Text(l.delete),
                    ),
                  const SizedBox(width: Tokens.sm),
                  Text(sel.node.name),
                ],
        ),
      ),
    ),
  );

  Widget _body(LayoutState s, AppLocalizations l, bool canEdit) {
    final b = s.base;
    final levels = mapLevels(s, blockId: _block, fieldId: _field);
    final opened = [for (final x in levels) ?x.open];
    if (opened.length < (_field != null ? 2 : (_block != null ? 1 : 0))) {
      // the opened place was deleted (by someone else, or its creation undone): back to what is left
      _block = opened.firstOrNull?.node.id;
      _field = null;
    }
    final shapes = _shapes(s);
    void goTo(VoidCallback go) => setState(() {
      go();
      _fit();
      _selected = null;
      _corners = const [];
    });
    final crumbs = <(String, VoidCallback)>[
      (b.farm.name, () => goTo(() => _block = _field = null)),
      if (opened.isNotEmpty) (opened[0].node.name, () => goTo(() => _field = null)),
      if (opened.length > 1) (opened[1].node.name, () {}),
    ];
    final outline = opened.lastOrNull?.pts;
    if (!_hold && _zoom == 1) {
      final bounds = [
        for (final x in shapes) polyBounds(x.pts),
        if (outline != null) polyBounds(outline) else if (_edit) Offset.zero & b.canvas,
      ];
      var f = bounds.isEmpty ? Offset.zero & b.canvas : bounds.reduce((a, r) => a.expandToInclude(r));
      if (f.shortestSide < 100) f = Rect.fromCenter(center: f.center, width: f.width + 100, height: f.height + 100);
      _frame = f.inflate(f.shortestSide * (_edit ? 0.1 : 0.05));
    }
    final small = Theme.of(context).textTheme.bodySmall;
    final sel = _selectedIn(shapes);
    final hint = _edit
        ? (sel == null
              ? l.mapPickShape
              : switch (_tool) {
                  _Tool.move => l.toolMoveHint,
                  _Tool.corners => _isLine(sel) ? l.toolLineHint : l.toolCornersHint,
                  _Tool.addPoint => l.toolAddPointHint,
                  _Tool.removePoint => l.toolRemovePointHint,
                  _Tool.draw => l.toolDrawHint,
                })
        : (canEdit && shapes.isNotEmpty ? l.mapHoldHint : null);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Tokens.sm),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final (i, (name, go)) in crumbs.indexed) ...[
                if (i > 0) const Icon(Icons.chevron_right),
                TextButton(onPressed: go, child: Text(name)),
              ],
            ],
          ),
        ),
        // hints above the map: below it the Add button covered their ends on a phone
        if (hint != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Tokens.sm),
            child: Text(hint, style: small),
          ),
        if (shapes.isEmpty)
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(Tokens.lg),
                child: Text(l.mapEmpty, textAlign: TextAlign.center),
              ),
            ),
          )
        else
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final view = _view = Size(box.maxWidth, box.maxHeight);
                _scale = _held?.scale ?? _fitScale * _zoom;
                final map = GestureDetector(
                  onTapUp: (d) => _tap(shapes, _toCanvas(d.localPosition), s),
                  onLongPressStart: _edit
                      ? null
                      : (d) {
                          final hit = _hits(shapes, _toCanvas(d.localPosition)).firstOrNull;
                          if (hit != null) unawaited(_options(hit));
                        },
                  onScaleStart: (d) => _gestureStart(d, shapes, s),
                  onScaleUpdate: _gestureUpdate,
                  onScaleEnd: (_) => _gestureEnd(),
                  child: ClipRect(
                    child: CustomPaint(
                      key: const Key('farm-map'),
                      size: view,
                      painter: MapPainter(
                        shapes: shapes,
                        origin: _origin0,
                        icons: {for (final e in _typeCodes.entries) e.key: featureIcon(e.value)},
                        scale: _scale,
                        scheme: Theme.of(context).colorScheme,
                        selected: _edit ? _selected : null,
                        edit: _edit,
                        stroke: _stroke,
                        corners: _corners,
                        outline: outline,
                        text: Theme.of(context).textTheme.bodyMedium!,
                        areaLabel: (m2) => _areaText(ref, context, m2),
                      ),
                    ),
                  ),
                );
                return Stack(
                  children: [
                    Listener(
                      onPointerDown: (e) {
                        if (_fingers++ > 0) return;
                        _down = e.localPosition;
                        _pinched = false;
                      },
                      onPointerUp: (_) => _fingers = math.max(0, _fingers - 1),
                      onPointerCancel: (_) => _fingers = math.max(0, _fingers - 1),
                      onPointerSignal: (e) {
                        if (e is PointerScrollEvent) {
                          _zoomTo(_zoom * (e.scrollDelta.dy > 0 ? 0.8 : 1.25), _toCanvas(e.localPosition), e.localPosition);
                        }
                      },
                      child: map,
                    ),
                    Positioned(
                      left: Tokens.sm,
                      bottom: Tokens.sm,
                      child: Row(
                        children: [
                          IconButton.filledTonal(
                            key: const Key('map-zoom-in'),
                            tooltip: l.zoomIn,
                            onPressed: _zoom >= _maxZoom ? null : () => _zoomBy(1.6),
                            icon: const Icon(Icons.zoom_in),
                          ),
                          if (_zoom > 1) ...[
                            IconButton.filledTonal(
                              key: const Key('map-zoom-out'),
                              tooltip: l.zoomOut,
                              onPressed: () => _zoomBy(1 / 1.6),
                              icon: const Icon(Icons.zoom_out),
                            ),
                            IconButton.filledTonal(
                              key: const Key('map-zoom-fit'),
                              tooltip: l.zoomFit,
                              onPressed: () => setState(_fit),
                              icon: const Icon(Icons.zoom_out_map),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}

/// What a well, shed, store… looks like on the map (lookup codes of `feature_type`).
IconData featureIcon(String code) => switch (code) {
  'well' => Icons.water_drop,
  'borewell' => Icons.water,
  'tank' => Icons.propane_tank,
  'pond' => Icons.pool,
  'building' => Icons.home,
  'store' => Icons.warehouse,
  'cold_store' => Icons.ac_unit,
  'shed' => Icons.cottage,
  'gate' => Icons.door_sliding,
  'solar_array' => Icons.solar_power,
  'coop' => Icons.egg,
  'pasture' => Icons.grass,
  _ => Icons.place,
};

enum _Tool { move, corners, draw, addPoint, removePoint }

class MapPainter extends CustomPainter {
  MapPainter({
    required this.shapes,
    required this.origin,
    required this.scale,
    required this.scheme,
    required this.text,
    this.selected,
    this.edit = false,
    this.stroke,
    this.corners = const [],
    this.outline,
    this.icons = const {},
    this.areaLabel,
  });
  final List<Placed> shapes;
  final Offset origin;
  final double scale;
  final ColorScheme scheme;
  final TextStyle text;
  final String? selected;
  final bool edit;

  /// Free-hand outline being drawn (canvas units).
  final List<Offset>? stroke;

  /// Outline being tapped corner by corner (canvas units).
  final List<Offset> corners;

  /// Feature type id → its picture.
  final Map<String, IconData> icons;

  /// The opened block or field, drawn behind what is in it.
  final List<Offset>? outline;

  /// m² → text in the org's unit (default: acres).
  final String Function(num m2)? areaLabel;

  @override
  void paint(Canvas canvas, Size size) {
    Offset t(Offset p) => (p - origin) * scale;
    if (outline case final o?) {
      final path = Path()..addPolygon([for (final p in o) t(p)], true);
      canvas.drawPath(path, Paint()..color = scheme.surfaceContainerLow);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = scheme.outlineVariant,
      );
    }
    // the selected area over its neighbours (it is the one a drag moves), wells and buildings over all areas
    bool lifted(Placed x) => x.node.id == selected;
    final areas = shapes.where((x) => x.kind != 'features'), features = shapes.where((x) => x.kind == 'features');
    for (final sh in [
      ...areas.where((x) => !lifted(x)),
      ...areas.where(lifted),
      ...features.where((x) => !lifted(x)),
      ...features.where(lifted),
    ]) {
      final pts = [for (final p in sh.pts) t(p)];
      final isSel = sh.node.id == selected;
      if (sh.kind == 'features' && pts.length == 1) {
        canvas.drawCircle(pts.first, 14, Paint()..color = isSel ? scheme.primary : scheme.tertiary);
        canvas.drawCircle(
          pts.first,
          14,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = isSel ? 3 : 1.5
            ..color = scheme.onSurface,
        );
        final icon = icons[sh.node.type] ?? Icons.place;
        final glyph = TextPainter(
          text: TextSpan(
            text: String.fromCharCode(icon.codePoint),
            style: TextStyle(
              fontFamily: icon.fontFamily,
              package: icon.fontPackage,
              fontSize: 18,
              color: isSel ? scheme.onPrimary : scheme.onTertiary,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        glyph.paint(canvas, pts.first - Offset(glyph.width / 2, glyph.height / 2));
        continue;
      }
      if (sh.line || pts.length == 2) {
        canvas.drawPath(
          Path()..addPolygon(pts, false),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = isSel ? 8 : 6
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round
            ..color = isSel ? scheme.primary : scheme.outline,
        );
        continue;
      }
      final path = Path()..addPolygon(pts, true);
      final fill = switch (sh.kind) {
        'blocks' => scheme.primaryContainer,
        'fields' => scheme.secondaryContainer,
        'plots' => scheme.tertiaryContainer,
        _ => scheme.surfaceContainerHighest,
      };
      canvas.drawPath(path, Paint()..color = fill);
      final border = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSel ? 3 : 1.5
        ..color = isSel ? scheme.primary : scheme.outline;
      if (sh.auto) {
        // auto-laid out: dashed-looking double border tells it is not drawn yet
        canvas.drawPath(path, border..strokeWidth = 1);
        canvas.drawPath(Path()..addPolygon([for (final p in pts) p], true), border);
      } else {
        canvas.drawPath(path, border);
      }
    }
    _labels(canvas, t);
    // on top of the neighbours, so that every corner can be seen and taken
    for (final sh in shapes) {
      if (edit && sh.node.id == selected && sh.pts.length > 1) _handles(canvas, [for (final p in sh.pts) t(p)]);
    }
    if (corners.isNotEmpty) {
      final pts = [for (final p in corners) t(p)];
      canvas.drawPath(
        Path()..addPolygon(pts, false),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = scheme.primary,
      );
      _handles(canvas, pts);
    }
    final st = stroke;
    if (st != null && st.length > 1) {
      canvas.drawPath(
        Path()..addPolygon([for (final p in st) t(p)], false),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = scheme.primary,
      );
    }
  }

  void _handles(Canvas canvas, List<Offset> pts) {
    for (final p in pts) {
      canvas.drawCircle(p, 8, Paint()..color = scheme.primary);
    }
  }

  /// Names, each where it covers no icon and no other name. Without room an area's name goes to its middle all the
  /// same; that of a well, building or road is left out until the map is zoomed (or it is selected).
  void _labels(Canvas canvas, Offset Function(Offset) t) {
    final taken = [
      for (final sh in shapes)
        if (sh.isPoint) Rect.fromCircle(center: t(sh.pts.first), radius: 15),
    ];
    void place(TextPainter? tp, List<Offset> centres, {required bool always}) {
      if (tp == null || centres.isEmpty) return;
      Rect at(Offset c) => Rect.fromCenter(center: c, width: tp.width, height: tp.height);
      final free = centres.where((c) => !taken.any(at(c).deflate(1).overlaps)).firstOrNull;
      if (free == null && !always) return;
      final r = at(free ?? centres.first);
      taken.add(r);
      tp.paint(canvas, r.topLeft);
    }

    int rank(Placed x) => x.node.id == selected ? 0 : (x.kind != 'features' ? 1 : (x.isPoint ? 2 : 3));
    for (final sh in [...shapes]..sort((a, b) => rank(a).compareTo(rank(b)))) {
      final pts = [for (final p in sh.pts) t(p)];
      final sel = sh.node.id == selected;
      if (sh.isPoint) {
        final tp = _text(sh.node.name, 120, 1);
        if (tp == null) continue;
        final c = pts.first, dy = 16 + tp.height / 2, dx = 18 + tp.width / 2;
        place(tp, [c + Offset(0, dy), c - Offset(0, dy), c + Offset(dx, 0), c - Offset(dx, 0)], always: sel);
      } else if (sh.line || pts.length == 2) {
        place(_text(sh.node.name, 160, 1), [
          for (final f in const [0.5, 0.25, 0.75, 0.1, 0.9])
            for (var i = 0; i + 1 < pts.length; i++) Offset.lerp(pts[i], pts[i + 1], f)! + const Offset(0, 14),
        ], always: sel);
      } else {
        final r = polyBounds(pts);
        final area = sh.node.areaM2;
        final tp = _text(
          sh.node.name +
              (area == null ? '' : '\n${areaLabel?.call(area) ?? '${(area / 4046.8564224).toStringAsFixed(2)} ac'}'),
          r.width - 8,
          3,
        );
        if (tp == null) continue;
        // the middle first, then from the top down, where the whole name lies inside the shape
        final w = tp.width / 2, h = tp.height / 2;
        bool inside(Offset c) => [Offset(-w, -h), Offset(w, -h), Offset(-w, h), Offset(w, h)].every((o) => polyContains(pts, c + o));
        final spots = [
          r.center,
          for (var y = r.top + h + 4; y < r.bottom - h; y += 12)
            for (final x in [r.center.dx, r.left + w + 4, r.right - w - 4]) Offset(x, y),
        ].where(inside).toList();
        place(tp, spots.isEmpty ? [r.center] : spots, always: true);
      }
    }
  }

  TextPainter? _text(String s, double maxWidth, int lines) {
    if (maxWidth < 24) return null;
    return TextPainter(
      text: TextSpan(
        text: s,
        style: text.copyWith(color: scheme.onSurface),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      maxLines: lines,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
  }

  @override
  bool shouldRepaint(MapPainter old) => true;
}

/// Area in the org's unit, e.g. "2.5 Acre" / "10 गुंठा".
String _areaText(WidgetRef ref, BuildContext context, num m2) {
  final u = ref.read(orgAreaUnitProvider);
  final lang = Localizations.localeOf(context).languageCode;
  final f = ref.read(orgFormatProvider).value ?? const OrgFormat();
  return f.area(m2, u.toBase, uiLocale: lang, unitLabel: u.label(lang));
}
