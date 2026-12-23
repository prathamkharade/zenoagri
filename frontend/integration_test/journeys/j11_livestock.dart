// Journey: livestock (M12). The module switched on in settings; a herd in the UI; 1,200 hens in one go; two moved;
// the flock vaccinated; a weighing edited and deleted; a hen sold; a cow treated from stock (milk withdrawal), bred,
// calved, sold inside the meat withdrawal with a reason; Due tab; a milking session keeps the withheld cow out of
// the lot; a cow sold through sales; feed from stock and feed cost per litre; grazing; a ration; a collar and its
// heat alert; the module off again keeps every row.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> livestockJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org with a farm on the large plan (API)');
  final o = await newOrg('e2eliv');
  final a = o.api;
  await o.post('/v1/farms', {'name': 'Home $run'});
  await o.setPlan('large');
  final (_, models) = await a.call('GET', '/v1/sensor-models');
  String modelId(String code) =>
      (models['items'] as List).cast<Map<String, dynamic>>().singleWhere((m) => m['code'] == code)['id'] as String;
  await startAs(t, o.owner);

  step('settings UI: switch livestock on');
  expect(find.byIcon(Icons.pets_outlined), findsNothing, reason: 'Animals tab hidden while the module is off');
  await openMore(t, 'more-farm-settings', const Key('settings-module-livestock'));
  await scrollTo(t, find.byKey(const Key('settings-module-livestock')));
  await t.tap(find.byKey(const Key('settings-module-livestock')));
  await settle(t);
  await scrollTo(t, find.byKey(const Key('settings-save')));
  await t.tap(find.byKey(const Key('settings-save')));
  await pumpUntil(t, find.byIcon(Icons.pets_outlined));
  await settle(t);

  Future<void> goAnimals() async {
    await goTab(t, 'More'); // leaves any open page; then the Animals tab (its label is also an inner tab)
    await t.tap(find.byIcon(Icons.pets_outlined));
    await pumpUntil(t, find.byKey(const Key('tab-groups')));
    await settle(t);
  }

  Future<void> pick(String field, String option) async {
    await scrollTo(t, find.byKey(Key(field)));
    await t.tap(find.byKey(Key(field)));
    await settle(t);
    await t.tap(find.text(option).last);
    await settle(t);
  }

  step('livestock UI: add a herd');
  final (_, farmsLs) = await a.call('GET', '/v1/farms?sort=name');
  final lsFarm = (farmsLs['items'] as List).first as Map;
  await goAnimals();
  await t.tap(find.byKey(const Key('tab-groups')));
  await pumpUntil(t, find.byKey(const Key('livestock-add-group')));
  await settle(t);
  await t.tap(find.byKey(const Key('livestock-add-group')));
  await pumpUntil(t, find.byKey(const Key('group-form-name')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('group-form-name')), 'Herd $run');
  await pick('group-form-species_id', 'Cattle');
  await pick('group-form-farm_id', '${lsFarm['name']}');
  await scrollTo(t, find.byKey(const Key('group-form-save')));
  await t.tap(find.byKey(const Key('group-form-save')));
  await pumpUntil(t, find.text('Herd $run'));
  final herdLs = await pollApi(t, a, 
    '/v1/animal-groups?q=${Uri.encodeQueryComponent('Herd $run')}',
    (o) => (o['items'] as List).isNotEmpty,
    'herd',
  ).then((o) => (o['items'] as List).single as Map);

  step('livestock UI: add 1,200 hens in one go');
  final (_, poultryLs) = await a.call('GET', '/v1/catalog?filter[kind]=species&q=Poultry');
  final (stFlock, flockLs) = await a.call('POST', '/v1/animal-groups', {
    'farm_id': lsFarm['id'],
    'kind': 'flock',
    'name': 'Layers $run',
    'species_id': ((poultryLs['items'] as List).first as Map)['id'],
  });
  expect(stFlock, 201, reason: '$flockLs');
  unawaited(GoRouter.of(t.element(find.byKey(const Key('tab-groups')))).push('/livestock/group/${flockLs['id']}'));
  await pumpUntil(t, find.byKey(const Key('group-add-several')));
  await settle(t);
  await t.tap(find.byKey(const Key('group-add-several')));
  await pumpUntil(t, find.byKey(const Key('bulk-prefix')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('bulk-prefix')), 'H$run-');
  await typeInto(t, find.byKey(const Key('bulk-count')), '1200');
  await pumpUntil(t, find.text('Tags H$run-0001 to H$run-1200'));
  await t.tap(find.byKey(const Key('bulk-save')));
  await pollApi(t, a, '/v1/animal-groups/${flockLs['id']}', (o) => o['animal_count'] == 1200, '1,200 hens');
  await pumpUntil(t, find.textContaining('H$run-0001'));
  await settle(t);
  final (_, firstHens) = await a.call('GET', '/v1/animals?filter[group_id]=${flockLs['id']}&sort=tag&limit=3');
  final henIds = [for (final h in firstHens['items'] as List) (h as Map)['id'] as String];
  expect([for (final h in firstHens['items'] as List) (h as Map)['tag']], ['H$run-0001', 'H$run-0002', 'H$run-0003']);

  step('livestock UI: select two hens, move them to the herd');
  await noSnackBar(t);
  await t.longPress(find.textContaining('H$run-0001'));
  await settle(t);
  await t.tap(find.byKey(Key('select-${henIds[1]}')));
  await settle(t);
  expect(find.text('2 selected'), findsOneWidget);
  await t.tap(find.byKey(const Key('bulk-move')));
  await pumpUntil(t, find.byKey(const Key('move-form-to_group_id')));
  await settle(t);
  await pick('move-form-to_group_id', 'Herd $run');
  await t.tap(find.byKey(const Key('move-form-save')));
  await pollApi(t, a, '/v1/animal-groups/${flockLs['id']}', (o) => o['animal_count'] == 1198, 'two hens moved out');
  await pollApi(t, a, '/v1/animal-groups/${herdLs['id']}', (o) => o['animal_count'] == 2, 'two hens in the herd');

  step('livestock UI: vaccinate the whole flock');
  await noSnackBar(t);
  await pumpUntil(t, find.textContaining('H$run-0003'));
  await settle(t);
  await t.longPress(find.textContaining('H$run-0003'));
  await settle(t);
  await t.tap(find.byKey(const Key('select-all')));
  await settle(t);
  expect(find.text('1198 selected'), findsOneWidget);
  await t.tap(find.byKey(const Key('bulk-record')));
  await pumpUntil(t, find.byKey(const Key('bulk-event-form-kind')));
  await settle(t);
  await pick('bulk-event-form-kind', 'Vaccination');
  await scrollTo(t, find.byKey(const Key('bulk-event-form-notes')));
  await typeInto(t, find.byKey(const Key('bulk-event-form-notes')), 'Ranikhet $run');
  await scrollTo(t, find.byKey(const Key('bulk-event-form-save')));
  await t.tap(find.byKey(const Key('bulk-event-form-save')));
  await pollApi(t, a, 
    '/v1/animal-events?filter[animal_id]=${henIds[2]}&filter[kind]=vaccination',
    (o) => (o['items'] as List).isNotEmpty,
    'vaccinations',
  );
  final (_, v3) = await a.call('GET', '/v1/animal-events?filter[animal_id]=${henIds[2]}&filter[kind]=vaccination');
  expect((v3['items'] as List).length, 1, reason: 'every hen still in the flock got one');
  final (_, v1) = await a.call('GET', '/v1/animal-events?filter[animal_id]=${henIds[0]}&filter[kind]=vaccination');
  expect(v1['items'], isEmpty, reason: 'the hens moved to the herd were not in the selection');

  step('livestock UI: weigh a hen, edit the weighing, delete it');
  final henId = henIds[2];
  unawaited(GoRouter.of(t.element(find.byType(Scaffold).last)).push('/livestock/animal/$henId'));
  await pumpUntil(t, find.byKey(const Key('animal-record')));
  await settle(t);
  await noSnackBar(t); // "1198 animals updated" sits over the Record button
  await t.tap(find.byKey(const Key('animal-record')));
  await pumpUntil(t, find.byKey(const Key('event-form-kind')));
  await settle(t);
  await pick('event-form-kind', 'Weight');
  await typeInto(t, find.byKey(const Key('event-form-weight_kg')), '2.1');
  await scrollTo(t, find.byKey(const Key('event-form-save')));
  await t.tap(find.byKey(const Key('event-form-save')));
  await pollApi(t, a, '/v1/animals/$henId', (o) => o['last_weight_kg'] == 2.1, 'weight 2.1');
  final (_, wEvents) = await a.call('GET', '/v1/animal-events?filter[animal_id]=$henId&filter[kind]=weight');
  final weighing = (wEvents['items'] as List).single as Map;
  await settle(t); // the history sits below the numbers and buttons (M12-B5): scroll to the new row
  await scrollTo(t, find.byKey(Key('event-${weighing['id']}')));
  await t.tap(find.byKey(Key('event-${weighing['id']}')));
  await pumpUntil(t, find.byKey(const Key('event-edit-weight_kg')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('event-edit-weight_kg')), '2.3');
  await t.tap(find.byKey(const Key('event-edit-save')));
  await pollApi(t, a, '/v1/animals/$henId', (o) => o['last_weight_kg'] == 2.3, 'edited weight 2.3');
  await noSnackBar(t);
  await scrollTo(t, find.byKey(Key('event-${weighing['id']}')));
  await t.tap(find.byKey(Key('event-${weighing['id']}')));
  await pumpUntil(t, find.byKey(const Key('event-edit-delete')));
  await settle(t);
  await scrollTo(t, find.byKey(const Key('event-edit-delete')));
  await t.tap(find.byKey(const Key('event-edit-delete')));
  await pumpUntil(t, find.byKey(const Key('event-edit-delete-yes')));
  await t.tap(find.byKey(const Key('event-edit-delete-yes')));
  await pollApi(t, a, '/v1/animals/$henId', (o) => o['last_weight_kg'] == null, 'weighing deleted: no weight again');

  step('livestock UI: the hen is sold');
  await noSnackBar(t);
  await scrollTo(t, find.byKey(const Key('animal-exit')));
  await t.tap(find.byKey(const Key('animal-exit')));
  await pumpUntil(t, find.byKey(const Key('exit-form-save')));
  await settle(t);
  await t.tap(find.byKey(const Key('exit-form-save')));
  await pollApi(t, a, '/v1/animals/$henId', (o) => o['status'] == 'sold' && o['exit_on'] != null, 'sold');

  // ---- M12-B2 health & breeding
  step('livestock UI: treat a cow with a 3-day milk withdrawal (drug from stock)');
  final (_, cattleLs) = await a.call('GET', '/v1/catalog?filter[kind]=species&q=Cattle');
  final (_, catVet) = await a.call('GET', '/v1/ref/lookups/item_category');
  final vetCat = (catVet['items'] as List).cast<Map<String, dynamic>>().firstWhere((v) => v['code'] == 'vet_medicine');
  final (stDrug, drugLs) = await a.call('POST', '/v1/items', {
    'name': 'Oxytet $run',
    'category': vetCat['id'],
    'unit': 'ml',
    'milk_withdrawal_days': 3,
    'meat_withdrawal_days': 21,
  });
  expect(stDrug, 201, reason: '$drugLs');
  expect((await a.call('POST', '/v1/stock-moves', {'item_id': drugLs['id'], 'kind': 'purchase_in', 'qty': 100})).$1, 201);
  final (stCow, cowLs) = await a.call('POST', '/v1/animals', {
    'group_id': herdLs['id'],
    'species_id': ((cattleLs['items'] as List).first as Map)['id'],
    'tag': 'COW$run',
    'sex': 'f',
  });
  expect(stCow, 201, reason: '$cowLs');
  final cowId = cowLs['id'] as String;
  await noSnackBar(t);
  unawaited(GoRouter.of(t.element(find.byType(Scaffold).last)).push('/livestock/animal/$cowId'));
  await pumpUntil(t, find.byKey(const Key('animal-health')));
  await settle(t);
  await t.tap(find.byKey(const Key('animal-health')));
  await pumpUntil(t, find.byKey(const Key('health-form-item_id')));
  await settle(t);
  await pick('health-form-item_id', 'Oxytet $run (ml)');
  await scrollTo(t, find.byKey(const Key('health-form-qty')));
  await typeInto(t, find.byKey(const Key('health-form-qty')), '10');
  await scrollTo(t, find.byKey(const Key('health-form-save')));
  await t.tap(find.byKey(const Key('health-form-save')));
  final treatEv = await pollApi(t, a, 
    '/v1/animal-events?filter[animal_id]=$cowId&filter[kind]=treatment',
    (o) => (o['items'] as List).isNotEmpty,
    'treatment',
  ).then((o) => (o['items'] as List).single as Map);
  final cowNow = await pollApi(t, a, '/v1/animals/$cowId', (o) => o['milk_withheld'] != null, 'milk withheld');
  expect(cowNow['milk_withheld'], treatEv['withdrawal_milk_until']);
  expect(DateTime.parse('${treatEv['withdrawal_milk_until']}').difference(DateTime.parse('${treatEv['date']}')).inDays, 3);
  expect((await a.call('GET', '/v1/items/${drugLs['id']}')).$2['balance'], 90, reason: '10 ml issued');
  await pumpUntil(t, find.byKey(const Key('withheld-milk_withheld')));

  step('livestock UI: service, pregnancy check, birth creates the calf with its dam');
  Future<void> breed(String kind, String prefix) async {
    await noSnackBar(t);
    await scrollTo(t, find.byKey(const Key('animal-breeding')));
    await t.tap(find.byKey(const Key('animal-breeding')));
    await pumpUntil(t, find.byKey(Key('breed-$kind')));
    await settle(t);
    await t.tap(find.byKey(Key('breed-$kind')));
    await pumpUntil(t, find.byKey(Key('$prefix-date')));
    await settle(t);
  }

  await breed('service', 'service-form');
  await scrollTo(t, find.byKey(const Key('service-form-sire_text')));
  await typeInto(t, find.byKey(const Key('service-form-sire_text')), 'HF-778');
  await scrollTo(t, find.byKey(const Key('service-form-save')));
  await t.tap(find.byKey(const Key('service-form-save')));
  await pollApi(t, a, 
    '/v1/animal-events?filter[animal_id]=$cowId&filter[kind]=service',
    (o) => (o['items'] as List).isNotEmpty && ((o['items'] as List).first as Map)['expected_on'] != null,
    'service with expected birth',
  );
  await breed('pregnancy_check', 'pc-form');
  await scrollTo(t, find.byKey(const Key('pc-form-save')));
  await t.tap(find.byKey(const Key('pc-form-save')));
  await pollApi(t, a, '/v1/animals/$cowId', (o) => o['status'] == 'pregnant' && o['expected_birth_on'] != null, 'pregnant');
  await breed('birth', 'birth-form');
  await scrollTo(t, find.byKey(const Key('birth-form-tag1')));
  await typeInto(t, find.byKey(const Key('birth-form-tag1')), 'CALF$run');
  await scrollTo(t, find.byKey(const Key('birth-form-save')));
  await t.tap(find.byKey(const Key('birth-form-save')));
  final calfLs = await pollApi(t, a, 
    '/v1/animals?q=CALF$run',
    (o) => (o['items'] as List).isNotEmpty,
    'calf created',
  ).then((o) => (o['items'] as List).single as Map);
  expect(calfLs['dam_id'], cowId);
  expect(calfLs['sire_text'], 'HF-778');
  expect(calfLs['group_id'], herdLs['id']);
  await pollApi(t, a, '/v1/animals/$cowId', (o) => o['status'] == 'active' && o['expected_birth_on'] == null, 'calved');

  step('livestock UI: selling the cow inside the meat withdrawal asks for a reason');
  await noSnackBar(t);
  await scrollTo(t, find.byKey(const Key('animal-exit')));
  await t.tap(find.byKey(const Key('animal-exit')));
  await pumpUntil(t, find.byKey(const Key('exit-form-save')));
  await settle(t);
  await t.tap(find.byKey(const Key('exit-form-save')));
  await pumpUntil(t, find.byKey(const Key('withdrawal-reason')));
  await typeInto(t, find.byKey(const Key('withdrawal-reason')), 'Vet advised, not for food $run');
  await t.tap(find.byKey(const Key('withdrawal-reason-save')));
  await pollApi(t, a, 
    '/v1/animals/$cowId',
    (o) => o['status'] == 'sold' && o['withdrawal_override'] == 'Vet advised, not for food $run',
    'sold with a reason',
  );

  step('livestock UI: Due tab lists an overdue vaccination');
  final (stVac, vacLs) = await a.call('POST', '/v1/animal-events', {
    'animal_id': calfLs['id'],
    'kind': 'vaccination',
    'date': '2026-01-01',
    'next_due_on': '2026-01-02',
  });
  expect(stVac, 201, reason: '$vacLs');
  await goAnimals();
  await t.ensureVisible(find.byKey(const Key('tab-due')));
  await t.pumpAndSettle();
  await t.tap(find.byKey(const Key('tab-due')));
  await pumpUntil(t, find.byKey(Key('due-${vacLs['id']}')));

  // ===== M12-B3: production and selling animals through sales
  step('livestock UI: milking session; the treated cow is withheld and kept out of the day\'s lot');
  final cattleId = ((cattleLs['items'] as List).first as Map)['id'];
  final (_, milkA) = await a.call('POST', '/v1/animals', {
    'group_id': herdLs['id'], 'species_id': cattleId, 'tag': 'MA$run', 'sex': 'f'});
  final (_, milkB) = await a.call('POST', '/v1/animals', {
    'group_id': herdLs['id'], 'species_id': cattleId, 'tag': 'MB$run', 'sex': 'f'});
  expect((await a.call('POST', '/v1/animal-events', {
    'animal_id': milkB['id'], 'kind': 'treatment', 'measures': {'milk_withdrawal_days': 3}})).$1, 201);
  await noSnackBar(t);
  unawaited(GoRouter.of(t.element(find.byType(Scaffold).last)).push('/livestock/group/${herdLs['id']}/session'));
  await pumpUntil(t, find.byKey(const Key('session-am')));
  await settle(t);
  await t.tap(find.byKey(const Key('session-am')));
  await pumpUntil(t, find.byKey(Key('qty-${milkA['id']}')));
  await settle(t);
  await scrollTo(t, find.byKey(Key('qty-${milkA['id']}')));
  await typeInto(t, find.byKey(Key('qty-${milkA['id']}')), '9.5');
  await scrollTo(t, find.byKey(Key('qty-${milkB['id']}')));
  await typeInto(t, find.byKey(Key('qty-${milkB['id']}')), '6');
  await t.tap(find.byKey(const Key('session-save')));
  // the screen closes itself once saved: wait, so the next push is not the route it pops
  for (var i = 0; i < 100 && find.byKey(const Key('session-save')).evaluate().isNotEmpty; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
  expect(find.byKey(const Key('session-save')), findsNothing);
  final milkLot = await pollApi(t, a, 
    '/v1/lots?filter[product]=milk&filter[animal_group_id]=${herdLs['id']}',
    (o) => (o['items'] as List).isNotEmpty,
    'daily milk lot',
  ).then((o) => (o['items'] as List).single as Map);
  expect(milkLot['qty'], 9.5, reason: 'MB$run is in withdrawal: her 6 l are withheld');
  final (_, recsB) = await a.call('GET', '/v1/production-records?filter[animal_id]=${milkB['id']}');
  expect(((recsB['items'] as List).single as Map)['withheld'], true);
  // the Outbox replaying the same session records nothing twice
  final (_, recsA) = await a.call('GET', '/v1/production-records?filter[animal_id]=${milkA['id']}');
  final recA = (recsA['items'] as List).single as Map;
  final (stReplay, replay) = await a.call('POST', '/v1/production-bulk', {
    'date': recA['date'], 'session': 'am', 'product': 'milk', 'unit': 'l',
    'rows': [{'animal_id': milkA['id'], 'qty': 9.5}, {'animal_id': milkB['id'], 'qty': 6}]});
  expect(stReplay, 200, reason: '$replay');
  expect(replay['unchanged'], 2);
  // the day's lot sells through the usual sales
  final (stMilkSale, milkSale) = await a.call('POST', '/v1/sales', {
    'lines': [{'lot_id': milkLot['id'], 'qty': 9.5, 'price': 40}]});
  expect(stMilkSale, 201, reason: '$milkSale');
  expect((await a.call('GET', '/v1/lots/${milkLot['id']}')).$2['status'], 'sold');

  step('livestock UI: sell a cow from the group through sales');
  await noSnackBar(t);
  unawaited(GoRouter.of(t.element(find.byType(Scaffold).last)).push('/livestock/group/${herdLs['id']}'));
  await pumpUntil(t, find.textContaining('MA$run'));
  await settle(t);
  await scrollTo(t, find.textContaining('MA$run'));
  FocusManager.instance.primaryFocus?.unfocus(); // the session screen's keyboard would cover the selection bar
  await settle(t);
  await t.longPress(find.textContaining('MA$run'));
  await pumpUntil(t, find.byKey(const Key('bulk-sell')));
  await settle(t);
  expect(find.byKey(const Key('bulk-sell')).hitTestable(), findsOneWidget);
  await t.tap(find.byKey(const Key('bulk-sell')));
  await pumpUntil(t, find.byKey(const Key('sell-form-price')));
  await settle(t);
  await scrollTo(t, find.byKey(const Key('sell-form-price')));
  await typeInto(t, find.byKey(const Key('sell-form-price')), '52000');
  await scrollTo(t, find.byKey(const Key('sell-form-save')));
  await t.tap(find.byKey(const Key('sell-form-save')));
  final soldA = await pollApi(t, a, '/v1/animals/${milkA['id']}', (o) => o['status'] == 'sold' && o['exit_sale_id'] != null, 'cow sold');
  expect((await a.call('GET', '/v1/sales/${soldA['exit_sale_id']}')).$2['total'], 52000);

  // ===== M12-B4: feed, fodder & grazing
  step('livestock UI: give feed on the herd\'s Feed tab: issued from stock, feed cost per litre');
  final feedCat = (catVet['items'] as List).cast<Map<String, dynamic>>().firstWhere((v) => v['code'] == 'feed');
  final (stFeed, feedLs) = await a.call('POST', '/v1/items', {'name': 'Dairy feed $run', 'category': feedCat['id'], 'unit': 'kg'});
  expect(stFeed, 201, reason: '$feedLs');
  expect((await a.call('POST', '/v1/stock-moves',
      {'item_id': feedLs['id'], 'kind': 'purchase_in', 'qty': 100, 'unit_cost': 30})).$1, 201);
  await noSnackBar(t);
  unawaited(GoRouter.of(t.element(find.byType(Scaffold).last)).push('/livestock/group/${herdLs['id']}'));
  await pumpUntil(t, find.byKey(const Key('group-tab-feed')));
  await settle(t);
  await t.ensureVisible(find.byKey(const Key('group-tab-feed')));
  await settle(t);
  await t.tap(find.byKey(const Key('group-tab-feed')));
  await pumpUntil(t, find.byKey(const Key('group-feed')));
  await settle(t);
  await t.tap(find.byKey(const Key('group-feed')));
  await pumpUntil(t, find.byKey(const Key('feed-form-item_1')));
  await settle(t);
  await pick('feed-form-item_1', 'Dairy feed $run (kg)');
  await scrollTo(t, find.byKey(const Key('feed-form-qty_1')));
  await typeInto(t, find.byKey(const Key('feed-form-qty_1')), '10');
  await scrollTo(t, find.byKey(const Key('feed-form-save')));
  await t.tap(find.byKey(const Key('feed-form-save')));
  await pollApi(t, a, '/v1/items/${feedLs['id']}', (o) => o['balance'] == 90, '10 kg feed issued');
  final feedM = await pollApi(t, a, '/v1/insights/animal-groups/${herdLs['id']}', (o) => true, 'feed metrics');
  final perL = (feedM['metrics'] as List).cast<Map<String, dynamic>>().firstWhere((m) => m['key'] == 'feed_cost_per_litre');
  expect(perL['value'], isNotNull, reason: '300 of feed over the herd\'s milk: $perL');
  await pumpUntil(t, find.byKey(const Key('metric-feed_cost_per_litre')));
  expect(find.descendant(of: find.byKey(const Key('metric-feed_cost_per_litre')), matching: find.text('—')), findsNothing);

  step('livestock UI: move the herd to a pasture; the Pastures tab shows it grazed');
  final (_, ftypes) = await a.call('GET', '/v1/ref/lookups/feature_type');
  final pastureType = (ftypes['items'] as List).cast<Map<String, dynamic>>().firstWhere((v) => v['code'] == 'pasture');
  final (stPast, pastLs) = await a.call('POST', '/v1/features',
      {'farm_id': herdLs['farm_id'], 'type': pastureType['id'], 'name': 'Pasture $run'});
  expect(stPast, 201, reason: '$pastLs');
  await scrollTo(t, find.byKey(const Key('group-graze')));
  await t.tap(find.byKey(const Key('group-graze')));
  await pumpUntil(t, find.byKey(const Key('graze-form-place')));
  await settle(t);
  await pick('graze-form-place', 'Pasture $run');
  await scrollTo(t, find.byKey(const Key('graze-form-save')));
  await t.tap(find.byKey(const Key('graze-form-save')));
  final moves = await pollApi(t, a, '/v1/grazing-moves?filter[group_id]=${herdLs['id']}&filter[open]=true',
      (o) => (o['items'] as List).isNotEmpty, 'herd on the pasture');
  expect(((moves['items'] as List).single as Map)['feature_id'], pastLs['id']);
  await goAnimals();
  await t.ensureVisible(find.byKey(const Key('tab-pastures')));
  await settle(t);
  await t.tap(find.byKey(const Key('tab-pastures')));
  await pumpUntil(t, find.byKey(Key('pasture-${pastLs['id']}')));
  expect(find.descendant(of: find.byKey(Key('pasture-${pastLs['id']}')), matching: find.textContaining('Herd $run')),
      findsOneWidget);

  // ===== M12-B6: the last livestock forms without a device step: a daily ration, taking the herd off the pasture.
  step('livestock UI: add a daily ration and take the herd off the pasture');
  unawaited(GoRouter.of(t.element(find.byType(Scaffold).last)).push('/livestock/group/${herdLs['id']}'));
  await pumpUntil(t, find.byKey(const Key('group-tab-feed')));
  await settle(t);
  await t.ensureVisible(find.byKey(const Key('group-tab-feed')));
  await settle(t);
  await t.tap(find.byKey(const Key('group-tab-feed')));
  await pumpUntil(t, find.byKey(const Key('group-ration')));
  await settle(t);
  await t.tap(find.byKey(const Key('group-ration')));
  await pumpUntil(t, find.byKey(const Key('ration-form-title')));
  await settle(t);
  await typeInto(t, find.byKey(const Key('ration-form-title')), 'Ration $run');
  await pick('ration-form-item_1', 'Dairy feed $run (kg)');
  await scrollTo(t, find.byKey(const Key('ration-form-qty_1')));
  await typeInto(t, find.byKey(const Key('ration-form-qty_1')), '2');
  await scrollTo(t, find.byKey(const Key('ration-form-save')));
  await t.tap(find.byKey(const Key('ration-form-save')));
  final rations = await pollApi(t, a, '/v1/schedules?limit=200',
      (o) => (o['items'] as List).any((x) => x['title'] == 'Ration $run'), 'ration saved');
  final ration = (rations['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['title'] == 'Ration $run');
  expect(ration['animal_group_id'], herdLs['id']);
  await settle(t);
  await scrollTo(t, find.byKey(Key('ration-${ration['id']}'))); // the Feed tab is a lazy list: below the fold on a phone
  final feedList = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).last;
  await t.drag(feedList, const Offset(0, 3000)); // back up: grazing sits above the rations
  await settle(t);
  final openMove = ((moves['items'] as List).single as Map)['id'];
  await scrollTo(t, find.byKey(Key('graze-out-$openMove')));
  await t.tap(find.byKey(Key('graze-out-$openMove')));
  await pollApi(t, a, '/v1/grazing-moves?filter[group_id]=${herdLs['id']}&filter[open]=true',
      (o) => (o['items'] as List).isEmpty, 'herd taken off the pasture');

  // ===== M12-B5: a collar on a cow (UI), a calm baseline and a heat spike through ingest, the worker's
  // sensors.alerts job opens collar_heat, and the alert opens her page with her numbers.
  step('livestock UI: put a collar on a cow; her numbers card shows');
  final (stHc, heatCow) = await a.call('POST', '/v1/animals', {
    'group_id': herdLs['id'],
    'species_id': ((cattleLs['items'] as List).first as Map)['id'],
    'tag': 'HEAT$run',
    'sex': 'f',
  });
  expect(stHc, 201, reason: '$heatCow');
  final (stCol, collar) = await a.call('POST', '/v1/devices', {
    'model_id': modelId('livestock_collar'),
    'ext_id': 'c84041${run.toString().padLeft(10, '0')}',
    'name': 'Collar $run',
  });
  expect(stCol, 201, reason: '$collar');
  await noSnackBar(t);
  unawaited(GoRouter.of(t.element(find.byType(Scaffold).last)).push('/livestock/animal/${heatCow['id']}'));
  await pumpUntil(t, find.byKey(const Key('animal-sensor')));
  await settle(t);
  await scrollTo(t, find.byKey(const Key('animal-sensor')));
  await t.tap(find.byKey(const Key('animal-sensor')));
  await pumpUntil(t, find.byKey(Key('attach-${collar['id']}')));
  await settle(t);
  await t.tap(find.byKey(Key('attach-${collar['id']}')));
  await pollApi(t, a, '/v1/devices/${collar['id']}', (o) => o['target_id'] == heatCow['id'], 'collar on the cow');
  await scrollTo(t, find.byKey(const Key('animal-numbers')));
  expect(find.byKey(const Key('number-milk_per_day')), findsOneWidget);

  step('livestock: collar baseline then a heat spike -> collar_heat alert opens the cow');
  final collarTok = collar['token'] as String;
  final nowUtc = DateTime.now().toUtc();
  final (stBase, base) = await Api.ingest(collarTok, {
    'readings': [
      for (var i = 0; i < 30; i++)
        {
          'ts': nowUtc.subtract(Duration(hours: 3, minutes: i)).toIso8601String(),
          'values': {'activity': 300, 'rumination': 30},
        },
    ],
  });
  expect(stBase, 202, reason: '$base');
  final (stSpike, spike) = await Api.ingest(collarTok, {
    'readings': [
      for (var i = 0; i < 3; i++)
        {
          'ts': nowUtc.subtract(Duration(minutes: i)).toIso8601String(),
          'values': {'activity': 720, 'rumination': 29},
        },
    ],
  });
  expect(stSpike, 202, reason: '$spike');
  await () async {
    for (var i = 0; i < 75; i++) {
      await t.pump(const Duration(milliseconds: 200));
      final (_, al) = await a.call('GET', '/v1/alerts?rule=collar_heat');
      if ((al['items'] as List).isNotEmpty) return;
    }
    throw TestFailure('no collar_heat alert (worker job sensors.alerts)');
  }();
  await openMore(t, 'more-insights', const Key('insights-recompute'));
  await t.tap(find.text('Alerts'));
  await pumpUntil(t, find.textContaining('HEAT$run: activity up 140%'));
  await settle(t);
  await t.tap(find.textContaining('HEAT$run: activity up 140%'));
  await pumpUntil(t, find.byKey(const Key('animal-sensor')));
  expect(find.text('HEAT$run'), findsWidgets, reason: 'the alert opened her page');

  step('settings UI: switch livestock off again: tab hidden, nothing lost');
  await openMore(t, 'more-farm-settings', const Key('settings-module-livestock'));
  await scrollTo(t, find.byKey(const Key('settings-module-livestock')));
  await t.tap(find.byKey(const Key('settings-module-livestock')));
  await settle(t);
  await scrollTo(t, find.byKey(const Key('settings-save')));
  await t.tap(find.byKey(const Key('settings-save')));
  for (var i = 0; i < 100 && find.byIcon(Icons.pets_outlined).evaluate().isNotEmpty; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
  expect(find.byIcon(Icons.pets_outlined), findsNothing, reason: 'Animals tab hidden again');
  final (stOff, _) = await a.call('GET', '/v1/animals');
  expect(stOff, 404, reason: 'module off: the API refuses too');
  final (_, orgLs) = await a.call('GET', '/v1/org');
  final (stOn, _) = await a.call('PATCH', '/v1/org/settings', {'modules_on': ['livestock'], 'version': orgLs['version']});
  expect(stOn, 200);
  expect((await a.call('GET', '/v1/animal-groups/${flockLs['id']}')).$2['animal_count'], 1197, reason: 'rows kept');
}
