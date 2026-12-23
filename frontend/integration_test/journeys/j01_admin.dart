// Journey: platform admin (M0–M1). Admin signs in with TOTP, enrols two farms in the UI, the owner must change the
// temporary password; roles/members and cross-org 404 by API; a farmer's pesticide is approved in the catalogue
// queue; a lookup value is added and renamed.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> adminJourney(WidgetTester t) async {
  expect(e2eTotpSecret, isNotEmpty, reason: 'pass --dart-define=E2E_TOTP_SECRET');
  final run = runId();
  final codeA = 'e2ea$run', codeB = 'e2eb$run';
  final pesticide = 'E2E Neem $run';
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
  final (st2, mem) = await a.call('POST', '/v1/org/members', {
    'name': 'Ravi',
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

  step('API farmer adds pesticide');
  final (st3, item) = await a.call('POST', '/v1/catalog', {
    'kind': 'pesticide',
    'name': pesticide,
    'attrs': {'active_ingredient': 'Azadirachtin', 'phi_days': 3},
  });
  expect(st3, 201, reason: '$item');
  expect(item['status'], 'pending');
  bool sees(Map<String, dynamic> page) => (page['items'] as List).any((x) => (x as Map)['id'] == item['id']);
  expect(sees((await a.call('GET', '/v1/catalog?q=${Uri.encodeQueryComponent(pesticide)}')).$2), isTrue);
  expect(sees((await b.call('GET', '/v1/catalog?q=${Uri.encodeQueryComponent(pesticide)}')).$2), isFalse);

  step('admin approves in catalogue UI');
  await t.tap(find.text('More').last);
  await signOutFromSettings(t);
  await signIn(t, e2eAdminUser, e2eAdminPassword, totp: true);
  await openAdminPanel(t);
  await t.tap(find.text('Catalogue'));
  await settle(t); // let the tab slide in before tapping inside it
  await pumpUntil(t, find.textContaining(pesticide));
  await tapMenu(t, pesticide, 'Actions', 'Approve');
  await pumpUntil(t, find.text('Approved'));

  step('API second org sees item');
  expect(sees((await b.call('GET', '/v1/catalog?q=${Uri.encodeQueryComponent(pesticide)}')).$2), isTrue);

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
}
