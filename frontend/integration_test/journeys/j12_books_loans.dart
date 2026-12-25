// Journey: ask, books and loans (M10c-B8, M13-B1, M13-B2). Ask your farm says it is not set up without a Claude
// key; money records (API) make a balanced trial balance; a manual journal; the year closed refuses a back-dated
// expense, reopened accepts it; a loan with a new lender, disbursed, a 20,000 prepayment re-schedules; an insurance
// record.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../e2e_support.dart';

Future<void> booksLoansJourney(WidgetTester t) async {
  final run = runId();
  step('setup: org, an expense, a worker advance, a stock purchase (API)');
  final o = await newOrg('e2ebook');
  final a = o.api;
  final cats = await o.get('/v1/ref/lookups/expense_category');
  final fuel = ((cats['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['code'] == 'fuel'))['id'];
  await o.post('/v1/expenses', {'date': DateTime.now().toIso8601String().substring(0, 10), 'category': fuel,
      'amount': 1000, 'method': 'cash'});
  final worker = await o.post('/v1/people', {'name': 'Ramesh $run', 'type': 'daily'});
  await o.post('/v1/worker-ledger', {'person_id': worker['id'], 'kind': 'advance', 'amount': 5000});
  final icats = await o.get('/v1/ref/lookups/item_category');
  final item = await o.post('/v1/items',
      {'name': 'Urea $run', 'category': ((icats['items'] as List).first as Map)['id'], 'unit': 'kg'});
  final pur = await o.post('/v1/purchases', {
    'submit': true,
    'lines': [
      {'item_id': item['id'], 'qty': 10, 'price': 150},
    ],
  });
  expect((await a.call('POST', '/v1/purchases/${pur['id']}/receive', {})).$1, 200);
  await o.post('/v1/worker-ledger', {'person_id': worker['id'], 'kind': 'wage_earned', 'amount': 800});
  final s = await o.structure(run);
  final lot = await o.post('/v1/lots', {
    'qty': 50,
    'unit': 'kg',
    'sources': [
      {'plot_id': s.plot['id']},
    ],
  });
  await o.post('/v1/sales', {
    'lines': [
      {'lot_id': lot['id'], 'qty': 20, 'price': 30},
    ],
  });
  await startAs(t, o.owner);

  step('ask UI: server without a Claude key says so');
  await openMore(t, 'more-ask', find.text('Ask your farm is not set up on this server.'));
  expect(find.byKey(const Key('ask-input')), findsNothing);
  await goTab(t, 'Today');

  // ===== M13-B1: the books. Every money record of this run is already posted; the owner reads the trial balance,
  // writes a manual journal, closes the year and sees a back-dated expense refused, then reopens it.
  step('books UI: trial balance of everything this run did is balanced');
  await goMore(t, 'more-books');
  await pumpUntil(t, find.byKey(const Key('books-difference')));
  expect(find.descendant(of: find.byKey(const Key('books-difference')), matching: find.text('Balanced')), findsOneWidget);
  final (_, tbApi) = await a.call('GET', '/v1/ledger/reports/trial-balance');
  expect((tbApi['rows'] as List).length, greaterThan(5), reason: 'purchases, sales, wages, expenses all posted');
  expect(tbApi['difference'], 0);

  step('books UI: a manual journal (owner puts money in the bank)');
  await t.tap(find.byKey(const Key('books-tab-journal')));
  await pumpUntil(t, find.byKey(const Key('books-add-journal')));
  await t.tap(find.byKey(const Key('books-add-journal')));
  await pumpUntil(t, find.byKey(const Key('journal-narration')));
  await t.enterText(find.byKey(const Key('journal-narration')), 'Owner money in $run');
  Future<void> pickAccount(int i, String label) async {
    await t.tap(find.byKey(Key('journal-account-$i')));
    await settle(t);
    await t.tap(find.text(label).last);
    await settle(t);
  }
  await pickAccount(0, '1110 · Bank and UPI');
  await t.enterText(find.byKey(const Key('journal-debit-0')), '2500');
  await pickAccount(1, "3100 · Owner's capital");
  await t.enterText(find.byKey(const Key('journal-credit-1')), '2500');
  await settle(t);
  expect(find.descendant(of: find.byKey(const Key('journal-balance')), matching: find.text('Balanced')), findsOneWidget);
  await t.tap(find.byKey(const Key('journal-save')));
  await pollApi(t, a, '/v1/ledger/journals?filter[source_entity]=journal',
      (o) => (o['items'] as List).any((j) => j['narration'] == 'Owner money in $run' && j['status'] == 'posted'),
      'manual journal posted');
  await pumpUntil(t, find.text('Owner money in $run'));

  step('books UI: the journal corrected (2,500 → 2,400), the pair hidden (M16)');
  Future<void> openEntry() async {
    await settle(t);
    await t.tap(find.text('Owner money in $run').first);
    await settle(t);
  }

  await openEntry();
  await tapKey(t, const Key('journal-edit'));
  await pumpUntil(t, find.byKey(const Key('journal-debit-0')));
  await settle(t);
  await t.enterText(find.byKey(const Key('journal-debit-0')), '2400');
  await t.enterText(find.byKey(const Key('journal-credit-1')), '2400');
  await settle(t);
  await t.tap(find.byKey(const Key('journal-save')));
  await pollApi(t, a, '/v1/ledger/journals?live=1&filter[source_entity]=journal',
      (o) => (o['items'] as List).where((j) => j['narration'] == 'Owner money in $run').map((j) => j['amount']).join() == '2400',
      'corrected journal');
  await settle(t);
  await pumpUntil(t, find.text('Owner money in $run'));

  step('books UI: close the financial year; a back-dated expense is refused; reopen');
  await t.tap(find.byKey(const Key('books-tab-periods')));
  await pumpUntil(t, find.byKey(const Key('books-add-period')));
  await settle(t); // the FAB animates in with the tab change: a tap mid-animation can miss
  await t.tap(find.byKey(const Key('books-add-period')));
  await settle(t);
  if (find.byKey(const Key('period-save')).evaluate().isEmpty) {
    await t.tap(find.byKey(const Key('books-add-period')));
  }
  await pumpUntil(t, find.byKey(const Key('period-save')));
  final fyName = (t.widget<TextField>(find.byKey(const Key('period-name'))).controller!.text);
  await t.tap(find.byKey(const Key('period-save')));
  await pumpUntil(t, find.byKey(Key('period-lock-$fyName')));
  await t.tap(find.byKey(Key('period-lock-$fyName')));
  await pumpUntil(t, find.byKey(const Key('period-lock-confirm')));
  await t.tap(find.byKey(const Key('period-lock-confirm')));
  await pumpUntil(t, find.textContaining('Closed '));
  final dayB = DateTime.now().toIso8601String().substring(0, 10);
  final (stLocked, locked) =
      await a.call('POST', '/v1/expenses', {'date': dayB, 'category': fuel, 'amount': 10, 'method': 'cash'});
  expect(stLocked, 409, reason: '$locked');
  expect((locked['error'] as Map)['code'], 'period_locked');
  await t.tap(find.byKey(Key('period-lock-$fyName')));
  await pumpUntil(t, find.textContaining(' · Open'));
  await settle(t);
  await tapKey(t, Key('period-menu-$fyName')); // M16: the open year is renamed
  await tapKey(t, const Key('menu-edit'));
  await pumpUntil(t, find.byKey(const Key('period-save')));
  await settle(t);
  await t.enterText(find.byKey(const Key('period-name')), 'Year $run');
  await t.tap(find.byKey(const Key('period-save')));
  await pumpUntil(t, find.byKey(Key('period-Year $run')));
  final (stOpen, _) =
      await a.call('POST', '/v1/expenses', {'date': dayB, 'category': fuel, 'amount': 10, 'method': 'cash'});
  expect(stOpen, 201, reason: 'reopened');
  await t.pageBack();
  await settle(t);

  // ===== M13-B2: a loan through the UI — new lender, the schedule, money received, a prepayment that
  // re-schedules — and an insurance record. The books stay balanced with interest and principal apart.
  step('loans UI: add a loan with a new lender');
  await goMoneyTab(t, 'loans');
  await pumpUntil(t, find.byKey(const Key('loans-add')));
  await t.tap(find.byKey(const Key('loans-add')));
  await pumpUntil(t, find.byKey(const Key('party-new')));
  await t.tap(find.byKey(const Key('party-new')));
  await pumpUntil(t, find.byKey(const Key('party-new-name')));
  await t.enterText(find.byKey(const Key('party-new-name')), 'Co-op Bank $run');
  await t.tap(find.byKey(const Key('party-new-save')));
  await pumpUntil(t, find.text('Co-op Bank $run'));
  await t.ensureVisible(find.byKey(const Key('loan-principal')));
  await settle(t);
  await t.enterText(find.byKey(const Key('loan-principal')), '100000');
  await t.ensureVisible(find.byKey(const Key('loan-rate')));
  await settle(t);
  await t.enterText(find.byKey(const Key('loan-rate')), '12');
  await t.ensureVisible(find.byKey(const Key('loan-tenure')));
  await settle(t);
  await t.enterText(find.byKey(const Key('loan-tenure')), '12');
  await t.ensureVisible(find.byKey(const Key('loan-preview')));
  await settle(t);
  await t.tap(find.byKey(const Key('loan-preview')));
  await pumpUntil(t, find.byKey(const Key('loan-preview-result')));
  await t.ensureVisible(find.byKey(const Key('loan-save')));
  await settle(t);
  await t.tap(find.byKey(const Key('loan-save')));
  await pumpUntil(t, find.byKey(const Key('loan-receive')));
  final (_, loansApi) = await a.call('GET', '/v1/loans');
  final loanApi = (loansApi['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['lender_name'] == 'Co-op Bank $run');
  final loanId = loanApi['id'] as String;
  expect(loanApi['outstanding'], 100000);

  step('loans UI: money received from the lender, then a 20,000 prepayment (same EMI, fewer months)');
  await t.tap(find.byKey(const Key('loan-receive')));
  await pumpUntil(t, find.byKey(const Key('loanpay-save')));
  await t.tap(find.byKey(const Key('loanpay-save')));
  await pollApi(t, a, '/v1/loans/$loanId', (o) => o['disbursed'] == 100000, 'disbursement posted');
  await pumpUntil(t, find.byKey(const Key('loan-repay')));
  await t.tap(find.byKey(const Key('loan-repay')));
  await pumpUntil(t, find.byKey(const Key('loanpay-amount')));
  await t.ensureVisible(find.byKey(const Key('loanpay-amount')));
  await settle(t);
  await t.enterText(find.byKey(const Key('loanpay-amount')), '20000');
  await t.tap(find.byKey(const Key('loanpay-prepay')));
  await settle(t);
  await t.ensureVisible(find.byKey(const Key('loanpay-save')));
  await settle(t);
  await t.tap(find.byKey(const Key('loanpay-save')));
  final loanAfter = await pollApi(t, a, '/v1/loans/$loanId', (o) => o['outstanding'] == 80000, 'prepayment re-scheduled');
  final instsAfter = (loanAfter['installments'] as List).cast<Map<String, dynamic>>();
  expect(instsAfter.where((x) => x['prepayment'] != true).length, lessThan(12), reason: 'fewer months');
  final (_, accts) = await a.call('GET', '/v1/ledger/accounts');
  final loanAcct = (accts['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['system_key'] == 'loan:$loanId');
  expect(loanAcct['balance'], 80000, reason: 'principal off the loan account');
  expect((await a.call('GET', '/v1/ledger/reports/trial-balance')).$2['difference'], 0);
  await pumpUntil(t, find.byKey(const Key('loan-outstanding')));

  step('loans UI: the prepayment corrected, 20,000 → 25,000 (M16)');
  final pays = await o.get('/v1/payments?filter[direction]=out');
  final prepaid = (pays['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['amount'] == 20000);
  final payMenu = find.byKey(Key('loanpay-menu-${prepaid['id']}'));
  await scrollTo(t, payMenu);
  await t.tap(payMenu);
  await settle(t);
  await tapKey(t, const Key('menu-edit'));
  await pumpUntil(t, find.byKey(const Key('loanpay-amount')));
  await settle(t);
  await t.enterText(find.byKey(const Key('loanpay-amount')), '25000');
  await tapKey(t, const Key('loanpay-save'));
  await pollApi(t, a, '/v1/loans/$loanId', (o) => o['outstanding'] == 75000, 'corrected prepayment');
  expect((await a.call('GET', '/v1/ledger/reports/trial-balance')).$2['difference'], 0);
  await settle(t);
  await t.pageBack();
  await settle(t);

  step('loans UI: an insurance record');
  await tapKey(t, const Key('money-tab-finance')); // M15: Insurance & schemes is a Money tab
  await pumpUntil(t, find.byKey(const Key('finance-add')));
  await settle(t); // the FAB animates in with the tab change
  await t.tap(find.byKey(const Key('finance-add')));
  await settle(t);
  if (find.byKey(const Key('finance-title')).evaluate().isEmpty) await t.tap(find.byKey(const Key('finance-add')));
  await pumpUntil(t, find.byKey(const Key('finance-title')));
  await t.ensureVisible(find.byKey(const Key('finance-title')));
  await settle(t);
  await t.enterText(find.byKey(const Key('finance-title')), 'Crop cover $run');
  await t.ensureVisible(find.byKey(const Key('finance-amount')));
  await settle(t);
  await t.enterText(find.byKey(const Key('finance-amount')), '250000');
  await t.ensureVisible(find.byKey(const Key('finance-save')));
  await settle(t);
  await t.tap(find.byKey(const Key('finance-save')));
  await pollApi(t, a, '/v1/finance-records?q=$run', (o) => (o['items'] as List).length == 1, 'finance record saved');
  await pumpUntil(t, find.text('Crop cover $run'));
  await goTab(t, 'Today'); // M15: a Money tab, nothing to go back from
}
