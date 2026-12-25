import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/network/api_exception.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../../shared/widgets/record_form.dart';
import 'admin_ref.dart';

const _base = '/v1/admin/sensor-models';

final _modelsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.read(entityApiProvider).get(_base);
  return (r['items'] as List? ?? const []).cast<Map<String, dynamic>>();
});

/// Words, not numbers: `payload_hex = 01` must stay text.
const _textKeys = {'key', 'kind', 'unit', 'label', 'payload_hex', 'state_key'};

/// `key = moisture; unit = %; bytes = 2` ↔ one metric or command of a model's spec.
String specLine(Map<String, dynamic> m) => [for (final e in m.entries) '${e.key} = ${e.value}'].join('; ');

Map<String, dynamic> parseSpecLine(String line) => {
  for (final part in line.split(';'))
    if (part.contains('='))
      part.substring(0, part.indexOf('=')).trim(): () {
        final k = part.substring(0, part.indexOf('=')).trim();
        final v = part.substring(part.indexOf('=') + 1).trim();
        if (_textKeys.contains(k)) return v;
        return switch (v) {
          'true' => true,
          'false' => false,
          _ => num.tryParse(v) ?? v,
        };
      }(),
};

/// Sensor models farms can register devices of: list, add, edit, switch off, delete (one no device ever used).
class SensorModelsTab extends ConsumerWidget {
  const SensorModelsTab({super.key});

  Future<void> _edit(BuildContext context, WidgetRef ref, Map<String, dynamic>? m) async {
    final api = ref.read(entityApiProvider);
    List<String> lines(String k) => [
      for (final x in (m?[k] as List? ?? const [])) specLine((x as Map).cast<String, dynamic>()),
    ];
    final body = await showRecordForm(
      context,
      title: m == null ? 'Add sensor model' : 'Edit ${m['code']}',
      keyPrefix: 'model',
      creating: m == null,
      initial: m == null ? {'transport': 'lorawan', 'decoder': 'fixed'} : {...m, 'metrics': lines('metrics'), 'commands': lines('commands')},
      fields: [
        const FieldSpec('code', 'Code (lowercase, never changes)', FieldKind.text, required: true, createOnly: true),
        const FieldSpec('vendor', 'Vendor', FieldKind.text, required: true),
        const FieldSpec('model', 'Model', FieldKind.text, required: true),
        FieldSpec(
          'transport',
          'Transport',
          FieldKind.choice,
          required: true,
          options: [for (final t in const ['lorawan', 'http', 'modbus-gw', 'vendor-api']) (t, t)],
        ),
        FieldSpec(
          'decoder',
          'Decoder',
          FieldKind.choice,
          required: true,
          load: () async => [
            for (final d in (await api.get('$_base/decoders'))['items'] as List? ?? const []) ('$d', '$d'),
          ],
        ),
        const FieldSpec(
          'metrics',
          'Metrics',
          FieldKind.lines,
          required: true,
          helper: 'One per line, in payload order: key = level; kind = water_level; unit = %; bytes = 2; scale = 0.1; min = 0; max = 100',
        ),
        const FieldSpec(
          'commands',
          'Commands (pumps, valves)',
          FieldKind.lines,
          helper: 'One per line: key = stop; label = Stop; fport = 10; payload_hex = 00; safe = true; state = 0; state_key = state',
        ),
        const FieldSpec('battery_life_months', 'Battery life (months)', FieldKind.integer, min: 1, max: 600),
        const FieldSpec('notes', 'Notes', FieldKind.multiline),
        if (m != null) const FieldSpec('active', 'Active (farms can add it)', FieldKind.toggle),
      ],
    );
    if (body == null || body.isEmpty || !context.mounted) return;
    final b = {
      ...body,
      for (final k in const ['metrics', 'commands'])
        if (body[k] is List) k: [for (final s in (body[k] as List).cast<String>()) parseSpecLine(s)],
    };
    try {
      if (m == null) {
        await api.post(_base, b);
      } else {
        await api.patch('$_base/${m['id']}', m['version'] as int, b);
      }
    } catch (e) {
      final x = ApiException.from(e);
      // the server names the wrong metric: "metrics.0.kind: invalid"
      final where = [for (final f in x.fields.entries) '${f.key}: ${f.value}'].join(', ');
      if (context.mounted) showError(context, where.isEmpty ? x.message : '${x.message} ($where)');
    }
    ref.invalidate(_modelsProvider);
  }

  Future<void> _active(BuildContext context, WidgetRef ref, Map<String, dynamic> m, bool on) async {
    try {
      await ref.read(entityApiProvider).patch('$_base/${m['id']}', m['version'] as int, {'active': on});
    } catch (e) {
      if (context.mounted) showError(context, ApiException.from(e).message);
    }
    ref.invalidate(_modelsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    floatingActionButton: FloatingActionButton.extended(
      heroTag: null,
      key: const Key('model-add'),
      onPressed: () => _edit(context, ref, null),
      icon: const Icon(Icons.add),
      label: const Text('Add model'),
    ),
    body: ref
        .watch(_modelsProvider)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text(ApiException.from(e).message)),
          data: (ms) => ListView(
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              for (final m in ms)
                ListTile(
                  key: Key('model-${m['code']}'),
                  title: Text('${m['vendor']} · ${m['model']}'),
                  subtitle: Text(
                    '${m['code']} · ${m['transport']} · ${(m['metrics'] as List? ?? const []).length} metrics'
                    ' · ${m['devices'] ?? 0} devices${m['active'] == false ? ' · inactive' : ''}',
                  ),
                  trailing: AdminMenu(
                    key: Key('model-menu-${m['code']}'),
                    onEdit: () => _edit(context, ref, m),
                    onDelete: m['built_in'] == true
                        ? null
                        : () async {
                            final gone = await adminDelete(
                              context,
                              what: '${m['model']}',
                              run: () => ref.read(entityApiProvider).delete('$_base/${m['id']}'),
                              instead: [
                                if (m['active'] != false) ('Deactivate', () => _active(context, ref, m, false)),
                              ],
                            );
                            if (gone) ref.invalidate(_modelsProvider);
                          },
                  ),
                  onTap: () => _edit(context, ref, m),
                ),
            ],
          ),
        ),
  );
}
