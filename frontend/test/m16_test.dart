// M16: what the app sends when a record is corrected or deleted, and what it does when the server refuses.
import 'dart:io';

import 'package:app/core/access/org_access.dart';
import 'package:app/core/network/api_exception.dart';
import 'package:app/core/offline/outbox.dart';
import 'package:app/core/pagination/paged.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/features/admin/data/admin_repository.dart';
import 'package:app/features/admin/presentation/admin_page.dart';
import 'package:app/features/admin/presentation/admin_sensor_models.dart';
import 'package:app/features/assets/data/assets_repository.dart';
import 'package:app/features/assets/presentation/assets_page.dart';
import 'package:app/features/auth/application/auth_controller.dart';
import 'package:app/features/farm/presentation/names_page.dart';
import 'package:app/features/farm/presentation/plant_page.dart';
import 'package:app/features/harvest/application/harvest_controllers.dart';
import 'package:app/features/harvest/data/harvest_repository.dart';
import 'package:app/features/harvest/presentation/lot_actions.dart';
import 'package:app/features/harvest/presentation/sale_page.dart';
import 'package:app/features/ledger/data/ledger_repository.dart';
import 'package:app/features/ledger/presentation/journal.dart';
import 'package:app/features/loans/data/loans_repository.dart' show LoansRepository, loansRepositoryProvider;
import 'package:app/features/loans/presentation/loan_page.dart';
import 'package:app/features/stock/data/procurement_repository.dart' show procurementRowProvider;
import 'package:app/features/stock/presentation/purchase_page.dart';
import 'package:app/features/work/presentation/record_lines.dart';
import 'package:app/features/work/presentation/work_fields.dart';
import 'package:app/l10n/gen/app_localizations.dart';
import 'package:app/shared/data/entity_api.dart';
import 'package:app/shared/widgets/record_form.dart' show FieldOptions;
import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Api extends EntityApi {
  _Api({this.refuse}) : super(Dio());
  final ApiException? refuse;
  final calls = <(String, String, Object?)>[];

  @override
  Future<Map<String, dynamic>> get(String path, [Map<String, dynamic>? q]) async => {'items': <Map<String, dynamic>>[]};
  @override
  Future<FieldOptions> options(String path, String Function(Map<String, dynamic>) label, {String id = 'id'}) async =>
      path.contains('kind]=crop') ? const [('c1', 'Mango'), ('c2', 'Guava')] : const [];
  @override
  Future<PageData<ApiRow>> list(String path, ListQuery q, String? cursor) async => PageData([
    if (path == '/v1/catalog?own=1') ApiRow({'id': 'n1', 'kind': 'variety', 'name': 'Kesar X', 'parent_id': 'c1', 'version': 5}),
  ]);
  @override
  Future<Map<String, dynamic>> patch(String path, int version, Map<String, dynamic> body) =>
      patchAt(path, {...body, 'version': version});
  @override
  Future<Map<String, dynamic>> patchAt(String path, Map<String, dynamic> body) async {
    calls.add(('PATCH', path, body));
    if (refuse != null) throw refuse!;
    return const {};
  }

  @override
  Future<void> delete(String path) async {
    calls.add(('DELETE', path, null));
    if (refuse != null) throw refuse!;
  }
}

class _Harvest extends HarvestRepository {
  _Harvest() : super(Dio(), Outbox(Dio()));
  final calls = <(String, String, Object?)>[];
  @override
  Future<Map<String, dynamic>> getJson(String path, [Map<String, dynamic>? params]) async => path.contains('complaints')
      ? {'items': <Map<String, dynamic>>[]}
      : {
          'id': 's1',
          'status': 'paid',
          'total': 350,
          'paid': 350,
          'lines': [
            {'id': 'sl1', 'lot_id': 'l1', 'lot_code': 'L1', 'qty': 10, 'unit': 'kg', 'price': 50, 'amount': 500},
          ],
          'returns': [
            {'id': 'r1', 'sale_line_id': 'sl1', 'date': '2026-12-20', 'qty': 3, 'credit': 150, 'refund': 150, 'restock': true, 'reason': 'soft'},
          ],
        };
  @override
  Future<Map<String, dynamic>> sendJson(String method, String path, [Map<String, dynamic>? body]) async {
    calls.add((method, path, body));
    return const {};
  }
}

class _Assets extends AssetsRepository {
  _Assets() : super(Dio(), Outbox(Dio()));
  @override
  Future<Map<String, dynamic>> weather() async => {
    'farm_id': 'f1',
    'days': [
      {'id': 'w1', 'date': '2026-12-06', 'rain_mm': 120, 'tmin': 20, 'source': 'manual', 'version': 2},
      {'date': '2026-12-05', 'rain_mm': 0, 'source': 'api'},
    ],
    'forecast': <Map<String, dynamic>>[],
  };
}

class _Ledger extends LedgerRepository {
  _Ledger() : super(Dio());
  final calls = <(String, String, Object?)>[];
  static const entry = {
    'id': 'j1',
    'no': 'J1',
    'date': '2026-12-01',
    'narration': 'Cash to bank',
    'source_entity': 'journal',
    'status': 'posted',
    'amount': 500,
    'lines': [
      {'account_id': 'a1', 'account_code': '1', 'account_name': 'Bank', 'debit': 500, 'credit': 0, 'party_id': 'p1', 'memo': 'x'},
      {'account_id': 'a2', 'account_code': '2', 'account_name': 'Cash', 'debit': 0, 'credit': 500},
    ],
  };
  @override
  Future<Json> journal(String id) async => {...entry};
  @override
  Future<List<Json>> accounts() async => [
    {'id': 'a1', 'code': '1', 'name': 'Bank', 'active': false}, // made inactive since: still on the entry
    {'id': 'a2', 'code': '2', 'name': 'Cash', 'active': true},
  ];
  @override
  Future<Json> updateJournal(String id, Json body) async {
    calls.add(('PATCH', id, body));
    return {...entry};
  }
}

class _Loans extends LoansRepository {
  _Loans() : super(Dio());
  final edits = <Object?>[];
  var loads = 0;
  @override
  Future<Json> loan(String id) async => {
    'id': 'ln1',
    'lender_id': 'p1',
    'lender_name': 'SBI',
    'kind': 'term',
    'principal': 1000,
    'rate_pct': 12,
    'tenure_months': 12,
    'start_on': '2026-01-01',
    'status': 'active',
    'disbursed': 1000,
    'outstanding': 800,
    'payments': 1,
    'version': 1,
    'installments': <Json>[],
  };
  @override
  Future<List<Json>> payments(String lenderId, String loanId) async {
    loads++;
    return [
      {
        'id': 'y1',
        'direction': 'out',
        'date': '2026-02-01',
        'amount': 200,
        'method': 'upi',
        'status': 'posted',
        'version': 3,
        'allocations': [
          {'loan_id': 'ln1', 'amount': 200, 'principal': 190, 'interest': 10},
        ],
      },
    ];
  }

  @override
  Future<Json> loanPayment({
    required String loanId,
    required String lenderId,
    required String direction,
    required double amount,
    required String date,
    String? method,
    bool prepay = false,
    String reschedule = 'tenure',
    Json? old,
  }) async {
    edits.add((old?['id'], amount, date, method, prepay));
    return const {};
  }

  @override
  Future<void> deletePayment(String id) async => edits.add('delete $id');
}

class _Admin extends AdminRepository {
  _Admin() : super(Dio());
  final calls = <String>[];
  @override
  Future<List<Map<String, dynamic>>> lookupLists() async => [
    {'key': 'skill', 'names': {'en': 'Skill'}, 'built_in': true},
    {'key': 'colour', 'names': {'en': 'Colour'}, 'built_in': false},
  ];
  @override
  Future<List<LookupValue>> lookupValues(String key) async => const [
    LookupValue({'id': 'v1', 'code': 'graft', 'labels': {'en': 'Grafting'}}),
    LookupValue({'id': 'v2', 'code': 'prune', 'labels': {'en': 'Pruning'}, 'built_in': true}),
  ];
  @override
  Future<void> deleteLookupValue(String id) async {
    calls.add('delete $id');
    throw ApiException('in_use', 'Still used by 3 workers. Merge it into another value, or deactivate it.');
  }

  @override
  Future<void> updateLookupValue(String id, Map<String, dynamic> body) async => calls.add('update $id $body');
  @override
  Future<void> deleteList(String key) async => calls.add('delete list $key');
}

class _Owner extends OrgAccessController {
  @override
  Future<OrgAccess> build() async => const OrgAccess(isOwner: true, seeMoney: true);
}

class _Editor extends AuthController {
  @override
  AuthState build() => const AuthSignedIn(User(id: 'a1', username: 'cat', platformRole: 'catalog_editor'));
}

void main() {
  setUpAll(() async {
    dotenv.loadFromString(envString: 'API_BASE_URL=http://localhost:8080');
    await LocalCache.initAt(Directory.systemTemp.createTempSync('m16').path);
  });

  Future<void> pump(WidgetTester t, Widget page, List<Override> overrides) async {
    t.view.physicalSize = const Size(900, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [orgAccessProvider.overrideWith(_Owner.new), ...overrides],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: page,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String key) async {
    await t.ensureVisible(find.byKey(Key(key)));
    await t.pumpAndSettle();
    await t.tap(find.byKey(Key(key)));
    await t.pumpAndSettle();
  }

  testWidgets('a plant: a cleared variety is named, the rest is sent as changed; delete says the place is empty', (t) async {
    final api = _Api();
    await pump(t, const PlantPage(plantId: 'pl1'), [
      entityApiProvider.overrideWithValue(api),
      catalogListProvider.overrideWith((ref, kind) async => [
        {'id': 'v1', 'name': 'Kesar'},
      ]),
      plantPageProvider.overrideWith(
        (ref, id) async => const PlantPageData(
          {'id': 'pl1', 'code': 'P1', 'kind': 'tree', 'status': 'alive', 'variety_id': 'v1', 'version': 4},
          {},
          null,
        ),
      ),
    ]);
    await tap(t, 'plant-menu');
    await tap(t, 'menu-edit');
    await tap(t, 'plant-variety_id');
    await t.tap(find.text('None').last);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('plant-notes')), 'yellow leaves');
    await tap(t, 'plant-save');
    final (_, path, body) = api.calls.single;
    expect(path, '/v1/plants/pl1');
    expect(body, {'notes': 'yellow leaves', 'clear': ['variety_id'], 'version': 4});
    await tap(t, 'plant-menu');
    await tap(t, 'menu-delete');
    expect(find.textContaining('Its place is empty again'), findsOneWidget);
    await tap(t, 'confirm-ok');
    expect(api.calls.last, ('DELETE', '/v1/plants/pl1', null));
  });

  testWidgets('what was done to a lot: corrected, and a refusal is shown', (t) async {
    final api = _Api(refuse: ApiException('lot_used', 'The lot made here was already sold.'));
    var changed = 0;
    await pump(
      t,
      Scaffold(body: LotMoves(lot: const {'id': 'l1', 'unit': 'kg'}, onChanged: () => changed++)),
      [
        entityApiProvider.overrideWithValue(api),
        lotMovesProvider.overrideWith(
          (ref, id) async => [
            {'id': 'm1', 'kind': 'split', 'qty': 30, 'date': '2026-12-20', 'to_lot_code': 'L1-1', 'notes': ''},
            {'id': 'm2', 'kind': 'sale', 'qty': 5, 'date': '2026-12-21'},
          ],
        ),
      ],
    );
    expect(find.byKey(const Key('lot-move-sale')), findsNothing, reason: 'a sale changes on its own page');
    await tap(t, 'lot-move-menu-split');
    await tap(t, 'menu-edit');
    await t.enterText(find.byKey(const Key('lotmove-qty')), '40');
    await tap(t, 'lotmove-save');
    expect(api.calls.single.$2, '/v1/lots/l1/moves/m1');
    expect(api.calls.single.$3, {'qty': 40});
    expect(find.text('The lot made here was already sold.'), findsOneWidget);
    expect(changed, 0);
  });

  testWidgets('a sale return: filled in, refund kept as it was paid', (t) async {
    final repo = _Harvest();
    await pump(t, const SalePage(saleId: 's1'), [
      harvestRepositoryProvider.overrideWithValue(repo),
      entityApiProvider.overrideWithValue(_Api()),
    ]);
    await tap(t, 'return-menu-r1');
    await tap(t, 'menu-edit');
    expect(find.text('150'), findsWidgets);
    await t.enterText(find.byKey(const Key('return-qty')), '2');
    await t.enterText(find.byKey(const Key('return-credit')), '100');
    await tap(t, 'return-save');
    expect(repo.calls.single.$1, 'PATCH');
    expect(repo.calls.single.$2, '/v1/sales/s1/returns/r1');
    expect(repo.calls.single.$3, {'date': '2026-12-20', 'qty': 2, 'credit': 100, 'restock': true, 'reason': 'soft'});
  });

  testWidgets('goods received: the receipt opens as it is; an emptied line is taken off', (t) async {
    final api = _Api();
    final po = <String, dynamic>{
      'id': 'p1',
      'status': 'received',
      'lines': [
        {'id': 'a', 'item_name': 'Urea', 'qty': 100, 'unit': 'kg', 'received': 60, 'rejected': 0},
        {'id': 'b', 'item_name': 'DAP', 'qty': 50, 'unit': 'kg', 'received': 50, 'rejected': 0},
      ],
      'receipts': [
        {
          'id': 'g1',
          'no': 'GRN1',
          'date': '2026-12-10',
          'notes': 'ok',
          'lines': [
            {'purchase_line_id': 'a', 'item_name': 'Urea', 'qty_received': 60, 'qty_rejected': 0},
            {'purchase_line_id': 'b', 'item_name': 'DAP', 'qty_received': 50, 'qty_rejected': 2, 'reason': 'wet'},
          ],
          'review': {'id': 'vr1', 'quality': 4, 'version': 1},
        },
      ],
    };
    await pump(t, const PurchasePage(purchaseId: 'p1'), [
      entityApiProvider.overrideWithValue(api),
      procurementRowProvider.overrideWith((ref, path) async => po),
    ]);
    await tap(t, 'receipt-menu-GRN1');
    await tap(t, 'menu-edit');
    await t.enterText(find.byKey(const Key('grn-recv-0')), '');
    await tap(t, 'grn-save');
    expect(api.calls.single.$2, '/v1/purchases/p1/receipts/g1');
    expect(api.calls.single.$3, {
      'date': '2026-12-10',
      'lines': [
        {'purchase_line_id': 'b', 'qty_received': 50, 'qty_rejected': 2, 'reason': 'wet'},
      ],
      'notes': 'ok',
    });
    await tap(t, 'review-delete-GRN1');
    await tap(t, 'confirm-ok');
    expect(api.calls.last, ('DELETE', '/v1/vendor-reviews/vr1', null));
    expect(find.byKey(const Key('po-undo-receive')), findsNothing);
  });

  testWidgets('a purchase received in one go is taken back', (t) async {
    final api = _Api();
    await pump(t, const PurchasePage(purchaseId: 'p1'), [
      entityApiProvider.overrideWithValue(api),
      procurementRowProvider.overrideWith(
        (ref, path) async => {'id': 'p1', 'status': 'received', 'lines': <Object>[], 'receipts': <Object>[]},
      ),
    ]);
    await tap(t, 'po-undo-receive');
    await tap(t, 'confirm-ok');
    expect(api.calls.last, ('DELETE', '/v1/purchases/p1/receive', null));
  });

  testWidgets('typed weather: the whole day is sent; a forecast day has no menu', (t) async {
    final api = _Api();
    await pump(t, const AssetsPage(initialTab: 'weather'), [
      entityApiProvider.overrideWithValue(api),
      assetsRepositoryProvider.overrideWithValue(_Assets()),
    ]);
    expect(find.byKey(const Key('rain-menu-2026-12-05')), findsNothing);
    await tap(t, 'rain-menu-2026-12-06');
    await tap(t, 'menu-edit');
    await t.enterText(find.byKey(const Key('weather-rain_mm')), '12');
    await tap(t, 'weather-save');
    expect(api.calls.single.$2, '/v1/weather/w1');
    expect(api.calls.single.$3, {'rain_mm': 12, 'tmin': 20, 'tmax': null, 'rh': null, 'wind': null, 'notes': null, 'version': 2});
  });

  testWidgets('a manual journal: corrected with its party and memo kept, on an account made inactive since', (t) async {
    final repo = _Ledger();
    await pump(
      t,
      Consumer(
        builder: (c, ref, _) => Scaffold(
          body: TextButton(onPressed: () => showEntrySheet(c, ref, 'j1'), child: const Text('open')),
        ),
      ),
      [ledgerRepositoryProvider.overrideWithValue(repo), entityApiProvider.overrideWithValue(_Api())],
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('journal-reverse')), findsNothing, reason: 'edit and delete reverse it');
    await tap(t, 'journal-edit');
    await t.enterText(find.byKey(const Key('journal-debit-0')), '450');
    await t.enterText(find.byKey(const Key('journal-credit-1')), '450');
    await t.pumpAndSettle();
    await tap(t, 'journal-save');
    expect(repo.calls.single.$2, 'j1');
    expect(repo.calls.single.$3, {
      'date': '2026-12-01',
      'narration': 'Cash to bank',
      'lines': [
        {'account_id': 'a1', 'debit': 450, 'party_id': 'p1', 'memo': 'x'},
        {'account_id': 'a2', 'credit': 450},
      ],
    });
  });

  testWidgets('a loan payment: opens as it is, corrected, then deleted; the list is read again', (t) async {
    final repo = _Loans();
    await pump(t, const LoanPage(loanId: 'ln1'), [
      loansRepositoryProvider.overrideWithValue(repo),
      entityApiProvider.overrideWithValue(_Api()),
    ]);
    await tap(t, 'loanpay-menu-y1');
    await tap(t, 'menu-edit');
    await t.enterText(find.byKey(const Key('loanpay-amount')), '250');
    await tap(t, 'loanpay-save');
    expect(t.takeException(), isNull);
    expect(repo.edits, [('y1', 250.0, '2026-02-01', 'upi', false)]);
    final before = repo.loads;
    await tap(t, 'loanpay-menu-y1');
    await tap(t, 'menu-delete');
    await tap(t, 'loanpay-delete-confirm');
    expect(t.takeException(), isNull);
    expect(repo.edits.last, 'delete y1');
    expect(repo.loads, greaterThan(before));
  });

  test('sensor model spec lines keep words as words and round-trip', () {
    const m = {'key': 'stop', 'label': 'Stop, now', 'fport': 10, 'payload_hex': '00', 'safe': true, 'state': 0.5};
    expect(parseSpecLine(specLine(m)), m);
  });

  testWidgets('own names: a variety moves to another crop; delete refused while in use', (t) async {
    final api = _Api(refuse: ApiException('in_use', 'Still used by 2 plants.'));
    await pump(t, const NamesPage(), [entityApiProvider.overrideWithValue(api)]);
    await tap(t, 'name-menu-Kesar X');
    await tap(t, 'menu-edit');
    expect(find.byKey(const Key('name-kind')), findsNothing, reason: 'the type is fixed');
    expect(find.byKey(const Key('name-species_id')), findsNothing);
    await t.enterText(find.byKey(const Key('name-name')), 'Kesar');
    await tap(t, 'name-crop_id');
    await t.tap(find.text('Guava').last);
    await t.pumpAndSettle();
    await tap(t, 'name-save');
    expect(api.calls.single.$2, '/v1/catalog/n1');
    expect(api.calls.single.$3, {'name': 'Kesar', 'parent_id': 'c2', 'version': 5});
    ScaffoldMessenger.of(t.element(find.byType(NamesPage))).clearSnackBars();
    await t.pumpAndSettle();
    await tap(t, 'name-menu-Kesar X');
    await tap(t, 'menu-delete');
    await tap(t, 'confirm-ok');
    expect(find.text('Still used by 2 plants.'), findsOneWidget);
  });

  testWidgets('a task line opens with its values, also when its item is not in the list any more', (t) async {
    Map<String, dynamic>? line;
    await pump(
      t,
      Builder(
        builder: (c) => Scaffold(
          body: TextButton(
            onPressed: () async => line = await askLine(
              c,
              'inputs',
              items: [
                {'id': 'i2', 'name': 'DAP', 'unit': 'kg'},
              ],
              initial: {'item_id': 'i1', 'item_name': 'Urea', 'qty': 10, 'unit': 'kg'},
            ),
            child: const Text('open'),
          ),
        ),
      ),
      [],
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('Urea'), findsOneWidget);
    await t.enterText(find.byKey(const Key('line-qty')), '4');
    await tap(t, 'line-ok');
    expect(line?['item_id'], 'i1');
    expect(line?['qty'], 4);
    expect(line?['unit'], 'kg');
  });

  testWidgets('admin: a value in use offers to deactivate it; what the app needs has no Delete', (t) async {
    final repo = _Admin();
    await pump(t, const AdminPage(), [
      adminRepositoryProvider.overrideWithValue(repo),
      authControllerProvider.overrideWith(_Editor.new),
      entityApiProvider.overrideWithValue(_Api()),
    ]);
    await t.tap(find.widgetWithText(Tab, 'Lookups'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ChoiceChip, 'Skill'));
    await t.pumpAndSettle();
    await tap(t, 'value-menu-prune');
    expect(find.text('Delete'), findsNothing);
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    await tap(t, 'value-menu-graft');
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await tap(t, 'admin-delete-ok');
    expect(find.textContaining('Still used by 3 workers'), findsOneWidget);
    await tap(t, 'in-use-Deactivate');
    expect(repo.calls, ['delete v1', 'update v1 {active: false}']);
    // a list of ours can go, with its values
    await t.tap(find.widgetWithText(ChoiceChip, 'Colour'));
    await t.pumpAndSettle();
    await tap(t, 'list-menu');
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await tap(t, 'admin-delete-ok');
    expect(repo.calls.last, 'delete list colour');
  });
}
