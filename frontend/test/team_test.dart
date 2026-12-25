// M10c-B2: people & access UI — members/roles screens, tabs hidden by .view, amounts hidden
// without see_money, area unit conversion, worker edit form sends only changes, Pay wages.
import 'dart:io';

import 'package:app/core/access/org_access.dart';
import 'package:app/core/format/area_units.dart';
import 'package:app/core/format/org_format.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/features/auth/application/auth_controller.dart';
import 'package:app/features/money/data/money_repository.dart';
import 'package:app/features/money/presentation/money_widgets.dart';
import 'package:app/features/money/presentation/worker_page.dart';
import 'package:app/features/team/data/team_repository.dart';
import 'package:app/features/team/presentation/role_page.dart';
import 'package:app/features/team/presentation/team_page.dart';
import 'package:app/features/team/presentation/workers_tab.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:app/shared/data/entity_api.dart';
import 'package:app/shared/widgets/record_form.dart' show FieldOptions;
import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:dio/dio.dart';
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class FakeTeam extends TeamRepository {
  FakeTeam() : super(Dio());
  final saved = <Map<String, dynamic>>[];
  final updates = <Map<String, dynamic>>[];
  final removed = <String>[];
  static final roleList = [
    Role({
      'id': 'r0',
      'name': 'Owner',
      'is_owner': true,
      'permissions': <String>[],
      'see_money': true,
      'members': 1,
      'version': 1,
    }),
    Role({
      'id': 'r1',
      'name': 'Supervisor',
      'permissions': ['activities.view', 'activities.edit'],
      'members': 2,
      'version': 3,
    }),
  ];
  @override
  Future<PageData<Member>> members(ListQuery q, String? cursor) async => PageData([
    Member({
      'id': 'u1',
      'name': 'Asha Owner',
      'username': 'farm1.asha',
      'role_id': 'r0',
      'role_name': 'Owner',
      'is_owner': true,
      'version': 1,
    }),
    Member({
      'id': 'u2',
      'name': 'Ravi',
      'username': 'farm1.ravi',
      'role_id': 'r1',
      'role_name': 'Supervisor',
      'title': 'Head',
      'active': false,
      'version': 4,
    }),
  ]);
  @override
  Future<List<Role>> roles() async => roleList;
  @override
  Future<List<PermModule>> permissions() async => const [
    PermModule('activities', 'work', ['view', 'create', 'edit', 'delete', 'export'], false),
    PermModule('expenses', 'money', ['view', 'create'], true),
  ];
  @override
  Future<Map<String, dynamic>> org() async => {
    'code': 'farm1',
    'version': 2,
    'format': {'area_unit': 'acre'},
  };
  @override
  Future<(Member, String)> addMember(Map<String, dynamic> body) async {
    saved.add(body);
    return (Member({'id': 'u3', 'name': 'Mohan', 'username': 'farm1.${body['login']}'}), 'Temp-Pass-123');
  }

  @override
  Future<Member> updateMember(String id, Map<String, dynamic> body) async {
    updates.add({'id': id, ...body});
    return Member({'id': id});
  }

  @override
  Future<void> removeMember(String id) async => removed.add(id);

  @override
  Future<Role> saveRole(String? id, Map<String, dynamic> body) async {
    saved.add({'id': id, ...body});
    return Role({'id': id ?? 'new'});
  }
}

class FakeMoney extends MoneyRepository {
  FakeMoney() : super(Dio(), Outbox(Dio()));
  final calls = <String>[];
  num balance = 0;
  @override
  Future<PageData<MoneyRow>> list(
    String path,
    ListQuery q,
    String? cursor, {
    Map<String, String> extra = const {},
  }) async => PageData(switch (path) {
    '/v1/people' => [
      MoneyRow({'id': 'w1', 'name': 'Sita', 'type': 'daily', 'balance': -500, 'version': 2}),
      MoneyRow({'id': 'w2', 'name': 'Ravi', 'type': 'daily', 'username': 'farm1.ravi', 'version': 1}),
    ],
    '/v1/attendance' => _attendance(q),
    _ => [
    MoneyRow({
      'id': 'e1',
      'kind': 'wage_earned',
      'status': 'posted',
      'amount': 1000,
      'effect': -1000,
      'date': '2026-11-30',
      'period_from': '2026-11-01',
      'period_to': '2026-11-30',
    }),
    ],
  });

  /// Marks on the 1st to 4th of last month.
  List<MoneyRow> _attendance(ListQuery q) {
    asked.add(q);
    final first = q.filters['date][gte'] ?? '';
    if (first != _firstOf(-1)) return const [];
    return [
      for (final (i, s) in ['present', 'present', 'half', 'absent'].indexed)
        MoneyRow({'id': 'a$i', 'person_id': 'w1', 'status': s, 'date': '${first.substring(0, 8)}0${i + 1}'}),
    ];
  }

  final asked = <ListQuery>[];

  @override
  Future<MoneyRow?> attendanceDay(String date, List<Map<String, dynamic>> entries) async {
    calls.add('mark $date ${entries.single}');
    return MoneyRow({'items': entries});
  }

  @override
  Future<void> deleteWorker(String id, {bool records = false}) async => calls.add('delete $id records=$records');

  @override
  Future<MoneyRow> get(String path) async => path == '/v1/attendance-roster'
      ? MoneyRow({
          'items': [
            {'id': 'w1', 'name': 'Sita', 'active': true},
            {'id': 'w3', 'name': 'Gopi', 'active': false},
          ],
        })
      : MoneyRow({
    'id': 'w1',
    'name': 'Sita',
    'type': 'daily',
    'wage_type': 'daily',
    'wage_rate': 500,
    'balance': balance,
    'version': 2,
    'phone': '+91 98765 43210',
    'skills': <String>[],
  });
  @override
  Future<List<MoneyLookup>> lookups(String list, String lang) async => list == 'job'
      ? const [MoneyLookup('j1', 'Labourer')]
      : const [MoneyLookup('s1', 'Pruning'), MoneyLookup('s2', 'Spraying')];
  @override
  Future<MoneyRow> computeWages(String personId, String from, String to) async {
    calls.add('wages $from..$to');
    balance = -2500;
    return MoneyRow({'id': 'e2', 'kind': 'wage_earned', 'amount': 2500});
  }

  @override
  Future<MoneyRow> updateWorker(String id, Map<String, dynamic> body) async {
    calls.add('patch ${body.keys.toList()..sort()}');
    return MoneyRow({'id': id, ...body});
  }

  @override
  Future<MoneyRow?> ledgerEntry(Map<String, dynamic> body) async {
    calls.add('ledger ${body['kind']} ${body['amount']}');
    return MoneyRow({'id': 'e3', 'status': 'posted'});
  }
}

String _firstOf(int month) {
  final now = DateTime.now(), d = DateTime(now.year, now.month + month);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-01';
}

class FakeEntity extends EntityApi {
  FakeEntity() : super(Dio());
  final calls = <String>[];
  List<Map<String, dynamic>> workers = [
    {'id': 'w1', 'name': 'Mohan Lal', 'username': null},
    {'id': 'w2', 'name': 'Ravi', 'username': 'farm1.ravi'},
  ];
  @override
  Future<List<Map<String, dynamic>>> rows(String path) async => workers;
  @override
  Future<FieldOptions> options(String path, String Function(Map<String, dynamic>) label, {String id = 'id'}) async => const [
    ('f1', 'North farm'),
    ('f2', 'South farm'),
  ];
  @override
  Future<void> delete(String path) async => calls.add('DELETE $path');
  @override
  Future<Map<String, dynamic>> patch(String path, int version, Map<String, dynamic> body) async {
    calls.add('PATCH $path $version $body');
    return const {};
  }
}

class _Me extends AuthController {
  @override
  AuthState build() => const AuthSignedIn(User(id: 'u1', username: 'farm1.asha'));
}

class _Access extends OrgAccessController {
  _Access(this.a);
  final OrgAccess a;
  @override
  Future<OrgAccess> build() async => a;
}

class _Format extends OrgFormatController {
  @override
  Future<OrgFormat> build() async => const OrgFormat();
}

Future<ProviderContainer> _pump(
  WidgetTester t,
  Widget page, {
  OrgAccess access = const OrgAccess(isOwner: true),
  FakeTeam? team,
  FakeMoney? money,
  FakeEntity? entity,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final c = ProviderContainer(
    overrides: [
      orgAccessProvider.overrideWith(() => _Access(access)),
      orgFormatProvider.overrideWith(_Format.new),
      teamRepositoryProvider.overrideWithValue(team ?? FakeTeam()),
      moneyRepositoryProvider.overrideWithValue(money ?? FakeMoney()),
      entityApiProvider.overrideWithValue(entity ?? FakeEntity()),
      authControllerProvider.overrideWith(_Me.new),
    ],
  );
  addTearDown(c.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: page,
      ),
    ),
  );
  await t.pumpAndSettle();
  return c;
}

void main() {
  setUpAll(() async => LocalCache.initAt(Directory.systemTemp.createTempSync('team').path));

  test('tabs: hidden by .view codes; unknown access shows all', () async {
    ProviderContainer make(OrgAccess? a) =>
        ProviderContainer(overrides: [orgAccessProvider.overrideWith(() => _Access(a ?? const OrgAccess()))]);
    final worker = make(const OrgAccess(codes: {'activities.view', 'attendance.create'}));
    addTearDown(worker.dispose);
    await worker.read(orgAccessProvider.future);
    expect(worker.read(visibleTabsProvider), [0, 3], reason: 'no stock.view → no Store; attendance alone opens no Money tab (M15: it is in More › Team)');
    final viewer = make(const OrgAccess(codes: {'stock.view'}));
    addTearDown(viewer.dispose);
    await viewer.read(orgAccessProvider.future);
    expect(viewer.read(visibleTabsProvider), [0, 1, 3]);
    final unknown = make(null);
    addTearDown(unknown.dispose);
    await unknown.read(orgAccessProvider.future);
    expect(unknown.read(visibleTabsProvider), [0, 1, 2, 3]);
  });

  test('area unit: typed value ↔ m²', () {
    const guntha = AreaUnit('guntha', {'en': 'Guntha', 'hi': 'गुंठा'}, 101.17141056);
    expect(guntha.toM2(40), closeTo(4046.86, 0.01), reason: '40 guntha = 1 acre');
    expect(AreaUnit.acre.fromM2(guntha.toM2(40)), closeTo(1, 1e-9));
    expect(guntha.label('hi'), 'गुंठा');
    expect(const AreaUnit('x', {}, 1).label('hi'), 'x');
    expect(const OrgFormat().area(10000, 10000, unitLabel: 'Hectare'), '1 Hectare');
  });

  testWidgets('members: list with role/title/disabled; add shows the one-time password', (t) async {
    final team = FakeTeam();
    await _pump(t, const TeamPage(), team: team);
    expect(find.text('Asha Owner'), findsOneWidget);
    expect(find.textContaining('Supervisor · Head · farm1.ravi · Disabled'), findsOneWidget);
    expect(find.byType(Tab), findsNWidgets(4), reason: 'Members · Workers · Roles · Attendance');
    await t.tap(find.byKey(const Key('team-add-member')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('member-worker')));
    await t.pumpAndSettle();
    expect(find.text('Ravi').hitTestable(), findsNothing, reason: 'he can already sign in');
    await t.tap(find.text('Mohan Lal').last);
    await t.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Mohan Lal'), findsOneWidget, reason: 'the worker\'s name');
    await t.enterText(find.byKey(const Key('member-login')), 'mo han!');
    await t.tap(find.byKey(const Key('member-role')));
    await t.pumpAndSettle();
    await t.tap(find.text('Supervisor').last);
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(find.byKey(const Key('member-save'))).onPressed, isNull, reason: '18+ not confirmed');
    await t.tap(find.byKey(const Key('member-age')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('member-save')));
    await t.pumpAndSettle();
    expect(team.saved.single, {'person_id': 'w1', 'login': 'mohan', 'role_id': 'r1', 'age_confirmed': true});
    expect(find.text('Temp-Pass-123'), findsOneWidget);
    expect(find.text('farm1.mohan'), findsOneWidget);
  });

  testWidgets('members: non-owner cannot hand out the owner role', (t) async {
    await _pump(t, const TeamPage(), access: const OrgAccess(codes: {'members.view', 'members.create', 'roles.view', 'people.view'}));
    await t.tap(find.byKey(const Key('team-add-member')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('member-role')));
    await t.pumpAndSettle();
    expect(find.text('Owner'), findsNothing);
  });

  testWidgets('members: added on their own by typing a name', (t) async {
    final team = FakeTeam();
    await _pump(t, const TeamPage(), team: team, entity: FakeEntity()..workers = []);
    await t.tap(find.byKey(const Key('team-add-member')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('member-worker')), findsNothing, reason: 'no worker to pick');
    await t.enterText(find.byKey(const Key('member-name')), 'Rao');
    await t.enterText(find.byKey(const Key('member-login')), 'rao');
    await t.tap(find.byKey(const Key('member-role')));
    await t.pumpAndSettle();
    await t.tap(find.text('Supervisor').last);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('member-age')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('member-save')));
    await t.pumpAndSettle();
    expect(team.saved.single, {'name': 'Rao', 'login': 'rao', 'role_id': 'r1', 'age_confirmed': true});
  });

  testWidgets('member: edit sends only the change with the version; farms become the scope', (t) async {
    final team = FakeTeam();
    await _pump(t, const TeamPage(), team: team);
    await t.tap(find.byKey(const Key('member-Ravi')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('member-name')), 'Ravi Kumar');
    await t.scrollUntilVisible(find.byKey(const Key('member-farms-f2')), 100, scrollable: find.byType(Scrollable).first);
    await t.tap(find.byKey(const Key('member-farms-f2')));
    await t.scrollUntilVisible(find.byKey(const Key('member-active')), 100, scrollable: find.byType(Scrollable).first);
    await t.tap(find.byKey(const Key('member-active')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('member-save')));
    await t.pumpAndSettle();
    expect(team.updates.single, {
      'id': 'u2',
      'version': 4,
      'name': 'Ravi Kumar',
      'active': true,
      'scope': {
        'farms': ['f2'],
      },
    });
  });

  testWidgets('member: delete from the menu; no menu on yourself', (t) async {
    final team = FakeTeam();
    await _pump(t, const TeamPage(), team: team);
    expect(find.byKey(const Key('member-menu-Asha Owner')), findsNothing);
    await t.tap(find.byKey(const Key('member-menu-Ravi')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('menu-delete')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('confirm-ok')));
    await t.pumpAndSettle();
    expect(team.removed, ['u2']);
  });

  testWidgets('workers: delete asks about their records and shows what is not settled', (t) async {
    final money = FakeMoney();
    await _pump(t, const TeamPage(initialTab: 'workers'), money: money);
    await t.tap(find.byKey(const Key('worker-menu-Sita')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('menu-delete')));
    await t.pumpAndSettle();
    expect(find.textContaining('Not settled yet'), findsOneWidget);
    await t.tap(find.byKey(const Key('worker-delete-records')));
    await t.tap(find.byKey(const Key('confirm-ok')));
    await t.pumpAndSettle();
    expect(money.calls, ['delete w1 records=true']);
  });

  testWidgets('worker record: a money entry is deleted from its menu', (t) async {
    final api = FakeEntity();
    await _pump(t, const WorkerRecordPage(personId: 'w1'), entity: api);
    await t.tap(find.byKey(const Key('entry-menu-e1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('menu-delete')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('confirm-ok')));
    await t.pumpAndSettle();
    expect(api.calls, ['DELETE /v1/worker-ledger/e1']);
  });

  testWidgets('attendance calendar: marks, totals, tap a day to correct it', (t) async {
    final money = FakeMoney();
    await _pump(t, const TeamPage(initialTab: 'attendance'), money: money);
    await t.tap(find.text('Calendar'));
    await t.pumpAndSettle();
    expect(t.widget<IconButton>(find.byKey(const Key('att-next'))).onPressed, isNull, reason: 'no future months');
    await t.tap(find.byKey(const Key('att-prev')));
    await t.pumpAndSettle();
    expect(money.asked.last.filters['person_id'], 'w1');
    await t.scrollUntilVisible(find.byKey(const Key('att-total-none')), 100, scrollable: find.byType(Scrollable).last);
    expect(find.text('Days worked: 2.5'), findsOneWidget);
    expect(find.text('Present: 2'), findsOneWidget);
    expect(find.text('Absent: 1'), findsOneWidget);
    final last = _firstOf(-1);
    await t.ensureVisible(find.byKey(const Key('att-day-4')));
    await t.tap(find.byKey(const Key('att-day-4')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('att-pick-present')));
    await t.pumpAndSettle();
    expect(money.calls, ['mark ${last.substring(0, 8)}04 {person_id: w1, status: present}']);
  });

  testWidgets('attendance calendar: view only without attendance.create', (t) async {
    await _pump(t, const TeamPage(), access: const OrgAccess(codes: {'attendance.view'}));
    expect(find.byKey(const Key('att-view')), findsNothing);
    expect(find.byKey(const Key('att-calendar')), findsOneWidget);
    await t.tap(find.byKey(const Key('att-day-1')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('att-pick-present')), findsNothing);
  });

  testWidgets('members: roles tab hidden without roles.view, no add without members.create', (t) async {
    await _pump(t, const TeamPage(), access: const OrgAccess(codes: {'members.view'}));
    expect(find.byType(Tab), findsNothing);
    expect(find.byKey(const Key('team-add-member')), findsNothing);
    expect(find.text('Ravi'), findsOneWidget);
  });

  testWidgets('role editor: an action ticks view; unticking view clears the module', (t) async {
    final team = FakeTeam();
    await _pump(t, const RolePage(roleId: 'r1'), team: team);
    expect(find.text('Supervisor'), findsWidgets);
    await t.tap(find.byKey(const Key('role-group-money')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('perm-expenses.create')));
    await t.pumpAndSettle();
    expect(t.widget<FilterChip>(find.byKey(const Key('perm-expenses.view'))).selected, isTrue);
    await t.tap(find.byKey(const Key('role-group-work')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('perm-activities.view')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const Key('role-save')));
    await t.tap(find.byKey(const Key('role-save')));
    await t.pumpAndSettle();
    expect(team.saved.single['permissions'], ['expenses.create', 'expenses.view']);
    expect(team.saved.single['version'], 3);
  });

  testWidgets('role editor: owner role is read-only', (t) async {
    await _pump(t, const RolePage(roleId: 'r0'));
    expect(find.byKey(const Key('role-save')), findsNothing);
    expect(find.byKey(const Key('role-delete')), findsNothing);
  });

  testWidgets('worker: edit sends only changed fields; skills picker', (t) async {
    final money = FakeMoney();
    await _pump(t, const WorkerRecordPage(personId: 'w1'), money: money);
    await t.tap(find.byKey(const Key('worker-edit')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('worker-skill-Pruning')));
    await t.enterText(find.byKey(const Key('worker-wage')), '550');
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const Key('worker-save')));
    await t.tap(find.byKey(const Key('worker-save')));
    await t.pumpAndSettle();
    expect(money.calls, ['patch [skills, version, wage_rate]']);
  });

  testWidgets('worker: no wage fields, no balance and no Pay wages without see_money', (t) async {
    await _pump(
      t,
      const WorkerPage(personId: 'w1'),
      access: const OrgAccess(
        codes: {'people.view', 'people.edit', 'worker_money.view', 'worker_money.create'},
        seeMoney: false,
      ),
    );
    expect(find.byKey(const Key('ledger-pay-wages')), findsNothing);
    expect(find.descendant(of: find.byType(BalanceChip), matching: find.byType(Text)), findsNothing);
    await _pump(
      t,
      const WorkerRecordPage(personId: 'w1', name: 'x'),
      access: const OrgAccess(codes: {'people.view', 'people.edit'}, seeMoney: false),
    );
    await t.tap(find.byKey(const Key('worker-edit')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('worker-wage')), findsNothing);
  });

  testWidgets('Pay wages: adds wages from the day after the last period, then pays what is owed', (t) async {
    final money = FakeMoney();
    await _pump(t, const WorkerPage(personId: 'w1'), money: money);
    await t.tap(find.byKey(const Key('ledger-pay-wages')));
    await t.pumpAndSettle();
    expect(find.text('2026-12-01'), findsOneWidget, reason: 'day after the last period_to');
    await t.tap(find.byKey(const Key('wages-next')));
    await t.pumpAndSettle();
    expect(money.calls.first, startsWith('wages 2026-12-01..'));
    expect(find.widgetWithText(TextField, '2500'), findsOneWidget, reason: 'owed amount prefilled');
    await t.tap(find.byKey(const Key('money-save')));
    await t.pumpAndSettle();
    expect(money.calls.last, 'ledger wage_paid 2500.0');
  });

  testWidgets('Give and Received: type and date are asked; an owed-only type has no payment method', (t) async {
    Map<String, dynamic>? body;
    await _pump(
      t,
      Builder(
        builder: (c) => Scaffold(
          body: Column(
            children: [
              TextButton(
                onPressed: () async => body = await showAmountDialog(c, title: 'g', kinds: giveKinds, askDate: true),
                child: const Text('open-give'),
              ),
              TextButton(
                onPressed: () async => body = await showAmountDialog(
                  c,
                  title: 'r',
                  kinds: receivedKinds,
                  askDate: true,
                  settleOption: true,
                ),
                child: const Text('open-received'),
              ),
            ],
          ),
        ),
      ),
    );
    Future<void> pick(String label) async {
      await t.tap(find.byKey(const Key('money-kind')));
      await t.pumpAndSettle();
      await t.tap(find.text(label).last);
      await t.pumpAndSettle();
    }

    expect({...giveKinds, ...receivedKinds}, ledgerKinds.toSet(), reason: 'every type of the filter can be recorded');
    final now = DateTime.now();
    final first = DateTime(now.year, now.month);
    String day(DateTime d) => d.toIso8601String().substring(0, 10);
    await t.tap(find.text('open-give'));
    await t.pumpAndSettle();
    await pick('Loan');
    await t.enterText(find.byKey(const Key('money-amount')), '5000');
    await t.tap(find.byKey(const Key('money-date')));
    await t.pumpAndSettle();
    await t.tap(find.text('1').last);
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('money-save')));
    await t.pumpAndSettle();
    expect(body, {'kind': 'loan', 'amount': 5000.0, 'date': day(first), 'method': 'cash'});
    await t.tap(find.text('open-received'));
    await t.pumpAndSettle();
    expect(find.text('Paid how'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsOneWidget);
    await pick('Correction');
    expect(find.text('Paid how'), findsNothing);
    expect(find.byType(CheckboxListTile), findsNothing);
    await t.enterText(find.byKey(const Key('money-amount')), '-50');
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('money-save')));
    await t.pumpAndSettle();
    expect(body, {'kind': 'adjustment', 'amount': -50.0, 'date': day(now)});
  });

  testWidgets('Pay wages: cancel stops; unticked skips the calculation', (t) async {
    final money = FakeMoney();
    await _pump(t, const WorkerPage(personId: 'w1'), money: money);
    await t.tap(find.byKey(const Key('ledger-pay-wages')));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('money-amount')), findsNothing);
    await t.tap(find.byKey(const Key('ledger-pay-wages')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('wages-calc')));
    await t.tap(find.byKey(const Key('wages-next')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('money-amount')), findsOneWidget);
    expect(money.calls, isEmpty);
  });
}
