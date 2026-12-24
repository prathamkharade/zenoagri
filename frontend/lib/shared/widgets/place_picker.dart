import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/app_theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../data/entity_api.dart';

/// The levels of a place, widest first. Their API keys are [PlaceLevel.key].
enum PlaceLevel {
  farm('farm_id'),
  block('block_id'),
  field('field_id'),
  plot('plot_id');

  const PlaceLevel(this.key);
  final String key;
}

/// Where on the farm: farm → block → field → plot. Lower levels are null for "the whole of it".
class PlaceValue {
  const PlaceValue({this.farm, this.block, this.field, this.plot, this.label = ''});

  factory PlaceValue.fromJson(Map<String, dynamic> j) => PlaceValue(
    farm: j['farm_id'] as String?,
    block: j['block_id'] as String?,
    field: j['field_id'] as String?,
    plot: j['plot_id'] as String?,
  );

  final String? farm, block, field, plot;

  /// Names of the chosen levels ("North › Field 2"), for filter chips.
  final String label;

  String? operator [](PlaceLevel l) => switch (l) {
    PlaceLevel.farm => farm,
    PlaceLevel.block => block,
    PlaceLevel.field => field,
    PlaceLevel.plot => plot,
  };

  /// The most specific level chosen.
  PlaceLevel? get level => PlaceLevel.values.reversed.where((l) => this[l] != null).firstOrNull;

  Map<String, dynamic> toJson() => {for (final l in PlaceLevel.values) l.key: this[l]};

  bool same(PlaceValue o) => PlaceLevel.values.every((l) => this[l] == o[l]);
}

typedef _Rows = List<Map<String, dynamic>>;

/// Dropdowns farm → block → field → plot. Every level under the farm is optional, a level can be skipped (picking a
/// field fills in its block) and levels the farm does not have are not shown. With one farm there is no farm choice.
class PlacePicker extends ConsumerStatefulWidget {
  const PlacePicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.keyPrefix = 'place',
    this.preselect = true,
    this.required,
  });

  final PlaceValue value;
  final ValueChanged<PlaceValue> onChanged;
  final String keyPrefix;

  /// Report the only farm as chosen right away (new records; not for edits, which must not change by opening).
  final bool preselect;

  /// Marks this level and the ones above it with `*`.
  final PlaceLevel? required;

  @override
  ConsumerState<PlacePicker> createState() => _PlacePickerState();
}

class _PlacePickerState extends ConsumerState<PlacePicker> {
  _Rows? _farms;
  _Rows _blocks = const [], _fields = const [], _plots = const [];
  String? _farmLoaded, _plotsLoaded;
  bool _failed = false;

  EntityApi get _api => ref.read(entityApiProvider);

  /// The farm the lower levels are listed for: the chosen one, or the only one.
  String? get _farm => widget.value.farm ?? (_farms?.length == 1 ? _farms!.single['id'] as String : null);

  @override
  void initState() {
    super.initState();
    unawaited(_loadFarms());
  }

  @override
  void didUpdateWidget(PlacePicker old) {
    super.didUpdateWidget(old);
    unawaited(_sync());
  }

  Future<void> _loadFarms() async {
    try {
      final farms = await _api.rows('/v1/farms?sort=name');
      if (!mounted) return;
      setState(() => _farms = farms);
      if (farms.length == 1 && widget.value.farm == null && widget.preselect) {
        widget.onChanged(PlaceValue(farm: farms.single['id'] as String));
      }
      await _sync();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  /// Loads the lists the current choice needs.
  Future<void> _sync() async {
    final farm = _farm;
    if (farm != null && farm != _farmLoaded) {
      _farmLoaded = farm;
      try {
        final r = await Future.wait([
          _api.rows('/v1/blocks?filter[farm_id]=$farm&sort=name'),
          _api.rows('/v1/fields?filter[farm_id]=$farm&sort=name'),
        ]);
        if (!mounted || _farmLoaded != farm) return;
        setState(() {
          _blocks = r[0];
          _fields = r[1];
          _failed = false;
        });
      } catch (_) {
        if (mounted) setState(() => _failed = true);
      }
    }
    final v = widget.value;
    final under = v.field != null ? 'filter[field_id]=${v.field}' : (v.block != null ? 'filter[block_id]=${v.block}' : null);
    if (under == _plotsLoaded) return;
    _plotsLoaded = under;
    if (under == null) {
      if (mounted) setState(() => _plots = const []);
      return;
    }
    try {
      final plots = await _api.rows('/v1/plots?$under&sort=name');
      if (mounted && _plotsLoaded == under) setState(() => _plots = plots);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  static Map<String, dynamic>? _row(_Rows rows, String? id) => id == null ? null : rows.where((r) => r['id'] == id).firstOrNull;
  static String _name(Map<String, dynamic>? r) => '${r?['name'] ?? ''}';

  void _pick(PlaceLevel level, String? id) {
    final v = widget.value;
    String? farm = _farm, block = v.block, field = v.field, plot = v.plot;
    switch (level) {
      case PlaceLevel.farm:
        farm = id;
        block = field = plot = null;
      case PlaceLevel.block:
        block = id;
        field = plot = null;
      case PlaceLevel.field:
        field = id;
        plot = null;
        block = _row(_fields, id)?['block_id'] as String? ?? block;
      case PlaceLevel.plot:
        plot = id;
        field = _row(_plots, id)?['field_id'] as String? ?? field;
    }
    final names = [
      if ((_farms?.length ?? 0) > 1) _name(_row(_farms!, farm)),
      _name(_row(_blocks, block)),
      _name(_row(_fields, field)),
      _name(_row(_plots, plot)),
    ].where((s) => s.isNotEmpty);
    widget.onChanged(PlaceValue(farm: farm, block: block, field: field, plot: plot, label: names.join(' › ')));
  }

  Widget _drop(PlaceLevel level, String label, _Rows rows, String Function(Map<String, dynamic>) text) {
    final l = AppLocalizations.of(context);
    final cur = level == PlaceLevel.farm ? _farm : widget.value[level];
    final must = widget.required != null && level.index <= widget.required!.index;
    return Padding(
      padding: const EdgeInsets.only(bottom: Tokens.sm),
      child: DropdownButtonFormField<String?>(
        key: Key('${widget.keyPrefix}-${level.key}'),
        // a place deleted meanwhile is no longer listed: shown as not chosen
        initialValue: _row(rows, cur) == null ? null : cur,
        isExpanded: true,
        decoration: InputDecoration(labelText: must ? '$label *' : label),
        items: [
          DropdownMenuItem<String?>(value: null, child: Text(level == PlaceLevel.farm ? l.none : l.placeAll)),
          for (final r in rows)
            DropdownMenuItem<String?>(value: r['id'] as String, child: Text(text(r), overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (id) => _pick(level, id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final v = widget.value;
    if (_farms == null) return _failed ? Text(l.couldNotLoad) : const LinearProgressIndicator();
    final fields = [for (final f in _fields) if (v.block == null || f['block_id'] == v.block) f];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_farms!.length != 1) _drop(PlaceLevel.farm, l.farm, _farms!, _name),
        if (_farm != null) ...[
          if (_blocks.isNotEmpty) _drop(PlaceLevel.block, l.block, _blocks, _name),
          if (fields.isNotEmpty)
            _drop(PlaceLevel.field, l.field, fields, (f) {
              final block = v.block == null ? _name(_row(_blocks, f['block_id'] as String?)) : '';
              return block.isEmpty ? _name(f) : '$block › ${_name(f)}';
            }),
          if (_plots.isNotEmpty)
            _drop(PlaceLevel.plot, l.plot, _plots, (p) {
              final field = v.field == null ? _name(_row(_fields, p['field_id'] as String?)) : '';
              return field.isEmpty ? _name(p) : '$field › ${_name(p)}';
            }),
        ],
        if (_failed) Text(l.couldNotLoad),
      ],
    );
  }
}

/// "Home farm › North › Field 2" under a list row or on a detail card; nothing without a place.
class PlaceLine extends StatelessWidget {
  const PlaceLine(this.name, {super.key});
  final Object? name;

  @override
  Widget build(BuildContext context) => '${name ?? ''}'.isEmpty
      ? const SizedBox.shrink()
      : Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.place_outlined, size: 16),
            const SizedBox(width: Tokens.xs),
            Flexible(child: Text('$name', overflow: TextOverflow.ellipsis)),
          ],
        );
}
