// M14-B1: new navigation shell. Every old path redirects to a screen, every server fix_path / search path resolves,
// and every item of the old Settings tab is reachable from More or the bottom bar.
import 'dart:io';

import 'package:app/app/legacy_routes.dart';
import 'package:app/app/router.dart';
import 'package:app/core/access/org_access.dart';
import 'package:app/core/offline/connectivity.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/features/settings/settings_page.dart';
import 'package:app/features/stock/application/stock_controllers.dart';
import 'package:app/features/stock/data/stock_repository.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:app/shared/widgets/app_shell.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// Every path of the M0–M13 router (ids filled in).
const oldPaths = [
  '/farm', '/farm/plot/p1?title=A', '/farm/plant/x1?code=A1', '/farm/f1',
  '/work', '/work/task/t1', '/work/observation/o1', '/work/batch/b1', '/work/nursery/n1',
  '/settings', '/settings/files', '/settings/notifications', '/settings/alerts',
  '/settings/stock', '/settings/stock/item/i1?name=Urea', '/settings/stock/purchase', '/settings/stock/purchase?id=1',
  '/settings/stock/po/p1', '/settings/stock/request', '/settings/stock/rfq-form?request=r1', '/settings/stock/rfq/r1',
  '/settings/stock/trip-form?sale=s1', '/settings/stock/trip/t1', '/settings/stock/rules',
  '/settings/assets', '/settings/assets/asset/a1', '/settings/assets/meter/m1', '/settings/assets/device/d1',
  '/settings/assets/keys', '/settings/assets/vendors',
  '/settings/gate', '/settings/records', '/settings/records/inspection/i1', '/settings/records/incident/i1',
  '/settings/insights', '/settings/ask',
  '/settings/harvest', '/settings/harvest/lot/l1?code=L1', '/settings/harvest/scan', '/settings/harvest/recall?lot=l1',
  '/settings/team', '/settings/team/role?id=r1', '/settings/approvals',
  // dead links of older servers
  '/stock', '/settings/people', '/farm/plot/p1/edit', '/farm/field/f1/edit',
];

void main() {
  storeRefreshTest();
  setUpAll(() async => LocalCache.initAt(Directory.systemTemp.createTempSync('m14b1').path));
  late GoRouter router;
  setUp(() => router = ProviderContainer().read(routerProvider));

  bool resolves(String location) {
    final m = router.configuration.findMatch(Uri.parse(location));
    return !m.isError && m.matches.isNotEmpty;
  }

  test('every old path redirects to a route that exists', () {
    for (final p in oldPaths) {
      final to = legacyRedirect(Uri.parse(p));
      expect(to, isNotNull, reason: p);
      expect(legacyRedirect(Uri.parse(to!)), isNull, reason: '$p → $to is final');
      expect(resolves(to), isTrue, reason: '$p → $to');
      if (p.contains('?') && !p.endsWith('/edit')) expect(to, contains('?'), reason: 'query kept: $p');
    }
    expect(legacyRedirect(Uri.parse('/settings/stock/item/i1?name=Urea')), '/store/item/i1?name=Urea');
    expect(legacyRedirect(Uri.parse('/stock')), '/store');
    expect(legacyRedirect(Uri.parse('/settings/people')), '/money');
    expect(legacyRedirect(Uri.parse('/store')), isNull);
    expect(legacyRedirect(Uri.parse('/workers')), isNull, reason: 'whole segments only');
  });

  test('every server fix_path and search path resolves', () {
    final paths = <String>{};
    final fix = RegExp(r'FixPath:\s*(?:fix|"([^"]+)"(?:\s*\+\s*\w+(?:\.String\(\))?)?)');
    final fixVar = RegExp(r'\bfix :?= "(/[^"]*)"');
    final search = RegExp(r"'(/[a-z/-]*)'(?: \|\| t\.\w+)?");
    for (final f in Directory('../backend/internal').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.go') || f.path.endsWith('_test.go')) continue;
      final src = f.readAsStringSync();
      for (final m in fix.allMatches(src)) {
        if (m.group(1)?.startsWith('/') ?? false) paths.add(m.group(1)! + (m.group(0)!.contains('+') ? 'x1' : ''));
      }
      for (final m in fixVar.allMatches(src)) {
        paths.add('${m.group(1)}x1');
      }
      if (f.path.endsWith('search.go')) {
        for (final m in search.allMatches(src)) {
          paths.add(m.group(1)! + (m.group(0)!.contains('||') ? 'x1' : ''));
        }
      }
    }
    expect(paths.length, greaterThan(8), reason: 'scanner found the server paths');
    for (final p in paths) {
      expect(legacyRedirect(Uri.parse(p)), isNull, reason: 'server sends a current path: $p');
      expect(resolves(p), isTrue, reason: p);
    }
  });

  test('every item of the old Settings tab is in More or on the bar', () {
    final keys = {for (final e in moreEntries) e.key};
    // Old Settings rows → where they are now. Stock is the Store tab; Machines & water is Machines & meters + Weather.
    for (final k in [
      'more-insights', 'more-ask', 'more-harvest', 'more-assets', 'more-weather', 'more-records', 'more-gate',
      'more-alert-settings', 'more-notifications', 'more-files', 'more-team', 'more-approvals',
    ]) {
      expect(keys, contains(k));
    }
    expect([for (final d in destinations) d.label], ['Today', 'Store', 'Money', 'More', 'Animals']);
    for (final e in moreEntries) {
      if (e.path != null) expect(resolves(e.path!), isTrue, reason: e.path);
    }
    expect(resolves('/store'), isTrue);
  });
}

class _Repo extends StockRepository {
  _Repo() : super(Dio());
  int calls = 0;
  @override
  Future<PageData<StockRow>> list(String path, ListQuery q, String? cursor, {Map<String, String> extra = const {}}) async {
    calls++;
    return PageData([StockRow({'id': 'i$calls', 'name': 'Urea $calls'})]);
  }
}

class _Access extends OrgAccessController {
  @override
  Future<OrgAccess> build() async => const OrgAccess(isOwner: true, codes: {});
}

class _StoreList extends ConsumerWidget {
  const _StoreList();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stockListProvider('/v1/items'));
    return Text(s.items.isEmpty ? 'loading' : s.items.first.name);
  }
}

void storeRefreshTest() {
  testWidgets('opening the Store tab reloads its lists', (t) async {
    final repo = _Repo();
    final router = GoRouter(
      initialLocation: '/store',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (_, _, shell) => AppShell(shell: shell),
          branches: [
            StatefulShellBranch(routes: [GoRoute(path: '/', builder: (_, _) => const Text('today'))]),
            StatefulShellBranch(routes: [GoRoute(path: '/store', builder: (_, _) => const _StoreList())]),
            StatefulShellBranch(routes: [GoRoute(path: '/money', builder: (_, _) => const Text('money'))]),
            StatefulShellBranch(routes: [GoRoute(path: '/more', builder: (_, _) => const Text('more'))]),
            StatefulShellBranch(routes: [GoRoute(path: '/livestock', builder: (_, _) => const Text('animals'))]),
          ],
        ),
      ],
    );
    await t.pumpWidget(ProviderScope(
      overrides: [
        stockRepositoryProvider.overrideWithValue(repo),
        orgAccessProvider.overrideWith(_Access.new),
        onlineProvider.overrideWith((_) => Stream.value(true)),
        outboxProvider.overrideWithValue(Outbox(Dio())),
        outboxFailureProvider.overrideWith((_) => const Stream.empty()),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text('Urea 1'), findsOneWidget);
    await t.tap(find.text('Today'));
    await t.pumpAndSettle();
    await t.tap(find.text('Store'));
    await t.pumpAndSettle();
    expect(find.text('Urea 2'), findsOneWidget, reason: 'the kept Store page shows a fresh list');
  });
}
