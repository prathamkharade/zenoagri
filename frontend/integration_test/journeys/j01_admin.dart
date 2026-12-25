// Journey: platform admin (M0–M1). Admin signs in with TOTP, enrols two farms in the UI, the owner must change the
// temporary password; roles/members and cross-org 404 by API; a farmer's own pest stays private to its farm
// queue; a lookup value is added and renamed.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> adminJourney(WidgetTester t) async {
  expect(e2eTotpSecret, isNotEmpty, reason: 'pass --dart-define=E2E_TOTP_SECRET');
  final run = runId();
  final codeA = 'e2ea$run', codeB = 'e2eb$run';
  final pest = 'E2E weevil $run';
  await startApp();

  step('admin sign-in');
  await signIn(t, e2eAdminUser, e2eAdminPassword, totp: true);
  await openAdminPanel(t);

  step('enrol two farms');
  final (ownerA, tempA) = await enrolViaUi(t, codeA);
  expect(ownerA, '$codeA.owner');
  final (ownerB, tempB) = await enrolViaUi(t, codeB);
  await tapKey(t, const Key('admin-tab-settings')); // M15: the admin's own Settings tab, no gear to More
  await pumpUntil(t, find.byKey(const Key('demo-card'))); // moved here from Farms (on or off, the card shows)
  await signOutFromSettings(t);

  step('owner forced password change');
  await signIn(t, ownerA, tempA);
  await pumpUntil(t, find.text('Set your own password'));
  await typeInto(t, find.widgetWithText(TextField, 'Temporary or current password'), tempA);
  await typeInto(t, find.widgetWithText(TextField, 'New password'), e2eNewPassword);
  await typeInto(t, find.widgetWithText(TextField, 'Repeat new password'), e2eNewPassword);
  await t.tap(find.text('Save password'));
  await pumpUntil(t, find.text('More'));
  await settle(t); // Android animates the old page out: let the transition finish before checking it is gone
  expect(find.text('Set your own password'), findsNothing);
  expect(find.text('Admin panel'), findsNothing, reason: 'farmers never reach the admin panel');

  step('API role/member permissions');
  // [API] role without money/member rights → member is denied; other org's ids → 404
  final a = await Api.login(ownerA, e2eNewPassword);
  var (st, role) = await a.call('POST', '/v1/org/roles', {
    'name': 'Helper',
    'permissions': ['crops.view', 'catalog.view'],
    'see_money': false,
  });
  expect(st, 201, reason: '$role');
  final (stW, raviWorker) = await a.call('POST', '/v1/people', {'name': 'Ravi'});
  expect(stW, 201, reason: '$raviWorker');
  final (st2, mem) = await a.call('POST', '/v1/org/members', {
    'person_id': raviWorker['id'],
    'login': 'ravi',
    'role_id': role['id'],
    'age_confirmed': true,
  });
  expect(st2, 201, reason: '$mem');
  final memTemp = await Api.login('$codeA.ravi', mem['temporary_password'] as String);
  (st, _) = await memTemp.call('POST', '/v1/auth/password/change', {
    'current_password': mem['temporary_password'],
    'new_password': e2eNewPassword,
  });
  expect(st, 204);
  final ravi = await Api.login('$codeA.ravi', e2eNewPassword);
  final (_, acc) = await ravi.call('GET', '/v1/org/access');
  expect(acc['see_money'], false);
  (st, _) = await ravi.call('GET', '/v1/org/members');
  expect(st, 404, reason: 'a module without .view does not exist for the member');

  final bTemp = await Api.login(ownerB, tempB);
  (st, _) = await bTemp.call('POST', '/v1/auth/password/change', {
    'current_password': tempB,
    'new_password': e2eNewPassword,
  });
  expect(st, 204);
  final b = await Api.login(ownerB, e2eNewPassword);
  (st, _) = await b.call('GET', '/v1/org/roles/${role['id']}');
  expect(st, 404, reason: "another org's ids answer 404");

  step('API farmer adds a pest');
  final (st3, item) = await a.call('POST', '/v1/catalog', {
    'kind': 'pest',
    'name': pest,
    'attrs': {'crops': 'Neem'},
  });
  expect(st3, 201, reason: '$item');
  expect(item['status'], 'private');
  bool sees(Map<String, dynamic> page) => (page['items'] as List).any((x) => (x as Map)['id'] == item['id']);
  expect(sees((await a.call('GET', '/v1/catalog?q=${Uri.encodeQueryComponent(pest)}')).$2), isTrue);
  expect(sees((await b.call('GET', '/v1/catalog?q=${Uri.encodeQueryComponent(pest)}')).$2), isFalse);

  step('admin panel: a farm\'s own item is not in the catalogue');
  await t.tap(find.text('More').last);
  await signOutFromSettings(t);
  await signIn(t, e2eAdminUser, e2eAdminPassword, totp: true);
  await openAdminPanel(t);
  await t.tap(find.text('Catalogue'));
  await settle(t); // let the tab slide in before looking inside it
  await pumpUntil(t, find.textContaining('Banana'));
  await t.tap(find.widgetWithText(ChoiceChip, 'All'));
  await settle(t);
  expect(find.textContaining(pest), findsNothing);

  step('lookup add + rename UI');
  await t.tap(find.text('Lookups'));
  await settle(t);
  await pumpUntil(t, find.text('Choose a list to see and edit its values'));
  // the list chips scroll sideways (25+ lists): narrow them with the filter box first
  await t.enterText(find.widgetWithText(TextField, 'Filter lists'), 'Soil');
  await settle(t);
  await pumpUntil(t, find.widgetWithText(ChoiceChip, 'Soil type'));
  await t.tap(find.widgetWithText(ChoiceChip, 'Soil type'));
  await settle(t);
  await noSnackBar(t); // the outer page's snackbar covers this tab's add button
  await t.tap(find.byTooltip('Add value'));
  await pumpUntil(t, find.widgetWithText(TextField, 'Code (never changes)'));
  await typeInto(t, find.widgetWithText(TextField, 'Code (never changes)'), 'e2e$run');
  await typeInto(t, find.widgetWithText(TextField, 'English label'), 'E2E soil $run');
  await t.tap(find.text('Save'));
  // New values go to the end of the list; earlier runs make it longer than the screen, so scroll to it.
  await settle(t);
  for (var i = 0; i < 30 && find.textContaining('E2E soil $run').evaluate().isEmpty; i++) {
    await t.drag(find.byType(ListView).last, const Offset(0, -300));
    await settle(t);
  }
  await t.drag(find.byType(ListView).last, const Offset(0, -300)); // past the add button (list has bottom padding)
  await settle(t);
  await pumpUntil(t, find.textContaining('E2E soil $run'));
  final row = find.ancestor(of: find.textContaining('E2E soil $run'), matching: find.byType(ListTile)).first;
  final menu = find.descendant(of: row, matching: find.byType(PopupMenuButton<String>));
  await t.ensureVisible(menu);
  await settle(t);
  for (var i = 0; i < 3 && find.text('Rename').evaluate().isEmpty; i++) {
    await t.tap(menu, warnIfMissed: false);
    await t.pump(const Duration(seconds: 1));
    await settle(t);
  }
  await pumpUntil(t, find.text('Rename'));
  await t.tap(find.text('Rename'));
  await pumpUntil(t, find.widgetWithText(TextField, 'English label'));
  await typeInto(t, find.widgetWithText(TextField, 'English label'), 'E2E renamed $run');
  await t.tap(find.text('Save'));
  await pumpUntil(t, find.text('Renamed everywhere'));
  final (_, soil) = await a.call('GET', '/v1/ref/lookups/soil_type');
  final v = (soil['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['code'] == 'e2e$run');
  expect((v['labels'] as Map)['en'], 'E2E renamed $run');

  step('admin UI: a value in use offers to deactivate it; free again, it is deleted (M16)');
  final (stC, cat) = await (await Api.loginAdmin()).call('POST', '/v1/admin/lookups/item_category/values', {
    'code': 'e2e$run',
    'labels': {'en': 'E2E rope $run'},
  });
  expect(stC, 201, reason: '$cat');
  final farmer = await newOrg('e2euse');
  final rope = await farmer.post('/v1/items', {'name': 'Rope $run', 'category': cat['id'], 'unit': 'pcs'});
  await noSnackBar(t);
  await t.enterText(find.widgetWithText(TextField, 'Filter lists'), 'Item cat');
  await settle(t);
  await pumpUntil(t, find.widgetWithText(ChoiceChip, 'Item category'));
  await t.tap(find.widgetWithText(ChoiceChip, 'Item category'));
  await settle(t);
  Future<void> askDelete() async {
    final m = find.byKey(Key('value-menu-e2e$run'));
    await scrollTo(t, m);
    await t.drag(find.byType(ListView).last, const Offset(0, -300)); // past the add button
    await settle(t);
    await t.tap(m);
    await settle(t);
    await t.tap(find.text('Delete').last);
    await tapKey(t, const Key('admin-delete-ok'));
  }

  await askDelete();
  await pumpUntil(t, find.byKey(const Key('in-use-Deactivate')));
  expect(find.textContaining('1 store items'), findsOneWidget);
  await tapKey(t, const Key('in-use-Deactivate'));
  await pumpUntil(t, find.textContaining('e2e$run · inactive'));
  // an item deleted by its farm still names its category: only a value nothing names can go
  final others = (await farmer.get('/v1/ref/lookups/item_category'))['items'] as List;
  final (stI, _) = await farmer.api.call('PATCH', '/v1/items/${rope['id']}', {
    'category': (others.first as Map)['id'],
    'version': rope['version'],
  });
  expect(stI, 200);
  await askDelete();
  await pumpUntil(t, find.text('Deleted'));
  final (_, cats) = await a.call('GET', '/v1/ref/lookups/item_category');
  expect((cats['items'] as List).where((x) => (x as Map)['code'] == 'e2e$run'), isEmpty);
}
