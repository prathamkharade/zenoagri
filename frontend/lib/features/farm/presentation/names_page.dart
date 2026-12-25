import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/access/org_access.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/adaptive_fab.dart';
import '../../../shared/widgets/confirm.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../../shared/widgets/record_form.dart';

/// Kinds of names a farm can add for itself (server: internal/catalog/schema.go).
const nameKinds = [
  'crop',
  'variety',
  'rootstock',
  'species',
  'breed',
  'pest',
  'disease',
  'weed',
  'pollinator',
  'machine_model',
  'equipment',
];

String nameKindLabel(AppLocalizations l, String k) => switch (k) {
  'crop' => l.crop,
  'variety' => l.variety,
  'rootstock' => l.rootstock,
  'species' => l.species,
  'breed' => l.name_breed,
  'pest' => l.name_pest,
  'disease' => l.name_disease,
  'weed' => l.name_weed,
  'pollinator' => l.name_pollinator,
  'machine_model' => l.name_machineModel,
  _ => l.name_equipment,
};

const _path = '/v1/catalog?own=1';

/// More → Crop and animal names: the names this farm added (others come with the app and are shared by every farm).
/// They show in every list of crops, varieties, pests… of this farm only.
class NamesPage extends ConsumerWidget {
  const NamesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final canEdit = ref.watch(canProvider('catalog.edit'));
    final canDelete = ref.watch(canProvider('catalog.delete'));
    Future<void> reload() => ref.read(entityListProvider(_path).notifier).refresh();
    return Scaffold(
      appBar: AppBar(title: Text(l.mod_catalog)),
      floatingActionButton: ref.watch(canProvider('catalog.create'))
          ? AdaptiveFab(
              key: const Key('names-add'),
              icon: Icons.add,
              label: l.addName,
              onPressed: () async {
                if (await _form(context, ref, null)) await reload();
              },
            )
          : null,
      body: EntityList(
        path: _path,
        search: true,
        filters: [ListFilter('kind', l.typeLabel, options: optionsOf(nameKinds, (k) => nameKindLabel(l, k)))],
        header: Padding(padding: const EdgeInsets.all(16), child: Text(l.namesHelp)),
        empty: EmptyState(icon: Icons.label_outline, title: l.noOwnNames),
        item: (c, r) => ListTile(
          key: Key('name-${r.s('name')}'),
          leading: const Icon(Icons.label_outline),
          title: Text(r.s('name'), overflow: TextOverflow.ellipsis),
          subtitle: Text(nameKindLabel(l, r.s('kind'))),
          trailing: EditDeleteMenu(
            key: Key('name-menu-${r.s('name')}'),
            onEdit: canEdit
                ? () async {
                    if (await _form(context, ref, r)) await reload();
                  }
                : null,
            onDelete: canDelete
                ? () async {
                    if (await deleteRow(context, ref, '/v1/catalog/${r.id}', title: l.deletePlaceQ(r.s('name')))) {
                      await reload();
                    }
                  }
                : null,
          ),
        ),
      ),
    );
  }

  Future<bool> _form(BuildContext context, WidgetRef ref, ApiRow? r) {
    final l = AppLocalizations.of(context);
    final api = ref.read(entityApiProvider);
    bool isKind(Map<String, dynamic> v, List<String> kinds) => kinds.contains(r?.s('kind') ?? v['kind']);
    Future<FieldOptions> parents(String kind) =>
        api.options('/v1/catalog?filter[kind]=$kind&sort=name', (x) => '${x['name'] ?? ''}');
    // one parent field: a variety belongs to a crop, a breed to a species
    FieldSpec parent(String key, String label, String kind, List<String> of) =>
        FieldSpec(key, label, FieldKind.ref, required: true, showIf: (v) => isKind(v, of), load: () => parents(kind));
    return editEntity(
      context,
      ref,
      base: '/v1/catalog',
      title: r == null ? l.addName : l.editDetails,
      keyPrefix: 'name',
      row: r,
      initial: r == null ? null : {...r.json, 'crop_id': r.json['parent_id'], 'species_id': r.json['parent_id']},
      fields: [
        FieldSpec(
          'kind',
          l.typeLabel,
          FieldKind.choice,
          required: true,
          createOnly: true,
          options: optionsOf(nameKinds, (k) => nameKindLabel(l, k)),
        ),
        FieldSpec('name', l.name_name, FieldKind.text, required: true),
        parent('crop_id', l.crop, 'crop', const ['variety', 'rootstock']),
        parent('species_id', l.species, 'species', const ['breed']),
      ],
      transform: (b) {
        final p = b['crop_id'] ?? b['species_id'];
        return {...b, 'parent_id': ?p}
          ..remove('crop_id')
          ..remove('species_id');
      },
    );
  }
}
