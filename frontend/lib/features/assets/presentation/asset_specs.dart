import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/access/org_access.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/place_picker.dart';
import '../../../shared/widgets/record_form.dart';

/// Field specs for machines, plans, breakdowns, meters, irrigation, lab tests, devices, interlocks and ingest keys
/// (backend internal/assets, internal/sensors) for [showRecordForm].
class AssetSpecs {
  AssetSpecs(this.ref, this.l, this.lang);
  final WidgetRef ref;
  final AppLocalizations l;
  final String lang;

  EntityApi get _api => ref.read(entityApiProvider);
  bool get _money => ref.read(seeMoneyProvider);

  FieldSpec get _notes => FieldSpec('notes', l.notesLabel, FieldKind.multiline);

  static const assetStatuses = ['active', 'in_repair', 'idle', 'sold', 'scrapped'];
  static const meterKinds = [
    'electricity', 'water_flow', 'water_level', 'fuel', 'rain', 'soil_moisture', 'soil_temp', 'air_temp', //
    'humidity', 'solar', 'grid_export', 'cold_store', 'machine_hours', 'other',
  ];
  static const cumulativeKinds = {'electricity', 'water_flow', 'fuel', 'solar', 'grid_export', 'machine_hours'};

  String statusLabel(String s) => switch (s) {
    'in_repair' => l.inRepair,
    'idle' => l.assetIdle,
    'sold' => l.assetSold,
    'scrapped' => l.assetScrapped,
    _ => l.assetActive,
  };

  String meterKindLabel(String k) => switch (k) {
    'electricity' => l.mkElectricity,
    'water_flow' => l.mkWaterFlow,
    'water_level' => l.mkWaterLevel,
    'fuel' => l.mkFuel,
    'rain' => l.mkRain,
    'soil_moisture' => l.mkSoilMoisture,
    'soil_temp' => l.mkSoilTemp,
    'air_temp' => l.mkAirTemp,
    'humidity' => l.mkHumidity,
    'solar' => l.mkSolar,
    'grid_export' => l.mkGridExport,
    'cold_store' => l.mkColdStore,
    'machine_hours' => l.mkMachineHours,
    _ => l.mkOther,
  };

  List<FieldSpec> asset() => [
    FieldSpec('name', l.name, FieldKind.text, required: true),
    FieldSpec('type', l.machineType, FieldKind.choice, required: true, load: () => _api.lookups('asset_type', lang)),
    FieldSpec('status', l.statusLabel, FieldKind.choice, options: [for (final s in assetStatuses) (s, statusLabel(s))]),
    FieldSpec('place', l.placeLabel, FieldKind.place, helper: l.machinePlaceHelp),
    FieldSpec('code', l.assetCode, FieldKind.text),
    FieldSpec('serial', l.serialNo, FieldKind.text),
    FieldSpec('registration_no', l.registrationNo, FieldKind.text),
    FieldSpec('hour_meter', l.hourMeter, FieldKind.number, min: 0),
    FieldSpec('operator_id', l.operator, FieldKind.ref, load: _api.members),
    FieldSpec('purchase_on', l.purchasedOn, FieldKind.date),
    if (_money) FieldSpec('cost', l.costLabel, FieldKind.number, min: 0),
    if (_money) FieldSpec('hourly_rate', l.hourlyRate, FieldKind.number, min: 0),
    FieldSpec('useful_life_y', l.usefulLife, FieldKind.number, min: 0.1, helper: l.usefulLifeHelp),
    FieldSpec('warranty_until', l.warrantyUntil, FieldKind.date),
    FieldSpec('insurance_until', l.insuranceUntil, FieldKind.date),
    _notes,
  ];

  List<FieldSpec> plan() => [
    FieldSpec('name', l.name, FieldKind.text, required: true),
    FieldSpec('every_hours', l.everyHours, FieldKind.number, min: 0.1, helper: l.everyHelp),
    FieldSpec('every_days', l.everyDays, FieldKind.integer, min: 1),
    FieldSpec('lead_hours', l.leadHours, FieldKind.number, min: 0),
    FieldSpec('lead_days', l.leadDays, FieldKind.integer, min: 0),
    FieldSpec('checklist', l.checklist, FieldKind.lines),
    FieldSpec('assignee_id', l.assignee, FieldKind.ref, load: _api.members),
    FieldSpec('active', l.activeLabel, FieldKind.toggle),
    _notes,
  ];

  List<FieldSpec> breakdown() => [
    FieldSpec('description', l.description, FieldKind.multiline),
    FieldSpec('date', l.date, FieldKind.date),
    FieldSpec('severity', l.severity, FieldKind.choice, options: [
      ('minor', l.bdMinor),
      ('normal', l.bdNormal),
      ('stopped', l.machineStopped),
    ]),
    FieldSpec('status', l.statusLabel, FieldKind.choice, options: [('open', l.openLabel), ('fixed', l.fixedLabel)]),
    FieldSpec('fixed_on', l.fixedOn, FieldKind.date),
    if (_money) FieldSpec('repair_cost', l.repairCost, FieldKind.number, min: 0),
    FieldSpec('downtime_hours', l.downtimeHours, FieldKind.number, min: 0),
    _notes,
  ];

  /// Where a meter or sensor is: fitted on a machine, well or building (it then has that one's place), or in a block,
  /// field or plot. The form's `target_id` is `asset|id` or `feature|id`; see [toForm] and [toTarget].
  List<FieldSpec> placement([Map<String, dynamic>? row]) => [
    FieldSpec(
      'target_id',
      l.fittedOn,
      FieldKind.ref,
      helper: l.fittedOnHelp,
      load: () async {
        Future<FieldOptions> of(String path, String type) async {
          try {
            return [for (final x in await _api.rows(path)) ('$type|${x['id']}', '${x['name'] ?? ''}')];
          } catch (_) {
            return const []; // e.g. a role without machines
          }
        }

        final all = [...await of('/v1/assets?sort=name', 'asset'), ...await of('/v1/features?sort=name', 'feature')];
        final cur = row == null ? null : toForm(row)['target_id'] as String?;
        return [
          if (cur != null && !all.any((o) => o.$1 == cur)) (cur, '${row!['target_name'] ?? ''}'), // an animal, a trip
          ...all,
        ];
      },
    ),
    FieldSpec('place', l.placeLabel, FieldKind.place, required: true, showIf: (v) => v['target_id'] == null),
  ];

  static const _places = {'block', 'field', 'plot'};

  /// A meter/sensor row as [placement] edits it.
  static Map<String, dynamic> toForm(Map<String, dynamic> row) {
    final type = row['target_type'];
    return {...row, 'target_id': type == null || _places.contains(type) ? null : '$type|${row['target_id']}'};
  }

  /// The form's place as the API's target_type + target_id (+ farm_id). [row] = the row being edited.
  static Map<String, dynamic> toTarget(Map<String, dynamic> body, [Map<String, dynamic>? row]) {
    final out = {...body}..removeWhere((k, _) => const {'target_id', 'farm_id', 'block_id', 'field_id', 'plot_id'}.contains(k));
    final on = body['target_id'] as String?;
    if (on != null) {
      return {...out, 'target_type': on.split('|').first, 'target_id': on.split('|').last};
    }
    if (!body.containsKey('target_id') && !body.containsKey('farm_id')) return out; // the place was not touched
    final p = PlaceValue.fromJson(body.containsKey('farm_id') ? body : (row ?? const {}));
    final level = p.level;
    final exact = level != null && level != PlaceLevel.farm;
    return {
      ...out,
      'farm_id': ?p.farm,
      'target_type': exact ? level.name : '',
      if (exact) 'target_id': p[level],
    };
  }

  List<FieldSpec> meter([Map<String, dynamic>? row]) => [
    FieldSpec('name', l.name, FieldKind.text, required: true),
    FieldSpec('kind', l.meterKind, FieldKind.choice, required: true, createOnly: true, options: [
      for (final k in meterKinds) (k, meterKindLabel(k)),
    ]),
    FieldSpec('unit', l.unit, FieldKind.text, required: true, helper: l.meterUnitHelp),
    // M13-B6: a solar / export meter on the plant feeds its savings (machine page)
    ...placement(row),
    FieldSpec('alert_min', l.alertMin, FieldKind.number, min: -1e12),
    FieldSpec('alert_max', l.alertMax, FieldKind.number, min: -1e12),
    _notes,
  ];

  List<FieldSpec> irrigation() => [
    FieldSpec('place', l.placeLabel, FieldKind.place, required: true, helper: l.irrigationPlotHelp),
    FieldSpec('qty', l.waterQty, FieldKind.number, required: true, min: 0),
    FieldSpec('unit', l.unit, FieldKind.choice, required: true, options: const [('l', 'l'), ('kl', 'kl'), ('m3', 'm³')]),
    FieldSpec('hours', l.pumpHours, FieldKind.number, min: 0),
    FieldSpec(
      'feature_id',
      l.waterSource,
      FieldKind.ref,
      load: () => _api.options('/v1/water-sources', (x) => x['name'] as String? ?? ''),
    ),
    FieldSpec(
      'meter_id',
      l.meter,
      FieldKind.ref,
      load: () => _api.options('/v1/meters', (x) => x['name'] as String? ?? ''),
    ),
    _notes,
  ];

  List<FieldSpec> labTest() => [
    FieldSpec('kind', l.testKind, FieldKind.choice, required: true, createOnly: true, options: [
      ('soil', l.soilTest),
      ('water', l.waterTest),
    ]),
    // soil: a field or one plot of it; water: the well, tank… (sent as target_type + target_id)
    FieldSpec(
      'place',
      l.placeLabel,
      FieldKind.place,
      required: true,
      level: PlaceLevel.field,
      createOnly: true,
      showIf: (v) => v['kind'] == 'soil',
    ),
    FieldSpec(
      'source_id',
      l.waterSource,
      FieldKind.ref,
      required: true,
      createOnly: true,
      showIf: (v) => v['kind'] == 'water',
      load: () => _api.options('/v1/water-sources', (x) => x['name'] as String? ?? ''),
    ),
    FieldSpec('date', l.date, FieldKind.date, required: true),
    FieldSpec('depth_cm', l.depthCm, FieldKind.number, min: 0),
    FieldSpec('recommendations', l.recommendations, FieldKind.multiline),
    FieldSpec('next_due', l.nextDue, FieldKind.date),
    _notes,
  ];

  /// [transport] of the device's model: vendor-api devices pick their vendor cloud, LoRaWAN ones may pin the
  /// network server key their commands go through (default: the newest one with downlink settings).
  List<FieldSpec> device([String? transport, Map<String, dynamic>? row]) => [
    FieldSpec('name', l.name, FieldKind.text, required: true),
    ...placement(row),
    if (transport == 'vendor-api')
      FieldSpec('connection_id', l.vendorConnection, FieldKind.ref,
          load: () => _api.options('/v1/vendor-connections', (x) => x['name'] as String? ?? '')),
    if (transport == 'lorawan' || transport == 'modbus-gw')
      FieldSpec('downlink_key_id', l.downlinkKey, FieldKind.ref, helper: l.downlinkKeyHelp, load: () async {
        final r = await _api.get('/v1/ingest-keys');
        return [
          for (final k in (r['items'] as List? ?? const []).cast<Map<String, dynamic>>())
            if (k['network'] != null) (k['id'] as String, k['name'] as String? ?? ''),
        ];
      }),
    _notes,
  ];

  List<FieldSpec> interlock(String deviceId) => [
    FieldSpec('name', l.name, FieldKind.text, required: true),
    FieldSpec('kind', l.interlockKind, FieldKind.choice, required: true, options: [
      ('block', l.interlockBlock),
      ('stop', l.interlockStop),
    ]),
    FieldSpec(
      'meter_id',
      l.meter,
      FieldKind.ref,
      required: true,
      load: () => _api.options('/v1/meters', (x) => x['name'] as String? ?? ''),
    ),
    FieldSpec('op', l.whenValue, FieldKind.choice, required: true, options: [('below', l.isBelow), ('above', l.isAbove)]),
    FieldSpec('value', l.valueLabel, FieldKind.number, required: true, min: -1e12),
    FieldSpec('max_age_minutes', l.maxAgeMinutes, FieldKind.integer, min: 1, max: 10080, helper: l.maxAgeHelp),
    FieldSpec('active', l.activeLabel, FieldKind.toggle),
  ];

  List<FieldSpec> ingestKey() => [
    FieldSpec('name', l.name, FieldKind.text, required: true),
    FieldSpec('network', l.network, FieldKind.choice, options: const [('chirpstack', 'ChirpStack'), ('ttn', 'The Things Network')]),
    FieldSpec('downlink_url', l.downlinkUrl, FieldKind.text, helper: l.downlinkHelp),
    FieldSpec('downlink_app', l.downlinkApp, FieldKind.text),
    FieldSpec('downlink_token', l.downlinkToken, FieldKind.text, helper: l.downlinkTokenHelp),
  ];
}
