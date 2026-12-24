import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/app_theme.dart';
import '../../core/pagination/paged.dart';
import '../../l10n/gen/app_localizations.dart';
import '../data/entity_api.dart';
import 'paged_list_view.dart';
import 'place_picker.dart';
import 'record_form.dart' show FieldOptions, ymd;

enum _FilterKind { choice, toggle, date, place }

/// One filter chip of a list. [key] is the API filter without its brackets: `kind`, `status][in`.
class ListFilter {
  /// Pick one value; from fixed [options] or a [load]er (lookup list, members…). An option '' means "all".
  const ListFilter(this.key, this.label, {this.options, this.load}) : _kind = _FilterKind.choice, instant = false;

  /// On/off: on sends `true`.
  const ListFilter.toggle(this.key, this.label) : _kind = _FilterKind.toggle, options = null, load = null, instant = false;

  /// This month, last month, this year or any range. [instant]: the column holds a time, not a day.
  const ListFilter.date(this.key, this.label, {this.instant = false}) : _kind = _FilterKind.date, options = null, load = null;

  /// Farm, block, field or plot (the server matches everything inside it).
  const ListFilter.place(this.label) : key = 'place', _kind = _FilterKind.place, options = null, load = null, instant = false;

  final String key, label;
  final FieldOptions? options;
  final Future<FieldOptions> Function()? load;
  final bool instant;
  final _FilterKind _kind;

  /// The query filters this chip owns.
  List<String> get keys => switch (_kind) {
    _FilterKind.date => ['$key][gte', instant ? '$key][lt' : '$key][lte'],
    _FilterKind.place => [for (final l in PlaceLevel.values) l.key],
    _ => [key],
  };
}

/// Search and filters of a [PagedNotifier] list; give it to [PagedListView.tools].
class ListTools {
  const ListTools(this.list, {this.filters = const [], this.search = true, this.belowHeader = false});
  final PagedNotifier<Object?> list;
  final List<ListFilter> filters;
  final bool search;

  /// Under the list's header (when the header has content of its own) instead of on top.
  final bool belowHeader;

  bool active(ListQuery q) {
    final init = list.initialQuery.filters;
    return q.q.trim().isNotEmpty ||
        filters.any((f) => f.keys.any((k) => (q.filters[k] ?? '') != (init[k] ?? '')));
  }

  void clear(ListQuery q) {
    final init = list.initialQuery;
    list.setQuery(ListQuery(
      sort: init.sort,
      limit: q.limit,
      filters: {
        for (final e in q.filters.entries)
          if (!filters.any((f) => f.keys.contains(e.key))) e.key: e.value,
        for (final f in filters)
          for (final k in f.keys) k: ?init.filters[k],
      },
    ));
  }
}

/// Options from fixed values and their label function.
FieldOptions optionsOf(Iterable<String> values, String Function(String) label) => [for (final v in values) (v, label(v))];

/// A farm filter for lists that only know the farm; none when the org has one farm.
final farmOptionsProvider = FutureProvider.autoDispose<FieldOptions>((ref) async {
  try {
    final rows = await ref.read(entityApiProvider).rows('/v1/farms?sort=name');
    return [for (final r in rows) ('${r['id']}', '${r['name'] ?? ''}')];
  } catch (_) {
    return const [];
  }
});

List<ListFilter> farmFilter(WidgetRef ref, AppLocalizations l) {
  final farms = ref.watch(farmOptionsProvider).value ?? const [];
  return [if (farms.length > 1) ListFilter('farm_id', l.farm, options: farms)];
}

/// Names of values picked before, so a chip can say "Type: Pump" when its list is opened again.
final _names = <String, String>{};

class ListToolsBar extends ConsumerStatefulWidget {
  const ListToolsBar({super.key, required this.tools, required this.query});
  final ListTools tools;
  final ListQuery query;

  @override
  ConsumerState<ListToolsBar> createState() => _ListToolsBarState();
}

class _ListToolsBarState extends ConsumerState<ListToolsBar> {
  ListTools get _t => widget.tools;
  Map<String, String> get _f => widget.query.filters;
  Map<String, String> get _init => _t.list.initialQuery.filters;

  void _set(ListFilter f, Map<String, String> values) {
    final q = widget.query;
    _t.list.setQuery(q.copyWith(filters: {
      for (final e in q.filters.entries)
        if (!f.keys.contains(e.key)) e.key: e.value,
      ...values,
    }));
  }

  void _reset(ListFilter f) => _set(f, {for (final k in f.keys) k: ?_init[k]});

  bool _on(ListFilter f) => f.keys.any((k) => (_f[k] ?? '') != (_init[k] ?? ''));

  String? _value(ListFilter f) {
    final ml = MaterialLocalizations.of(context);
    switch (f._kind) {
      case _FilterKind.date:
        final from = DateTime.tryParse(_f[f.keys[0]] ?? '')?.toLocal();
        var to = DateTime.tryParse(_f[f.keys[1]] ?? '')?.toLocal();
        if (from == null || to == null) return null;
        if (f.instant) to = to.subtract(const Duration(days: 1));
        return '${ml.formatCompactDate(from)} – ${ml.formatCompactDate(to)}';
      case _FilterKind.place:
        final id = f.keys.map((k) => _f[k]).nonNulls.firstOrNull;
        return _names['place/$id'];
      default:
        final v = _f[f.key] ?? '';
        return f.options?.where((o) => o.$1 == v).firstOrNull?.$2 ?? _names['${f.key}/$v'];
    }
  }

  Future<void> _open(ListFilter f) async {
    switch (f._kind) {
      case _FilterKind.toggle:
        _on(f) ? _reset(f) : _set(f, {f.key: 'true'});
      case _FilterKind.choice:
        final v = await _sheet<(String, String)>((_) => _Choices(filter: f, selected: _f[f.key] ?? ''));
        if (v == null || !mounted) return;
        _names['${f.key}/${v.$1}'] = v.$2;
        _set(f, {f.key: v.$1});
      case _FilterKind.date:
        final r = await _sheet<DateTimeRange>((_) => _Dates(label: f.label));
        if (r == null || !mounted) return;
        final end = r.end;
        _set(f, {
          f.keys[0]: f.instant ? r.start.toUtc().toIso8601String() : ymd(r.start),
          f.keys[1]: f.instant ? DateTime(end.year, end.month, end.day + 1).toUtc().toIso8601String() : ymd(end),
        });
      case _FilterKind.place:
        final v = await _sheet<PlaceValue>((_) => _Places(label: f.label));
        final level = v?.level;
        if (v == null || level == null || !mounted) return;
        _names['place/${v[level]}'] = v.label;
        _set(f, {level.key: v[level]!});
    }
  }

  Future<T?> _sheet<T>(WidgetBuilder builder) =>
      showModalBottomSheet<T>(context: context, isScrollControlled: true, showDragHandle: true, builder: builder);

  Widget _chip(ListFilter f) {
    final l = AppLocalizations.of(context);
    final on = _on(f);
    final key = Key('filter-${f.key.split(']').first}');
    if (f._kind == _FilterKind.toggle) {
      return FilterChip(key: key, label: Text(f.label), selected: on, onSelected: (_) => _open(f));
    }
    final value = on ? _value(f) : null;
    return InputChip(
      key: key,
      label: ConstrainedBox(
        // a long name must not push the chip past the screen edge
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(value == null ? f.label : '${f.label}: $value', overflow: TextOverflow.ellipsis)),
            if (!on) const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
      selected: on,
      showCheckmark: false,
      onPressed: () => _open(f),
      onDeleted: on ? () => _reset(f) : null,
      deleteButtonTooltipMessage: l.clear,
    );
  }

  @override
  Widget build(BuildContext context) {
    final chips = [for (final f in _t.filters) _chip(f)];
    if (_t.search) {
      return SearchFilterBar(
        hint: AppLocalizations.of(context).search,
        initial: widget.query.q,
        onSearch: (q) => _t.list.setQuery(
          ListQuery(
            q: q,
            filters: _f,
            sort: q.trim().isEmpty ? _t.list.initialQuery.sort : 'relevance',
            limit: widget.query.limit,
          ),
        ),
        filters: chips,
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.sm, Tokens.md, Tokens.sm),
      child: Row(spacing: Tokens.sm, children: chips),
    );
  }
}

class _Choices extends StatefulWidget {
  const _Choices({required this.filter, required this.selected});
  final ListFilter filter;
  final String selected;

  @override
  State<_Choices> createState() => _ChoicesState();
}

class _ChoicesState extends State<_Choices> {
  late final Future<FieldOptions> _options =
      widget.filter.options != null ? Future.value(widget.filter.options) : widget.filter.load!();
  var _q = '';

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
          child: FutureBuilder<FieldOptions>(
            future: _options,
            builder: (c, s) {
              if (s.hasError) return Padding(padding: const EdgeInsets.all(Tokens.lg), child: Text(l.couldNotLoad));
              if (!s.hasData) {
                return const Padding(padding: EdgeInsets.all(Tokens.lg), child: LinearProgressIndicator());
              }
              final all = s.data!;
              final shown = [for (final o in all) if (o.$2.toLowerCase().contains(_q.toLowerCase())) o];
              return ListView(
                shrinkWrap: true,
                children: [
                  ListTile(title: Text(widget.filter.label, style: Theme.of(c).textTheme.titleMedium)),
                  if (all.length > 12)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Tokens.md),
                      child: TextField(
                        key: const Key('filter-search'),
                        decoration: InputDecoration(hintText: l.search, prefixIcon: const Icon(Icons.search)),
                        onChanged: (v) => setState(() => _q = v.trim()),
                      ),
                    ),
                  if (shown.isEmpty) ListTile(title: Text(l.noMatches)),
                  for (final o in shown)
                    ListTile(
                      key: Key('filter-opt-${o.$1}'),
                      title: Text(o.$2),
                      selected: o.$1 == widget.selected,
                      trailing: o.$1 == widget.selected ? const Icon(Icons.check) : null,
                      onTap: () => Navigator.of(c).pop(o),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Dates extends StatelessWidget {
  const _Dates({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(title: Text(label, style: Theme.of(context).textTheme.titleMedium)),
          for (final (id, text, from, to) in [
            ('today', l.today, today, today),
            ('month', l.thisMonth, DateTime(n.year, n.month), DateTime(n.year, n.month + 1, 0)),
            ('last-month', l.lastMonth, DateTime(n.year, n.month - 1), DateTime(n.year, n.month, 0)),
            ('year', l.thisYear, DateTime(n.year), DateTime(n.year, 12, 31)),
          ])
            ListTile(
              key: Key('filter-date-$id'),
              title: Text(text),
              onTap: () => Navigator.of(context).pop(DateTimeRange(start: from, end: to)),
            ),
          ListTile(
            key: const Key('filter-date-pick'),
            title: Text(l.pickDates),
            leading: const Icon(Icons.date_range_outlined),
            onTap: () async {
              final r = await showDateRangePicker(
                context: context,
                firstDate: DateTime(2000),
                lastDate: DateTime(n.year + 5),
              );
              if (r != null && context.mounted) Navigator.of(context).pop(r);
            },
          ),
        ],
      ),
    );
  }
}

class _Places extends StatefulWidget {
  const _Places({required this.label});
  final String label;

  @override
  State<_Places> createState() => _PlacesState();
}

class _PlacesState extends State<_Places> {
  var _v = const PlaceValue();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Tokens.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.label, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: Tokens.md),
            PlacePicker(value: _v, keyPrefix: 'filter', preselect: false, onChanged: (v) => setState(() => _v = v)),
            const SizedBox(height: Tokens.sm),
            FilledButton(
              key: const Key('filter-place-show'),
              onPressed: _v.level == null || _v.label.isEmpty ? null : () => Navigator.of(context).pop(_v),
              child: Text(l.show),
            ),
          ],
        ),
      ),
    );
  }
}
