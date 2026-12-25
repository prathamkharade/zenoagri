// M15: Money has only tabs (Workers · Expenses · Payments · Dues · Budgets · Loans · Insurance & schemes);
// attendance is a Team tab; Books, Team and Approvals are More rows; the admin panel has a Settings tab (no gear
// button to the farmers' More page) holding the demo card.

import 'dart:io';

import 'package:app/app/legacy_routes.dart';
import 'package:app/core/access/org_access.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/features/admin/data/admin_repository.dart';
import 'package:app/features/admin/presentation/admin_page.dart';
import 'package:app/features/auth/application/auth_controller.dart';
import 'package:app/features/money/data/money_repository.dart';
import 'package:app/features/money/presentation/money_page.dart';
import 'package:app/features/settings/settings_page.dart';
import 'package:app/features/team/presentation/team_page.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Money extends MoneyRepository {
  _Money() : super(Dio(), Outbox(Dio()));

  @override
  Future<PageData<MoneyRow>> list(String path, ListQuery q, String? cursor, {Map<String, String> extra = const {}}) async =>
      const PageData([]);

  @override
  Future<MoneyRow> get(String path) async => MoneyRow({'items': <Map<String, dynamic>>[]});

  @override
  Future<Map<String, String>> attendanceOn(String day) async => const {};
}

class _Access extends OrgAccessController {
  _Access(this.codes);
  final Set<String> codes;
  @override
  Future<OrgAccess> build() async => OrgAccess(codes: codes);
}

class _Admin extends AuthController {
  _Admin(this.role);
  final String role;
  @override
  AuthState build() => AuthSignedIn(User(id: 'a1', username: 'root', platformRole: role));
}

class _AdminRepo extends AdminRepository {
  _AdminRepo() : super(Dio());
  @override
  Future<PageData<AdminOrg>> orgs(ListQuery q, String? cursor) async => const PageData([]);
  @override
  Future<List<Plan>> plans() async => const [];
  @override
  Future<List<Map<String, dynamic>>> lookupLists() async => const [];
  @override
  Future<Map<String, dynamic>> demoStatus() async => {'enabled': true, 'code': 'demo', 'built_at': '2026-12-08T21:30:00Z'};
}

const _l10n = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

const _owner = {
  'people.view',
  'attendance.view',
  'attendance.create',
  'expenses.view',
  'payments.view',
  'budgets.view',
  'budgets.create',
  'loans.view',
  'finance_records.view',
  'members.view',
  'roles.view',
};

Widget _app(Widget home, Set<String> codes) => ProviderScope(
  overrides: [
    moneyRepositoryProvider.overrideWithValue(_Money()),
    orgAccessProvider.overrideWith(() => _Access(codes)),
    authControllerProvider.overrideWith(() => _Admin('none')),
  ],
  child: MaterialApp(localizationsDelegates: _l10n, supportedLocales: AppLocalizations.supportedLocales, home: home),
);

void main() {
  setUpAll(() async {
    dotenv.loadFromString(envString: 'APP_NAME=ZenoAgri\nAPI_BASE_URL=http://localhost:8080');
    await LocalCache.initAt(Directory.systemTemp.createTempSync('m15').path);
  });

  testWidgets('Money opens on the tab named in ?tab= (old /money/loans and /money/budgets links)', (t) async {
    await t.pumpWidget(_app(const MoneyPage(initialTab: 'budgets'), _owner));
    await t.pumpAndSettle();
    final bar = t.widget<TabBar>(find.byType(TabBar));
    expect(bar.controller!.index, 4);
    expect(find.byKey(const Key('money-add-budget')), findsOneWidget, reason: 'the Budgets tab has its add button');
  });

  testWidgets('Team with attendance only: just the roster, no tab bar', (t) async {
    await t.pumpWidget(_app(const TeamPage(), {'attendance.view', 'attendance.create'}));
    await t.pumpAndSettle();
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('No workers yet'), findsOneWidget, reason: 'the roster (empty crew)');
  });

  testWidgets('Team for an owner: four tabs', (t) async {
    await t.pumpWidget(_app(const TeamPage(), _owner));
    await t.pumpAndSettle();
    for (final k in ['members', 'workers', 'roles', 'attendance']) {
      expect(find.byKey(Key('team-tab-$k')), findsOneWidget, reason: k);
    }
  });

  test('More: Books, Team and Approvals are rows of their own, above the Settings heading', () {
    final keys = [for (final e in moreEntries) e.key];
    final settings = keys.indexOf('more-h-settings');
    for (final k in ['more-books', 'more-team', 'more-approvals']) {
      expect(keys.indexOf(k), inInclusiveRange(0, settings - 1), reason: k);
    }
    expect(keys.indexOf('more-approvals'), lessThan(keys.indexOf('more-h-buying')));
    final books = moreEntries.firstWhere((e) => e.key == 'more-books');
    expect(books.path, '/more/books');
    expect(books.visible((c) => c == 'ledger.view'), isTrue);
    expect(books.visible((c) => c == 'ledger.view', seeMoney: false), isFalse);
    final team = moreEntries.firstWhere((e) => e.key == 'more-team');
    expect(team.visible((c) => c == 'attendance.view'), isTrue, reason: 'attendance lives in Team');
  });

  test('old Books links go to More › Books; Money tab opens for any of its tabs', () {
    expect(legacyRedirect(Uri.parse('/money/books')), '/more/books');
    expect(legacyRedirect(Uri.parse('/money/books/account/a1?name=x')), '/more/books/account/a1?name=x');
    expect(legacyRedirect(Uri.parse('/money/loans/l1')), isNull, reason: 'the loan page stays');
    expect(tabViewCodes[2], containsAll(['budgets.view', 'loans.view', 'finance_records.view']));
    expect(tabViewCodes[2], isNot(contains('attendance.create')));
  });

  for (final role in ['super_admin', 'support', 'catalog_editor']) {
    testWidgets('admin panel ($role): Settings tab, no gear to the farmers\' More page', (t) async {
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _Admin(role)),
            adminRepositoryProvider.overrideWithValue(_AdminRepo()),
          ],
          child: const MaterialApp(localizationsDelegates: _l10n, supportedLocales: AppLocalizations.supportedLocales, home: AdminPage()),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(IconButton), findsNothing);
      expect(find.byKey(const Key('demo-card')), findsNothing, reason: 'no longer on Farms');
      final tab = find.byKey(const Key('admin-tab-settings'));
      await t.ensureVisible(tab);
      await t.tap(tab);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('demo-card')), role == 'catalog_editor' ? findsNothing : findsOneWidget);
      expect(find.byKey(const Key('demo-reset')), role == 'super_admin' ? findsOneWidget : findsNothing);
      for (final k in ['admin-theme', 'admin-change-password', 'admin-sign-out', 'admin-sign-out-everywhere']) {
        await t.scrollUntilVisible(find.byKey(Key(k)), 100, scrollable: find.byType(Scrollable).last);
        expect(find.byKey(Key(k)), findsOneWidget, reason: k);
      }
    });
  }
}
