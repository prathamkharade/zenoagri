// Admin panel at every screen size (phones to laptop) with normal and large text: every tab, the farm detail,
// the enrol dialog and the lookups tab with as many lists as the real seed (25+). A layout overflow fails the
// test; key controls must be on screen and tappable. English only (the admin panel is not translated).
import 'dart:io';

import 'package:app/core/network/api_exception.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/features/admin/data/admin_repository.dart';
import 'package:app/features/admin/presentation/admin_page.dart';
import 'package:app/features/admin/presentation/admin_settings.dart';
import 'package:app/features/auth/application/auth_controller.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:app/shared/data/entity_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _SignedInAdmin extends AuthController {
  @override
  AuthState build() => const AuthSignedIn(User(id: 'a1', username: 'root', platformRole: 'super_admin'));
}

const _long = 'Shree Venkateshwara Agro Horticulture Producers';

final _lists = [
  'Activity type',
  'Asset type',
  'Blocked cell reason',
  'Conservation practice',
  'Drainage',
  'Expense category',
  'Feature type',
  'Field status',
  'Grade',
  'Growth stage',
  'Irrigation method',
  'Item category',
  'Job',
  'Land ownership',
  'Planting method',
  'Season',
  'Skill',
  'Slope',
  'Soil type',
  'Test parameter',
  'Document type',
  'Absence reason',
  'Waste stream',
  'Waste handling',
  'Certification',
];

class _Models extends EntityApi {
  _Models() : super(Dio());
  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, dynamic>? q]) async => {
    'items': path.endsWith('/decoders')
        ? ['fixed', 'json']
        : [
            {
              'id': 'm1',
              'code': 'soil_probe',
              'vendor': _long,
              'model': 'Soil moisture + temperature + EC, 2 depths',
              'transport': 'lorawan',
              'decoder': 'fixed',
              'version': 1,
              'active': true,
              'devices': 1234,
              'metrics': [
                {'key': 'moisture_15', 'kind': 'soil_moisture', 'unit': '%', 'bytes': 2, 'scale': 0.1, 'min': 0, 'max': 100},
              ],
            },
          ],
  };
}

class _Repo extends AdminRepository {
  _Repo() : super(Dio());
  @override
  Future<Map<String, dynamic>> demoStatus() async => {'enabled': true, 'code': 'demo', 'built_at': '2026-12-08T21:30:00Z'};
  @override
  Future<Map<String, dynamic>> legal() async => {
    'values': {'operator_name': '$_long Private Limited', 'prices_terms': '$_long. ' * 6},
    'version': 2,
    'missing': ['x', 'y'],
    'fields': [
      for (final k in [
        'operator_name',
        'operator_address',
        'privacy_email',
        'grievance_name',
        'prices_terms',
        'liability_cap',
        'jurisdiction_city',
      ])
        {'key': k, 'max': 2000, 'pages': 'both'},
    ],
  };
  @override
  Future<PageData<AdminOrg>> orgs(ListQuery q, String? cursor) async => const PageData([
    AdminOrg({
      'id': 'o1',
      'code': 'venkateshwaraagro',
      'name': _long,
      'status': 'active',
      'plan_id': 'p1',
      'members': 23,
      'version': 1,
      'plan_expires_at': '2027-03-31T00:00:00Z',
    }),
  ]);
  @override
  Future<List<Plan>> plans() async => const [
    Plan({
      'id': 'p1',
      'code': 'standard',
      'name': 'Standard (100 acres, 25 members)',
      'max_members': 25,
      'max_plants': 100000,
      'max_area_m2': 404685.64224,
      'storage_mb': 2000,
      'orgs': 1234,
      'active': true,
      'version': 1,
    }),
  ];
  @override
  Future<List<Map<String, dynamic>>> owners(String orgId) async => [
    {'id': 'u1', 'name': 'Ramachandran Subramanian', 'username': 'venkateshwaraagro.ramachandran'},
  ];
  @override
  Future<List<Map<String, dynamic>>> states() async => [
    for (final n in ['Maharashtra', 'Karnataka', 'Andaman and Nicobar Islands']) {'id': 'id-$n', 'name': n},
  ];
  @override
  Future<PageData<CatalogItem>> catalog(ListQuery q, String? cursor) async => const PageData([
    CatalogItem({
      'id': 'c1',
      'kind': 'machine_model',
      'name': 'Mahindra 575 DI XP Plus tractor',
      'brand': 'Mahindra',
      'status': 'approved',
      'version': 1,
    }),
  ]);
  @override
  Future<void> deleteItem(String id) async =>
      throw ApiException('in_use', 'Still used by 1234 machines, 56 values merged into it. Merge it into another name instead.');
  @override
  Future<List<Map<String, dynamic>>> lookupLists() async => [
    for (final n in _lists)
      {
        'key': n.toLowerCase().replaceAll(' ', '_'),
        'names': {'en': n},
        'version': 1,
      },
  ];
  @override
  Future<List<LookupValue>> lookupValues(String key) async => [
    for (var i = 0; i < 12; i++)
      LookupValue({
        'id': 'v$i',
        'code': 'value_$i',
        'labels': {'en': 'Value $i of $key with a long label', 'hi': 'मान $i'},
        'active': true,
      }),
  ];
}

const _sizes = {
  'phone 320×568': Size(320, 568),
  'phone 360×800': Size(360, 800),
  'phone 412×915': Size(412, 915),
  'phone landscape 800×360': Size(800, 360),
  'tablet 800×1280': Size(800, 1280),
  'small phone landscape 568×320': Size(568, 320),
  'tablet landscape 1280×800': Size(1280, 800),
  'laptop 1366×768': Size(1366, 768),
  'desktop 1920×1080': Size(1920, 1080),
};

Future<void> _pump(WidgetTester t, Size size, double scale) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(_SignedInAdmin.new),
        adminRepositoryProvider.overrideWithValue(_Repo()),
        entityApiProvider.overrideWithValue(_Models()),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const AdminPage(),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _tab(WidgetTester t, String name) async {
  final tab = find.widgetWithText(Tab, name);
  await t.ensureVisible(tab);
  await t.pumpAndSettle();
  await t.tap(tab);
  await t.pumpAndSettle();
}

void _onScreen(Finder f, String reason) => expect(f.hitTestable(), findsOneWidget, reason: reason);

void main() {
  final cases = <String, Future<void> Function(WidgetTester)>{
    'Farms': (t) async {
      _onScreen(find.text('Enrol farm'), 'enrol button');
      expect(find.textContaining(_long), findsOneWidget);
    },
    'Farm detail': (t) async {
      await t.tap(find.textContaining(_long));
      await t.pumpAndSettle();
      expect(find.text(_long), findsWidgets);
    },
    'Enrol dialog': (t) async {
      await t.tap(find.text('Enrol farm'));
      await t.pumpAndSettle();
      for (final label in ['Farm code (username prefix)', 'Farm name', 'Owner name', 'Owner login (after the dot)']) {
        final f = find.widgetWithText(TextField, label);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        _onScreen(f, label);
      }
      final enrol = find.widgetWithText(FilledButton, 'Enrol');
      await t.ensureVisible(enrol);
      await t.pumpAndSettle();
      _onScreen(enrol, 'Enrol button');
    },
    'Catalogue': (t) async {
      await _tab(t, 'Catalogue');
      expect(find.textContaining('Mahindra'), findsOneWidget);
    },
    'Catalogue: merge dialog': (t) async {
      await _tab(t, 'Catalogue');
      await t.ensureVisible(find.byType(PopupMenuButton<String>).first);
      await t.pumpAndSettle();
      expect(find.byType(PopupMenuButton<String>).first.hitTestable(), findsOneWidget, reason: 'row menu reachable');
      await t.tap(find.byType(PopupMenuButton<String>).first);
      await t.pumpAndSettle();
      await t.tap(find.text('Merge into…'));
      await t.pumpAndSettle();
      expect(find.textContaining('Merge "Mahindra'), findsOneWidget);
    },
    'Lookups (25 lists)': (t) async {
      await _tab(t, 'Lookups');
      _onScreen(find.widgetWithText(TextField, 'Filter lists'), 'filter');
      // the last list is reachable by scrolling the chip row sideways
      await t.scrollUntilVisible(
        find.widgetWithText(ChoiceChip, 'Certification'),
        200,
        scrollable: find.descendant(of: find.byKey(const Key('lookup-lists')), matching: find.byType(Scrollable)),
      );
      await t.tap(find.widgetWithText(ChoiceChip, 'Certification'));
      await t.pumpAndSettle();
      _onScreen(find.byTooltip('Add value'), 'add value button');
      expect(find.textContaining('Value 0 of certification'), findsOneWidget, reason: 'values have room on screen');
    },
    'Lookups: filter + add dialog': (t) async {
      await _tab(t, 'Lookups');
      await t.enterText(find.widgetWithText(TextField, 'Filter lists'), 'soil');
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ChoiceChip, 'Soil type'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Add value'));
      await t.pumpAndSettle();
      for (final label in ['Code (never changes)', 'English label']) {
        final f = find.widgetWithText(TextField, label);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        _onScreen(f, label);
      }
    },
    'Legal pages': (t) async {
      await _tab(t, 'Legal pages');
      _onScreen(find.byKey(const Key('legal-status')), 'what is still blank');
      _onScreen(find.byKey(const Key('legal-save')), 'save');
      final last = find.byKey(const Key('legal-jurisdiction_city'));
      for (var i = 0; i < 40 && last.hitTestable().evaluate().isEmpty; i++) {
        // from the page margin: a drag that starts on the long multi-line field scrolls that field instead
        final r = t.getRect(find.byKey(const Key('legal-list')));
        await t.dragFrom(Offset(r.left + 4, r.center.dy), const Offset(0, -100));
        await t.pumpAndSettle();
      }
      _onScreen(find.byKey(const Key('legal-jurisdiction_city')), 'last field reachable');
      _onScreen(find.byKey(const Key('legal-save')), 'save still reachable');
    },
    'Plans': (t) async {
      await _tab(t, 'Plans');
      expect(find.textContaining('Standard (100 acres'), findsOneWidget);
      // above the New plan button
      final menu = find.byKey(const Key('plan-edit-standard'));
      await Scrollable.ensureVisible(t.element(menu));
      await t.pumpAndSettle();
      _onScreen(menu, 'plan menu');
      await t.tap(menu);
      await t.pumpAndSettle();
      _onScreen(find.text('Delete'), 'delete a plan');
    },
    'Sensor models': (t) async {
      await _tab(t, 'Sensor models');
      final menu = find.byKey(const Key('model-menu-soil_probe'));
      await Scrollable.ensureVisible(t.element(menu));
      await t.pumpAndSettle();
      _onScreen(menu, 'model menu');
      await t.tap(menu);
      await t.pumpAndSettle();
      _onScreen(find.text('Delete'), 'delete');
      await t.tap(find.text('Edit'));
      await t.pumpAndSettle();
      _onScreen(find.byKey(const Key('model-save')), 'save');
      final last = find.byKey(const Key('model-active'));
      // moved by its position: a drag that starts on a multi-line field scrolls that field instead
      final list = find.ancestor(of: find.byKey(const Key('model-vendor')), matching: find.byType(Scrollable)).first;
      final pos = t.state<ScrollableState>(list).position;
      while (last.evaluate().isEmpty && pos.pixels < pos.maxScrollExtent) {
        pos.jumpTo((pos.pixels + 100).clamp(0, pos.maxScrollExtent));
        await t.pumpAndSettle();
      }
      await t.ensureVisible(last);
      await t.pumpAndSettle();
      _onScreen(last, 'last field reachable');
    },
    'Farm: delete dialog (M16)': (t) async {
      await t.tap(find.textContaining(_long));
      await t.pumpAndSettle();
      final del = find.byKey(const Key('farm-delete'));
      await t.ensureVisible(del);
      await t.pumpAndSettle();
      await t.tap(del);
      await t.pumpAndSettle();
      for (final k in ['farm-delete-code', 'farm-delete-ok']) {
        await t.ensureVisible(find.byKey(Key(k)));
        await t.pumpAndSettle();
        _onScreen(find.byKey(Key(k)), k);
      }
    },
    'Catalogue: in use, merge instead (M16)': (t) async {
      await _tab(t, 'Catalogue');
      final menu = find.byKey(const Key('catalog-menu-Mahindra 575 DI XP Plus tractor'));
      await t.ensureVisible(menu);
      await t.pumpAndSettle();
      await t.tap(menu);
      await t.pumpAndSettle();
      await t.tap(find.text('Delete'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('admin-delete-ok')));
      await t.pumpAndSettle();
      final merge = find.byKey(const Key('in-use-Merge into…'));
      await t.ensureVisible(merge);
      await t.pumpAndSettle();
      _onScreen(merge, 'merge offered');
      await t.tap(merge);
      await t.pumpAndSettle();
      expect(find.textContaining('Merge "Mahindra'), findsOneWidget);
    },
    'Settings (M15)': (t) async {
      await _tab(t, 'Settings');
      final list = find.descendant(of: find.byType(AdminSettingsTab), matching: find.byType(Scrollable)).first;
      Future<void> see(String key, String reason) async {
        await t.scrollUntilVisible(find.byKey(Key(key)), 80, scrollable: list);
        await t.ensureVisible(find.byKey(Key(key)));
        await t.pumpAndSettle();
        _onScreen(find.byKey(Key(key)), reason);
      }

      await see('demo-reset', 'demo reset (moved from Farms)');
      await see('admin-change-password', 'change password');
      await t.tap(find.byKey(const Key('admin-change-password')));
      await t.pumpAndSettle();
      await t.ensureVisible(find.byKey(const Key('admin-pw-save')));
      await t.pumpAndSettle();
      _onScreen(find.byKey(const Key('admin-pw-save')), 'change password button');
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      await see('admin-sign-out-everywhere', 'sign out everywhere');
    },
  };
  setUpAll(() async {
    dotenv.loadFromString(envString: 'PRIVACY_URL=https://x/privacy.html');
    await LocalCache.initAt(Directory.systemTemp.createTempSync('admin-resp').path);
  });
  for (final s in _sizes.entries) {
    for (final c in cases.entries) {
      for (final scale in [1.0, 1.5]) {
        testWidgets('admin ${c.key} · ${s.key} · text ×$scale', (t) async {
          await _pump(t, s.value, scale);
          await c.value(t);
        });
      }
    }
  }
}
