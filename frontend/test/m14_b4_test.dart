// M14-B4: Money has four tabs (Workers · Expenses · Payments · Dues) with Attendance, Budgets, Loans and Books as
// labelled entries above them; Workers has "Take attendance"; Work keeps Tasks · Observations · Schedules while Crop
// batches and Nursery are entries of More › Farm; a one-farm account opens its map straight from More › Farm.
import 'dart:async';

import 'package:app/core/access/org_access.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/features/farm/data/farm_repository.dart';
import 'package:app/features/farm/presentation/farms_page.dart';
import 'package:app/features/money/data/money_repository.dart';
import 'package:app/features/money/presentation/money_page.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:dio/dio.dart';
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class _Money extends MoneyRepository {
  _Money() : super(Dio(), Outbox(Dio()));

  @override
  Future<PageData<MoneyRow>> list(String path, ListQuery q, String? cursor, {Map<String, String> extra = const {}}) async =>
      const PageData([]);
}

class _Farms extends FarmRepository {
  _Farms(this.farms) : super(Dio(), Outbox(Dio()));
  final List<Node> farms;

  @override
  Future<PageData<Node>> listFarms(ListQuery q, String? cursor) async => PageData(farms);

  @override
  Future<int> sync() async => 0;
}

class _Access extends OrgAccessController {
  _Access(this.codes, {this.seeMoney = true});
  final Set<String> codes;
  final bool seeMoney;
  @override
  Future<OrgAccess> build() async => OrgAccess(codes: codes, seeMoney: seeMoney);
}

const _owner = {
  'people.view',
  'people.create',
  'attendance.create',
  'expenses.view',
  'payments.view',
  'sales.view',
  'budgets.view',
  'loans.view',
  'ledger.view',
};

const _l10n = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

Widget _money(Set<String> codes, {bool seeMoney = true}) => ProviderScope(
  overrides: [
    moneyRepositoryProvider.overrideWithValue(_Money()),
    orgAccessProvider.overrideWith(() => _Access(codes, seeMoney: seeMoney)),
  ],
  child: const MaterialApp(localizationsDelegates: _l10n, supportedLocales: AppLocalizations.supportedLocales, home: MoneyPage()),
);

List<String> _tabs(WidgetTester t) => [for (final w in t.widgetList<Tab>(find.byType(Tab))) w.text!];

void main() {
  testWidgets('Money (owner): four tabs, four labelled entries, no bare icons', (t) async {
    await t.pumpWidget(_money(_owner));
    await t.pumpAndSettle();
    expect(_tabs(t), ['Workers', 'Expenses', 'Payments', 'Dues']);
    for (final k in ['money-attendance', 'money-budgets', 'money-loans', 'money-books']) {
      expect(find.byKey(Key(k)), findsOneWidget, reason: k);
    }
    expect(find.text('Attendance'), findsOneWidget);
    expect(find.text('Budgets'), findsOneWidget);
    expect(find.text('Loans & finance'), findsOneWidget);
    expect(find.text('Books'), findsOneWidget);
    expect(find.byType(IconButton), findsNothing, reason: 'Loans and Books are no longer unlabelled app-bar icons');
    expect(find.byKey(const Key('workers-take-attendance')), findsOneWidget);
  });

  testWidgets('Money without see_money: only Attendance among the entries', (t) async {
    await t.pumpWidget(_money(_owner, seeMoney: false));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('money-attendance')), findsOneWidget);
    for (final k in ['money-budgets', 'money-loans', 'money-books']) {
      expect(find.byKey(Key(k)), findsNothing, reason: k);
    }
    expect(_tabs(t), ['Workers', 'Expenses']);
  });

  testWidgets('Money for a role without attendance.create: no attendance entry nor button', (t) async {
    await t.pumpWidget(_money(_owner.difference({'attendance.create'})));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('money-attendance')), findsNothing);
    expect(find.byKey(const Key('workers-take-attendance')), findsNothing);
  });

  Future<GoRouter> farmApp(WidgetTester t, List<Node> farms) async {
    final router = GoRouter(
      initialLocation: '/more',
      routes: [
        GoRoute(
          path: '/more',
          builder: (_, _) => const Scaffold(body: Text('More')),
          routes: [
            GoRoute(
              path: 'farm',
              builder: (_, s) => FarmsPage(all: s.uri.queryParameters['all'] == '1'),
              routes: [GoRoute(path: ':id', builder: (_, s) => Scaffold(body: Text('map ${s.pathParameters['id']}')))],
            ),
          ],
        ),
      ],
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          farmRepositoryProvider.overrideWithValue(_Farms(farms)),
          orgAccessProvider.overrideWith(() => _Access({'structure.view'})),
        ],
        child: MaterialApp.router(routerConfig: router, localizationsDelegates: _l10n, supportedLocales: AppLocalizations.supportedLocales),
      ),
    );
    return router;
  }

  testWidgets('one farm: More › Farm opens its map in one tap; back returns to More', (t) async {
    final r = await farmApp(t, [Node({'id': 'f1', 'name': 'Home'})]);
    unawaited(r.push('/more/farm'));
    await t.pumpAndSettle();
    expect(find.text('map f1'), findsOneWidget);
    r.pop();
    await t.pumpAndSettle();
    expect(find.text('More'), findsOneWidget);
  });

  testWidgets('one farm with ?all=1 (the map menu): the list', (t) async {
    final r = await farmApp(t, [Node({'id': 'f1', 'name': 'Home'})]);
    unawaited(r.push('/more/farm?all=1'));
    await t.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets('two farms: the list, with Crop batches and Nursery entries', (t) async {
    final r = await farmApp(t, [Node({'id': 'f1', 'name': 'Home'}), Node({'id': 'f2', 'name': 'River'})]);
    unawaited(r.push('/more/farm'));
    await t.pumpAndSettle();
    expect(find.text('River'), findsOneWidget);
    expect(find.byKey(const Key('farm-batches')), findsOneWidget);
    expect(find.byKey(const Key('farm-nursery')), findsOneWidget);
  });
}
