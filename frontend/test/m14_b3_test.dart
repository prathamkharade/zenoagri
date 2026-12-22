// M14-B3: the Store tab shows Items · Purchases only; each Buying & transport entry of More is its own screen (one
// list, no tab bar, its name as title); every Store tab label is shown in full at 320 px, in English and Hindi.
import 'package:app/core/access/org_access.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/features/stock/data/stock_repository.dart';
import 'package:app/features/stock/presentation/stock_page.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:dio/dio.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Repo extends StockRepository {
  _Repo() : super(Dio());

  @override
  Future<PageData<StockRow>> list(
    String path,
    ListQuery q,
    String? cursor, {
    Map<String, String> extra = const {},
  }) async => const PageData([]);
}

class _Access extends OrgAccessController {
  _Access(this.codes);
  final Set<String> codes;
  @override
  Future<OrgAccess> build() async => OrgAccess(codes: codes);
}

const _all = {
  'stock.view',
  'stock.create',
  'purchases.view',
  'purchases.create',
  'purchases.edit',
  'trips.view',
  'trips.create',
  'parties.view',
  'parties.create',
  'market.view',
  'market.create',
};

Widget _app(Set<String> codes, Widget home, {Locale locale = const Locale('en')}) => ProviderScope(
  overrides: [stockRepositoryProvider.overrideWithValue(_Repo()), orgAccessProvider.overrideWith(() => _Access(codes))],
  child: MaterialApp(
    locale: locale,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  ),
);

List<String> _tabLabels(WidgetTester t) => [for (final w in t.widgetList<Tab>(find.byType(Tab))) w.text!];

void main() {
  testWidgets('Store: Items and Purchases only, even for a role that sees every buying list', (t) async {
    await t.pumpWidget(_app(_all, const StockPage(only: ['items', 'purchases'])));
    await t.pumpAndSettle();
    expect(_tabLabels(t), ['Items', 'Purchases']);
    expect(find.text('Store'), findsOneWidget);
  });

  testWidgets('Store for a role with purchases.view only (accountant): Purchases, no Items tab', (t) async {
    await t.pumpWidget(_app({'purchases.view'}, const StockPage(only: ['items', 'purchases'])));
    await t.pumpAndSettle();
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('Purchases'), findsOneWidget, reason: 'the one list is the title');
    expect(find.byKey(const Key('stock-add-item')), findsNothing);
  });

  for (final (tab, title, fab) in [
    ('requests', 'Requests', 'stock-new-request'),
    ('rfqs', 'RFQs', 'stock-new-rfq'),
    ('trips', 'Trips', 'stock-new-trip'),
    ('parties', 'Parties', 'stock-add-party'),
    // prices has its own repository; its single-tab screen is in the responsive matrix
  ]) {
    testWidgets('More › $tab: its own screen, no tab bar, title and add button', (t) async {
      await t.pumpWidget(_app(_all, StockPage(only: [tab])));
      await t.pumpAndSettle();
      expect(find.byType(TabBar), findsNothing);
      expect(find.descendant(of: find.byType(AppBar), matching: find.text(title)), findsOneWidget);
      expect(find.byKey(Key(fab)), findsOneWidget);
    });
  }

  testWidgets('a link without the permission shows an empty screen, not a crash', (t) async {
    await t.pumpWidget(_app({'stock.view'}, const StockPage(only: ['rfqs'])));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byType(TabBar), findsNothing);
  });

  for (final lang in ['en', 'hi']) {
    testWidgets('Store tab labels shown in full at 320 px ($lang)', (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(_all, const StockPage(only: ['items', 'purchases']), locale: Locale(lang)));
      await t.pumpAndSettle();
      final labels = _tabLabels(t);
      expect(labels, hasLength(2));
      for (final label in labels) {
        final para = t.renderObject<RenderParagraph>(
          find.descendant(of: find.byType(TabBar), matching: find.text(label)),
        );
        expect(para.didExceedMaxLines, isFalse, reason: '"$label" is cut');
        expect(
          para.size.width,
          greaterThanOrEqualTo(para.getMaxIntrinsicWidth(double.infinity) - 0.5),
          reason: '"$label" is squeezed',
        );
      }
    });
  }
}
