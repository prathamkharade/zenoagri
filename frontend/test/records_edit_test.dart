// An incident is deleted from its page; a waste record opens for editing and can be deleted.
import 'dart:io';

import 'package:app/core/access/org_access.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/features/records/data/records_repository.dart';
import 'package:app/features/records/presentation/incident_page.dart';
import 'package:app/features/records/presentation/records_page.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:app/shared/data/entity_api.dart';
import 'package:app/shared/widgets/record_form.dart' show FieldOptions;
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Api extends EntityApi {
  _Api() : super(Dio());
  final calls = <String>[];
  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, dynamic>? q]) async => path.startsWith('/v1/incidents/')
      ? {'id': 'in1', 'kind': 'fire', 'date': '2026-12-01', 'version': 1}
      : {'items': <Map<String, dynamic>>[]};
  @override
  Future<FieldOptions> lookups(String list, String lang) async => const [('l1', 'Plastic'), ('l2', 'Recycled')];
  @override
  Future<List<Map<String, dynamic>>> rows(String path) async => const [];
  @override
  Future<void> delete(String path) async => calls.add('DELETE $path');
  @override
  Future<Map<String, dynamic>> patch(String path, int version, Map<String, dynamic> body) async {
    calls.add('PATCH $path $version $body');
    return const {};
  }
}

class _Records extends RecordsRepository {
  _Records() : super(Dio(), Outbox(Dio()));
  @override
  Future<PageData<RecordRow>> list(String path, ListQuery q, String? cursor) async => PageData([
    if (path == '/v1/waste-records')
      RecordRow({'id': 'w1', 'stream': 'l1', 'method': 'l2', 'qty': 5, 'unit': 'kg', 'date': '2026-12-01', 'version': 3}),
  ]);
}

class _Access extends OrgAccessController {
  @override
  Future<OrgAccess> build() async =>
      const OrgAccess(codes: {'risks.view', 'risks.edit', 'risks.delete', 'waste.view', 'waste.edit', 'waste.delete'});
}

void main() {
  setUpAll(() async => LocalCache.initAt(Directory.systemTemp.createTempSync('recedit').path));

  Future<_Api> pump(WidgetTester t, Widget page) async {
    final api = _Api();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          entityApiProvider.overrideWithValue(api),
          recordsRepositoryProvider.overrideWithValue(_Records()),
          orgAccessProvider.overrideWith(_Access.new),
          incidentProvider.overrideWith((ref, id) async => {'id': id, 'kind': 'fire', 'date': '2026-12-01', 'version': 1}),
          incidentDamageProvider.overrideWith((ref, id) async => {'items': <Map<String, dynamic>>[]}),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: page,
        ),
      ),
    );
    await t.pumpAndSettle();
    return api;
  }

  testWidgets('incident: delete after confirming', (t) async {
    final api = await pump(t, const IncidentPage(incidentId: 'in1'));
    await t.tap(find.byKey(const Key('incident-delete')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('confirm-ok')));
    await t.pumpAndSettle();
    expect(api.calls, ['DELETE /v1/incidents/in1']);
  });

  testWidgets('waste: edit the quantity, then delete', (t) async {
    final api = await pump(t, const RecordsPage());
    await t.tap(find.widgetWithText(Tab, 'Waste'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('waste-w1')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('waste-form-qty')), '7');
    await t.tap(find.byKey(const Key('waste-form-save')));
    await t.pumpAndSettle();
    expect(api.calls, ['PATCH /v1/waste-records/w1 3 {qty: 7}']);
    await t.tap(find.byKey(const Key('waste-w1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('waste-form-delete')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('waste-form-delete-yes')));
    await t.pumpAndSettle();
    expect(api.calls.last, 'DELETE /v1/waste-records/w1');
  });
}
