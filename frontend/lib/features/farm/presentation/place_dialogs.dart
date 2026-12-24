import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/format/area_units.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../data/farm_repository.dart';

/// Name, code and area (feature: name and type; farm: name, area, village) of a place: create, or edit [node].
/// Pops the API body (edit: only what may have changed).
class PlaceDialog extends StatefulWidget {
  const PlaceDialog({super.key, required this.kind, required this.repo, required this.unit, this.node});
  final AreaUnit unit;
  final String kind; // farms | blocks | fields | plots | features
  final FarmRepository repo;
  final Node? node;
  @override
  State<PlaceDialog> createState() => _PlaceDialogState();
}

class _PlaceDialogState extends State<PlaceDialog> {
  late final _name = TextEditingController(text: widget.node?.name);
  late final _code = TextEditingController(text: widget.node?.code);
  late final _place = TextEditingController(text: widget.node?.json['place_text'] as String?);
  late final String _areaWas = _areaText(widget.node?.areaM2);
  late final _area = TextEditingController(text: _areaWas);
  List<Map<String, dynamic>> _types = const [];
  late String? _type = widget.node?.type;
  bool _nameMissing = false, _typeMissing = false, _areaBad = false;

  String _areaText(double? m2) => m2 == null
      ? ''
      : widget.unit.fromM2(m2).toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');

  @override
  void initState() {
    super.initState();
    if (widget.kind == 'features') {
      widget.repo.lookups('feature_type').then((v) => mounted ? setState(() => _types = v) : null, onError: (_) {});
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _code, _place, _area]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim(), area = _area.text.trim();
    final v = double.tryParse(area);
    setState(() {
      _nameMissing = name.isEmpty;
      _typeMissing = widget.kind == 'features' && _type == null;
      _areaBad = area.isNotEmpty && (v == null || v <= 0);
    });
    if (_nameMissing || _typeMissing || _areaBad) return;
    final edit = widget.node != null;
    final code = _code.text.trim();
    Navigator.pop(context, <String, dynamic>{
      'name': name,
      if (widget.kind == 'features')
        'type': _type
      else ...{
        if (widget.kind != 'farms' && (edit || code.isNotEmpty)) 'code': code,
        if (area != _areaWas) widget.kind == 'farms' ? 'total_area_m2' : 'area_m2': v == null ? null : widget.unit.toM2(v),
        if (widget.kind == 'farms') 'place_text': _place.text.trim(),
      },
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    return AlertDialog(
      title: Text(
        widget.node != null
            ? l.editDetails
            : switch (widget.kind) {
                'features' => l.addFeature,
                'plots' => l.addPlot,
                'fields' => l.addField,
                _ => l.addBlock,
              },
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('node-name'),
              controller: _name,
              maxLength: 120,
              decoration: InputDecoration(labelText: l.name, counterText: '', errorText: _nameMissing ? l.required : null),
              autofocus: true,
            ),
            if (widget.kind == 'features')
              DropdownButtonFormField<String>(
                isExpanded: true,
                key: Key('node-type${_types.isEmpty ? '-loading' : ''}'),
                initialValue: _types.any((t) => t['id'] == _type) ? _type : null,
                decoration: InputDecoration(labelText: l.featureType, errorText: _typeMissing ? l.required : null),
                items: [
                  for (final t in _types)
                    DropdownMenuItem(
                      value: t['id'] as String,
                      child: Text(
                        ((t['labels'] as Map?)?[lang] ?? (t['labels'] as Map?)?['en'] ?? t['code']).toString(),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => setState(() => _type = v),
              )
            else ...[
              if (widget.kind != 'farms')
                TextField(
                  key: const Key('node-code'),
                  controller: _code,
                  maxLength: 20,
                  decoration: InputDecoration(labelText: l.code, counterText: ''),
                ),
              TextField(
                key: const Key('node-area'),
                controller: _area,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: l.areaIn(widget.unit.label(lang)),
                  errorText: _areaBad ? l.invalidNumber : null,
                ),
              ),
              if (widget.kind == 'farms')
                TextField(
                  controller: _place,
                  decoration: InputDecoration(labelText: l.villageOrCity, helperText: l.villageHelp, helperMaxLines: 3),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(key: const Key('node-save'), onPressed: _save, child: Text(l.save)),
      ],
    );
  }
}

/// Edit dialog + save. Returns the new row, or null when cancelled or refused (the reason is shown).
Future<Node?> editPlace(BuildContext context, WidgetRef ref, String kind, Node node) async {
  final repo = ref.read(farmRepositoryProvider);
  final body = await showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => PlaceDialog(kind: kind, repo: repo, unit: ref.read(orgAreaUnitProvider), node: node),
  );
  if (body == null) return null;
  try {
    return await repo.update(kind, node.id, {...body, 'version': node.version});
  } catch (e) {
    if (context.mounted) showError(context, ApiException.from(e).message);
    return null;
  }
}

/// Asks, deletes and offers Undo. [inside] = number of places that go with it (null = not known).
/// [onRestored] runs after Undo, also when the page that deleted is gone. True when deleted.
Future<bool> deletePlace(
  BuildContext context,
  WidgetRef ref,
  String kind,
  Node node, {
  int? inside,
  required Future<void> Function() onRestored,
}) async {
  final l = AppLocalizations.of(context);
  final repo = ref.read(farmRepositoryProvider);
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      title: Text(l.deletePlaceQ(node.name)),
      content: SingleChildScrollView(
        child: Text([if (kind != 'features') inside == null ? l.deleteInsideAll : l.deleteInside(inside), l.deleteKeepsRecords].join('\n\n')),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogCtx, false), child: Text(l.cancel)),
        FilledButton(
          key: const Key('place-delete-confirm'),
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
  if (ok != true) return false;
  try {
    await repo.delete(kind, node.id);
  } catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    return false;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 10),
        persist: false,
        content: Text(l.placeDeleted(node.name)),
        action: SnackBarAction(
          label: l.undo,
          onPressed: () => unawaited(() async {
            try {
              await repo.restore(kind, node.id);
              await onRestored();
            } catch (e) {
              messenger.showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
            }
          }()),
        ),
      ),
    );
  return true;
}

/// Bottom sheet of what can be done with a place: pops 'open' | 'edit' | 'shape' | 'delete'.
Future<String?> placeSheet(
  BuildContext context,
  Node node, {
  bool open = false,
  bool edit = false,
  bool shape = false,
  bool delete = false,
}) {
  final l = AppLocalizations.of(context);
  return showModalBottomSheet<String>(
    context: context,
    builder: (sheetCtx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(Tokens.md),
              child: Text(node.name, style: Theme.of(sheetCtx).textTheme.titleMedium),
            ),
            for (final (on, key, icon, label) in [
              (open, 'open', Icons.open_in_new, l.open),
              (edit, 'edit', Icons.edit_outlined, l.editDetails),
              (shape, 'shape', Icons.open_with, l.moveOrReshape),
              (delete, 'delete', Icons.delete_outline, l.delete),
            ])
              if (on)
                ListTile(
                  key: Key('place-$key'),
                  leading: Icon(icon),
                  title: Text(label),
                  onTap: () => Navigator.pop(sheetCtx, key),
                ),
          ],
        ),
      ),
    ),
  );
}
