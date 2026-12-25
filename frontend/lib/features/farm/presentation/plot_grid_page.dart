import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../application/farm_controllers.dart';
import '../data/farm_repository.dart';
import '../domain/plot_grid.dart';
import 'grid_painter.dart';

/// Plot seat-map grid (RULES §7): pan/zoom, tap or drag-rectangle selection,
/// whole row/column, filter selection, colour-by with legend, bulk actions.
class PlotGridPage extends ConsumerWidget {
  const PlotGridPage({super.key, required this.plotId, this.title});

  final String plotId;
  final String? title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final async = ref.watch(plotGridProvider(plotId));
    return Scaffold(
      appBar: AppBar(
        title: Text(title ?? l.plot),
        actions: [
          if (async.value case final s? when ref.watch(canProvider('plants.edit')) || ref.watch(canProvider('plants.delete')))
            PopupMenuButton<String>(
              key: const Key('grid-menu'),
              onSelected: (v) => switch (v) {
                'row1' => _editRow1(context, ref, plotId, s.grid),
                'texts' => _editTexts(context, ref, plotId, s.grid),
                _ => _startOver(context, ref, plotId),
              },
              itemBuilder: (_) => [
                if (ref.read(canProvider('plants.edit'))) ...[
                  PopupMenuItem(key: const Key('grid-row1'), value: 'row1', child: Text(l.gridRow1)),
                  PopupMenuItem(key: const Key('grid-texts'), value: 'texts', child: Text(l.gridTexts)),
                ],
                if (ref.read(canProvider('plants.delete')))
                  PopupMenuItem(key: const Key('grid-start-over'), value: 'clear', child: Text(l.gridStartOver)),
              ],
            ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(ApiException.from(e).message),
              TextButton(onPressed: () => ref.invalidate(plotGridProvider(plotId)), child: Text(l.retry)),
            ],
          ),
        ),
        data: (s) => s == null ? _GridGenerator(plotId: plotId) : PlotGridView(plotId: plotId, state: s),
      ),
    );
  }
}

/// Row 1 at the top or bottom. The plants stay in place; the rows are counted from the other end.
Future<void> _editRow1(BuildContext context, WidgetRef ref, String plotId, PackedGrid g) async {
  final l = AppLocalizations.of(context);
  final now = g.row1AtBottom ? 'bottom' : 'top';
  final pick = await showDialog<String>(
    context: context,
    builder: (dc) => SimpleDialog(
      title: Text(l.gridRow1Q),
      children: [
        for (final (v, label) in [('top', l.gridRow1Top), ('bottom', l.gridRow1Bottom)])
          SimpleDialogOption(
            key: Key('grid-row1-$v'),
            onPressed: () => Navigator.pop(dc, v),
            child: Row(
              children: [
                Icon(v == now ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                const SizedBox(width: Tokens.md),
                Expanded(child: Text(label)),
              ],
            ),
          ),
        Padding(padding: const EdgeInsets.fromLTRB(24, 8, 24, 8), child: Text(l.gridRow1Help)),
      ],
    ),
  );
  if (pick == null || pick == now || !context.mounted) return;
  await _saveView(context, ref, plotId, row1: pick);
}

/// "Near the bandh" above, "Near another field" below: which side of the field the farmer is looking at.
Future<void> _editTexts(BuildContext context, WidgetRef ref, String plotId, PackedGrid g) async {
  final r = await showDialog<({String top, String bottom})>(
    context: context,
    builder: (_) => _TextsDialog(top: g.labelTop, bottom: g.labelBottom),
  );
  if (r == null || !context.mounted) return;
  await _saveView(context, ref, plotId, labelTop: r.top, labelBottom: r.bottom);
}

Future<void> _saveView(BuildContext context, WidgetRef ref, String plotId, {String? row1, String? labelTop, String? labelBottom}) async {
  final l = AppLocalizations.of(context);
  try {
    await ref.read(plotGridProvider(plotId).notifier).saveView(row1: row1, labelTop: labelTop, labelBottom: labelBottom);
    if (context.mounted) showError(context, l.saved);
  } catch (e) {
    if (context.mounted) showError(context, ApiException.from(e).message);
  }
}

class _TextsDialog extends StatefulWidget {
  const _TextsDialog({required this.top, required this.bottom});
  final String top, bottom;
  @override
  State<_TextsDialog> createState() => _TextsDialogState();
}

class _TextsDialogState extends State<_TextsDialog> {
  late final _top = TextEditingController(text: widget.top), _bottom = TextEditingController(text: widget.bottom);

  @override
  void dispose() {
    _top.dispose();
    _bottom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l.gridTextsTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (key, c, label) in [('grid-text-top', _top, l.gridTextTop), ('grid-text-bottom', _bottom, l.gridTextBottom)])
            TextField(
              key: Key(key),
              controller: c,
              maxLength: 80,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: label),
            ),
          Text(l.gridTextsHelp),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(
          key: const Key('grid-texts-save'),
          onPressed: () => Navigator.pop(context, (top: _top.text.trim(), bottom: _bottom.text.trim())),
          child: Text(l.save),
        ),
      ],
    );
  }
}

/// Wrong rows or plants per row: delete all plants of the plot and create the grid again.
Future<void> _startOver(BuildContext context, WidgetRef ref, String plotId) async {
  final l = AppLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      title: Text(l.gridStartOverQ),
      content: SingleChildScrollView(child: Text(l.gridStartOverBody)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogCtx, false), child: Text(l.cancel)),
        FilledButton(
          key: const Key('grid-start-over-confirm'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(dialogCtx).colorScheme.error,
            foregroundColor: Theme.of(dialogCtx).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(dialogCtx, true),
          child: Text(l.delete),
        ),
      ],
    ),
  );
  if (ok != true) return;
  try {
    await ref.read(plotGridProvider(plotId).notifier).clearGrid();
  } catch (e) {
    if (context.mounted) showError(context, ApiException.from(e).message);
  }
}

/// Shown for a plot with no plants yet: rows × plants per row (+ irregular rows).
class _GridGenerator extends ConsumerStatefulWidget {
  const _GridGenerator({required this.plotId});
  final String plotId;
  @override
  ConsumerState<_GridGenerator> createState() => _GridGeneratorState();
}

class _GridGeneratorState extends ConsumerState<_GridGenerator> {
  final _rows = TextEditingController(text: '10');
  final _perRow = TextEditingController(text: '20');
  final _lengths = TextEditingController();
  bool _stagger = false, _snake = false, _busy = false;
  String? _error;

  Future<void> _go() async {
    final rows = int.tryParse(_rows.text), per = int.tryParse(_perRow.text);
    if (rows == null || per == null || rows < 1 || per < 1) return;
    final lengths = _lengths.text.trim().isEmpty
        ? null
        : [
            for (final s in _lengths.text.split(RegExp(r'[,\s]+')))
              if (s.isNotEmpty) int.tryParse(s) ?? per,
          ];
    setState(() => _busy = true);
    try {
      await ref.read(plotGridProvider(widget.plotId).notifier).generate({
        'rows': rows,
        'per_row': per,
        'row_lengths': ?lengths,
        'stagger': _stagger,
        'numbering': _snake ? 'snake' : 'ltr',
      });
    } catch (e) {
      setState(() => _error = ApiException.from(e).message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Tokens.maxContentWidth),
        child: ListView(
          padding: const EdgeInsets.all(Tokens.md),
          children: [
            Text(l.gridEmpty, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: Tokens.md),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('grid-rows'),
                    controller: _rows,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: l.gridRows),
                  ),
                ),
                const SizedBox(width: Tokens.md),
                Expanded(
                  child: TextField(
                    key: const Key('grid-per-row'),
                    controller: _perRow,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: l.gridPerRow),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Tokens.md),
            TextField(
              controller: _lengths,
              decoration: InputDecoration(labelText: l.gridRowLengths, helperText: l.gridRowLengthsHelp),
            ),
            SwitchListTile(value: _stagger, onChanged: (v) => setState(() => _stagger = v), title: Text(l.gridStagger)),
            SwitchListTile(value: _snake, onChanged: (v) => setState(() => _snake = v), title: Text(l.gridSnake)),
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: Tokens.md),
            FilledButton(key: const Key('grid-generate'), onPressed: _busy ? null : _go, child: Text(l.gridGenerate)),
          ],
        ),
      ),
    );
  }
}

class PlotGridView extends ConsumerStatefulWidget {
  const PlotGridView({super.key, required this.plotId, required this.state});
  final String plotId;
  final GridState state;
  @override
  ConsumerState<PlotGridView> createState() => _PlotGridViewState();
}

class _PlotGridViewState extends ConsumerState<PlotGridView> {
  static const cell = 24.0;

  /// Room around the grid for the row numbers (left) and the side texts (top, bottom).
  static const margin = EdgeInsets.fromLTRB(36, 44, 12, 44);
  final _tc = TransformationController();
  ColourBy _by = ColourBy.status;
  bool _selectMode = false;
  Offset? _dragStart;
  Rect? _drag;

  PackedGrid get g => widget.state.grid;
  PlotGridController get _ctl => ref.read(plotGridProvider(widget.plotId).notifier);

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  Offset _toGrid(Offset local) => local / cell;

  int _hit(Offset gridPt) => g.indexAtPoint(gridPt);

  /// How many plants, by category and variety, counted from the grid itself (works offline too).
  Future<void> _counts() async {
    var names = <String, String>{};
    if (g.varieties.isNotEmpty) {
      try {
        names = await ref.read(farmRepositoryProvider).varietyNames();
      } catch (_) {} // offline without a cached list: numbered varieties
    }
    if (!mounted) return;
    final l = AppLocalizations.of(context);
    final c = g.counts();
    final bold = Theme.of(context).textTheme.titleMedium;
    Widget line(String key, String label, int n, {IconData? icon, bool strong = false}) => ListTile(
      key: Key('count-$key'),
      dense: !strong,
      leading: icon == null ? null : Icon(icon),
      title: Text(label, style: strong ? bold : null),
      trailing: Text('$n', style: bold),
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.8),
          child: ListView(
            shrinkWrap: true,
            children: [
              line('plants', l.totalPlants, c.plants, icon: Icons.park_outlined, strong: true),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Tokens.md),
                child: Text(l.plantCountSum(c.places, c.vacant, c.blocked, c.plants)),
              ),
              line('healthy', l.healthyPlants, c.healthy, icon: Icons.check_circle_outline),
              line('sick', l.statusSick, c.sick, icon: Icons.coronavirus_outlined),
              line('dead', l.statusDead, c.dead, icon: Icons.close),
              if (c.flagged > 0) line('flagged', l.flagged, c.flagged, icon: Icons.flag_outlined),
              const Divider(),
              line('places', l.totalPlaces, c.places, icon: Icons.grid_on),
              line('vacant', l.vacantGaps, c.vacant, icon: Icons.radio_button_unchecked),
              line('blocked', l.kindBlocked, c.blocked, icon: Icons.block),
              if (c.byVariety.any((n) => n > 0)) ...[
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.sm, Tokens.md, 0),
                  child: Text(l.plantsByVariety, style: Theme.of(sheetCtx).textTheme.titleSmall),
                ),
                for (var k = 0; k < g.varieties.length; k++)
                  if (c.byVariety[k] > 0) line('variety-$k', names[g.varieties[k]] ?? l.varietyNumber(k + 1), c.byVariety[k]),
                if (c.noVariety > 0) line('no-variety', l.noVarietySet, c.noVariety),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _rowOrColumn(int i) async {
    final l = AppLocalizations.of(context);
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(g.code(i))),
            ListTile(
              key: const Key('grid-open-plant'),
              leading: const Icon(Icons.park_outlined),
              title: Text(l.openPlant),
              onTap: () => Navigator.pop(sheetCtx, 'open'),
            ),
            ListTile(leading: const Icon(Icons.table_rows_outlined), title: Text(l.selectRow), onTap: () => Navigator.pop(sheetCtx, 'row')),
            ListTile(leading: const Icon(Icons.view_column_outlined), title: Text(l.selectColumn), onTap: () => Navigator.pop(sheetCtx, 'col')),
          ],
        ),
      ),
    );
    if (pick == 'open' && mounted) {
      await context.push('/more/farm/plant/${g.ids[i]}?code=${Uri.encodeComponent(g.code(i))}');
      return;
    }
    if (pick == 'row') _ctl.select(g.inRow(g.row[i]));
    if (pick == 'col') _ctl.select(g.inColumn(g.pos[i]));
  }

  /// Rows from–to, and optionally only plants from–to in each of them.
  Future<void> _selectRange() async {
    final r = await showDialog<({int row0, int row1, int from, int? to})>(context: context, builder: (_) => _RangeDialog(rows: g.rows));
    if (r == null || !mounted) return;
    final hit = g.inRange(r.row0, r.row1, from: r.from, to: r.to).toList();
    if (hit.isEmpty) return showError(context, AppLocalizations.of(context).rangeEmpty);
    _ctl.select(hit);
  }

  Future<void> _selectWhere() async {
    final l = AppLocalizations.of(context);
    final pick = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (k, label) in [
              ('sick', l.statusSick),
              ('dead', l.statusDead),
              ('vacant', l.kindVacant),
              ('blocked', l.kindBlocked),
              ('flagged', l.flagged),
            ])
              ListTile(title: Text(l.selectAll(label)), onTap: () => Navigator.pop(sheetCtx, k)),
            if (g.varieties.isNotEmpty)
              ListTile(
                key: const Key('grid-select-variety'),
                leading: const Icon(Icons.category_outlined),
                title: Text(l.selectByVariety),
                onTap: () => Navigator.pop(sheetCtx, 'variety'),
              ),
          ],
          ),
        ),
      ),
    );
    if (pick == null) return;
    if (pick == 'variety') return _selectVariety();
    _ctl.select(
      g.where(
        (i) => switch (pick) {
          'sick' => g.kind[i] == PackedGrid.kTree && g.status[i] == PackedGrid.sSick,
          'dead' => g.kind[i] == PackedGrid.kTree && g.status[i] == PackedGrid.sDead,
          'vacant' => g.kind[i] == PackedGrid.kVacant,
          'blocked' => g.kind[i] == PackedGrid.kBlocked,
          _ => g.flagged.contains(i),
        },
      ),
    );
  }

  /// Select every plant of one variety (TODO 15). Names come from the catalogue; unknown ids show a number.
  Future<void> _selectVariety() async {
    final l = AppLocalizations.of(context);
    var names = <String, String>{};
    try {
      names = await ref.read(farmRepositoryProvider).varietyNames();
    } catch (_) {} // offline without a cached list: numbered varieties
    if (!mounted) return;
    final counts = List<int>.filled(g.varieties.length, 0);
    for (var i = 0; i < g.length; i++) {
      if (g.kind[i] == PackedGrid.kTree && g.variety[i] >= 0) counts[g.variety[i]]++;
    }
    final colours = GridPalette(Theme.of(context).colorScheme).colours(ColourBy.variety);
    final v = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(title: Text(l.selectByVariety)),
              for (var k = 0; k < g.varieties.length; k++)
                if (counts[k] > 0)
                  ListTile(
                    key: Key('grid-variety-$k'),
                    leading: Container(width: 18, height: 18, color: colours[3 + k % (colours.length - 3)]),
                    title: Text(names[g.varieties[k]] ?? l.varietyNumber(k + 1), overflow: TextOverflow.ellipsis),
                    trailing: Text('${counts[k]}'),
                    onTap: () => Navigator.pop(sheetCtx, k),
                  ),
            ],
          ),
        ),
      ),
    );
    if (v == null) return;
    _ctl.select(g.where((i) => g.kind[i] == PackedGrid.kTree && g.variety[i] == v), add: false);
  }

  Future<void> _colourBy(ColourBy? v) async {
    if (v == null) return;
    setState(() => _by = v);
    if ((v == ColourBy.yieldKg || v == ColourBy.lastActivity) && g.yieldKg == null) {
      try {
        await _ctl.loadStats();
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
      }
    }
  }

  Future<void> _actions() async {
    final l = AppLocalizations.of(context);
    final gaps = widget.state.selected.where((i) => g.kind[i] == PackedGrid.kVacant).length;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(title: Text(l.selectedCount(widget.state.selected.length))),
              for (final (a, label, icon) in [
                if (gaps > 0) ('plant', l.plantGaps(gaps), Icons.add_circle_outline),
                ('dead', l.markDead, Icons.close),
                ('sick', l.markSick, Icons.coronavirus_outlined),
                ('alive', l.markAlive, Icons.check_circle_outline),
                ('vacant', l.markVacant, Icons.radio_button_unchecked),
                ('blocked', l.markBlocked, Icons.block),
                ('removed', l.markRemoved, Icons.delete_outline),
                ('replant', l.replant, Icons.park_outlined),
                ('set_variety', l.setVariety, Icons.category_outlined),
                ('set_planted', l.setPlantedDate, Icons.event_outlined),
              ])
                ListTile(key: Key('bulk-$a'), leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(sheetCtx, a)),
            ],
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    String? variety, planted;
    if (action == 'set_variety') {
      variety = await _pickVariety();
      if (variety == null) return;
    } else if (action == 'set_planted') {
      final now = DateTime.now();
      final d = await showDatePicker(context: context, initialDate: now, firstDate: DateTime(1900), lastDate: now);
      if (d == null) return;
      planted = '${d.year.toString().padLeft(4, '0')}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
    }
    if (!mounted) return;
    try {
      final sent = await _ctl.bulk(action, varietyId: variety, plantedOn: planted);
      if (mounted) showError(context, sent ? l.saved : l.savedOffline);
    } catch (e) {
      if (mounted) showError(context, ApiException.from(e).message);
    }
  }

  Future<String?> _pickVariety() async {
    final List<Map<String, dynamic>> rows;
    try {
      rows = await ref.read(farmRepositoryProvider).catalog('variety');
    } catch (e) {
      if (mounted) showError(context, ApiException.from(e).message);
      return null;
    }
    if (!mounted) return null;
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(title: Text(AppLocalizations.of(sheetCtx).setVariety)),
              for (final v in rows)
                ListTile(
                  key: Key('set-variety-${v['id']}'),
                  title: Text(v['name'] as String? ?? ''),
                  onTap: () => Navigator.pop(sheetCtx, v['id'] as String),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final palette = GridPalette(scheme);
    final sel = widget.state.selected;
    final size = Size(g.extent.width * cell, g.extent.height * cell);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Tokens.sm),
          child: Wrap(
            spacing: Tokens.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Narrow phone or large text: the picker takes the full row so its label can shrink.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width - 2 * Tokens.sm),
                child: DropdownButton<ColourBy>(
                  isExpanded: MediaQuery.sizeOf(context).width / MediaQuery.textScalerOf(context).scale(1) < 400,
                  value: _by,
                  key: const Key('grid-colour-by'),
                  onChanged: _colourBy,
                  items: [
                    DropdownMenuItem(value: ColourBy.status, child: Text(l.colourByStatus)),
                    DropdownMenuItem(value: ColourBy.health, child: Text(l.colourByHealth)),
                    DropdownMenuItem(value: ColourBy.variety, child: Text(l.colourByVariety)),
                    DropdownMenuItem(value: ColourBy.flag, child: Text(l.colourByFlag)),
                    DropdownMenuItem(value: ColourBy.yieldKg, child: Text(l.colourByYield)),
                    DropdownMenuItem(value: ColourBy.lastActivity, child: Text(l.colourByLastActivity)),
                  ],
                ),
              ),
              FilterChip(
                key: const Key('grid-select-mode'),
                label: Text(l.dragSelect),
                selected: _selectMode,
                onSelected: (v) => setState(() => _selectMode = v),
              ),
              ActionChip(
                key: const Key('grid-select-range'),
                avatar: const Icon(Icons.table_rows_outlined, size: 18),
                label: Text(l.selectRange),
                onPressed: _selectRange,
              ),
              TextButton.icon(onPressed: _selectWhere, icon: const Icon(Icons.filter_alt_outlined), label: Text(l.selectWhere)),
              ActionChip(
                key: const Key('grid-counts'),
                avatar: const Icon(Icons.functions, size: 18),
                label: Text(l.plantCount),
                onPressed: _counts,
              ),
              if (sel.isNotEmpty) TextButton(onPressed: _ctl.clear, child: Text(l.clearSelection)),
              if (widget.state.queued > 0) Chip(avatar: const Icon(Icons.cloud_off, size: 18), label: Text(l.queuedChanges(widget.state.queued))),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final viewport = Size(box.maxWidth, box.maxHeight);
              return InteractiveViewer(
                transformationController: _tc,
                constrained: false,
                minScale: 0.02,
                maxScale: 6,
                panEnabled: !_selectMode,
                // a long grid needs more room, or its texts have no place on the screen when zoomed far out
                boundaryMargin: EdgeInsets.all(math.max(400, size.longestSide * 0.1)),
                child: Padding(
                  padding: margin,
                  child: GestureDetector(
                    dragStartBehavior: DragStartBehavior.down, // the rectangle starts where the finger went down
                    onTapUp: (d) => _ctl.toggle(_hit(_toGrid(d.localPosition))),
                    onLongPressStart: (d) {
                      final i = _hit(_toGrid(d.localPosition));
                      if (i >= 0) _rowOrColumn(i);
                    },
                    onPanStart: _selectMode ? (d) => setState(() => _dragStart = _toGrid(d.localPosition)) : null,
                    onPanUpdate: _selectMode && _dragStart != null ? (d) => setState(() => _drag = Rect.fromPoints(_dragStart!, _toGrid(d.localPosition))) : null,
                    onPanEnd: _selectMode
                        ? (_) {
                            if (_drag != null) _ctl.select(g.inRect(_drag!));
                            setState(() => _drag = _dragStart = null);
                          }
                        : null,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        key: const Key('plot-grid'),
                        size: size,
                        painter: PlotGridPainter(
                          grid: g,
                          selected: sel,
                          colourBy: _by,
                          palette: palette,
                          cell: cell,
                          transform: _tc,
                          viewportSize: viewport,
                          tick: widget.state.tick,
                          dragRect: _drag,
                          origin: margin.topLeft,
                          labelStyle: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        _Legend(by: _by, palette: palette),
        if (sel.isNotEmpty && ref.watch(canProvider('plants.edit')))
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(Tokens.sm),
              child: FilledButton.icon(
                key: const Key('bulk-actions'),
                onPressed: _actions,
                icon: const Icon(Icons.checklist),
                label: Text(l.actOnSelected(sel.length)),
              ),
            ),
          ),
      ],
    );
  }
}

/// "Row 3 to 5, plant 10 to 20": the plant fields are optional (empty = the whole row).
class _RangeDialog extends StatefulWidget {
  const _RangeDialog({required this.rows});
  final int rows;
  @override
  State<_RangeDialog> createState() => _RangeDialogState();
}

class _RangeDialogState extends State<_RangeDialog> {
  final _c = [for (var i = 0; i < 4; i++) TextEditingController()];
  bool _bad = false;

  @override
  void dispose() {
    for (final c in _c) {
      c.dispose();
    }
    super.dispose();
  }

  void _done() {
    final v = [for (final c in _c) int.tryParse(c.text.trim())];
    final row0 = v[0], row1 = v[1] ?? v[0], from = v[2] ?? 1, to = v[3];
    final junk = [for (var i = 0; i < 4; i++) v[i] == null && _c[i].text.trim().isNotEmpty].contains(true);
    if (junk || row0 == null || row0 < 1 || row1! < row0 || row0 > widget.rows || from < 1 || (to != null && to < from)) {
      setState(() => _bad = true);
      return;
    }
    Navigator.pop(context, (row0: row0, row1: row1, from: from, to: to));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    Widget field(int i, String key, String label) => Expanded(
      child: TextField(
        key: Key('range-$key'),
        controller: _c[i],
        autofocus: i == 0,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: label),
      ),
    );
    return AlertDialog(
      title: Text(l.selectRange),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [field(0, 'row0', l.rangeRowFrom), const SizedBox(width: Tokens.md), field(1, 'row1', l.rangeTo)]),
            const SizedBox(height: Tokens.sm),
            Row(children: [field(2, 'from', l.rangePlantFrom), const SizedBox(width: Tokens.md), field(3, 'to', l.rangeTo)]),
            const SizedBox(height: Tokens.sm),
            Text(l.rangeHelp(widget.rows), style: _bad ? TextStyle(color: Theme.of(context).colorScheme.error) : null),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(key: const Key('range-select'), onPressed: _done, child: Text(l.selectWord)),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.by, required this.palette});
  final ColourBy by;
  final GridPalette palette;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = palette.colours(by);
    final items = <(Color, String, IconData?)>[
      (c[0], l.kindVacant, Icons.radio_button_unchecked),
      (c[1], l.kindBlocked, Icons.block),
      ...switch (by) {
        ColourBy.status => [(c[3], l.statusAlive, null), (c[4], l.statusSick, Icons.circle), (c[5], l.statusDead, Icons.close)],
        ColourBy.health => [(c[2], l.unknown, null), for (var h = 0; h <= 4; h++) (c[3 + h], l.healthLevel(h), null)],
        ColourBy.variety => [(c[2], l.unknown, null), (c[3], l.varietyColours, null)],
        ColourBy.flag => [(c[3], l.noFlag, null), (c[4], l.flagged, Icons.flag)],
        ColourBy.yieldKg => [(c[2], l.noHarvestYet, null), (c[3], l.yieldLowest, null), (c[7], l.yieldHighest, null)],
        ColourBy.lastActivity => [
          (c[2], l.neverWorked, null),
          (c[7], l.withinWeek, null),
          (c[5], l.withinThreeMonths, null),
          (c[3], l.overSixMonths, null),
        ],
      },
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Tokens.sm, vertical: Tokens.xs),
      child: Wrap(
        spacing: Tokens.md,
        runSpacing: Tokens.xs,
        children: [
          for (final (colour, label, icon) in items)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 18,
                  height: 18,
                  color: colour,
                  child: icon == null ? null : Icon(icon, size: 14, color: Theme.of(context).colorScheme.onSurface),
                ),
                const SizedBox(width: Tokens.xs),
                Flexible(child: Text(label)), // wraps on narrow phones / large text
              ],
            ),
        ],
      ),
    );
  }
}

/// Used by the map page to open a plot.
String plotTitle(Node plot) => plot.code.isEmpty ? plot.name : '${plot.name} (${plot.code})';
