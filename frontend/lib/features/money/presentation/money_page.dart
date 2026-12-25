import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/adaptive_fab.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../../shared/widgets/record_form.dart';
import '../../loans/presentation/loans_page.dart';
import '../application/money_controllers.dart';
import '../data/money_repository.dart';
import 'money_more.dart';
import 'money_widgets.dart';
import 'worker_form.dart';

const _people = (path: '/v1/people', person: null);
const _expenses = (path: '/v1/expenses', person: null);

final _expenseCategoriesProvider = FutureProvider.autoDispose.family<List<MoneyLookup>, String>(
  (ref, lang) => ref.read(moneyRepositoryProvider).lookups('expense_category', lang),
);

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Money tab (M15): Workers (balance, Take attendance; added and edited in More › People & access) · Expenses · Payments · Dues · Budgets · Loans · Insurance &
/// schemes, nothing above the tabs (attendance lives in More › Team, Books in More › Books). Tabs the role cannot
/// view are left out. [initialTab] (`?tab=`, an enum name) opens one: old `/money/budgets` and `/money/loans` use it.
class MoneyPage extends ConsumerStatefulWidget {
  const MoneyPage({super.key, this.initialTab});
  final String? initialTab;

  @override
  ConsumerState<MoneyPage> createState() => _MoneyPageState();
}

enum _Tab { workers, expenses, payments, dues, budgets, loans, finance }

class _MoneyPageState extends ConsumerState<MoneyPage> with TickerProviderStateMixin {
  TabController? _tc;
  List<_Tab> _tabs = const [];

  @override
  void dispose() {
    _tc?.dispose();
    super.dispose();
  }

  /// The shell keeps this page alive: a later `/money?tab=…` link switches the tab.
  @override
  void didUpdateWidget(MoneyPage old) {
    super.didUpdateWidget(old);
    final i = _tabs.indexWhere((t) => t.name == widget.initialTab);
    if (widget.initialTab != old.initialTab && i >= 0) _tc?.index = i;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final money = ref.watch(seeMoneyProvider);
    final tabs = [
      if (ref.watch(canProvider('people.view'))) _Tab.workers,
      if (ref.watch(canProvider('expenses.view'))) _Tab.expenses,
      if (ref.watch(canProvider('payments.view')) && ref.watch(seeMoneyProvider)) _Tab.payments,
      if ((ref.watch(canProvider('payments.view')) || ref.watch(canProvider('sales.view'))) && ref.watch(seeMoneyProvider))
        _Tab.dues,
      if (ref.watch(canProvider('budgets.view')) && money) _Tab.budgets,
      if (ref.watch(canProvider('loans.view')) && money) _Tab.loans,
      if (ref.watch(canProvider('finance_records.view')) && money) _Tab.finance,
    ];
    if (_tc == null || tabs.length != _tabs.length) {
      final want = tabs.indexWhere((t) => t.name == widget.initialTab);
      final keep = _tc == null ? -1 : tabs.indexOf(_tabs[_tc!.index.clamp(0, _tabs.length - 1)]);
      _tc?.dispose();
      _tc = TabController(length: tabs.length, vsync: this, initialIndex: _tc == null ? (want < 0 ? 0 : want) : (keep < 0 ? 0 : keep))
        ..addListener(() => setState(() {}));
      _tabs = tabs;
    }
    final current = tabs.isEmpty ? null : tabs[_tc!.index.clamp(0, tabs.length - 1)];
    final fab = switch (current) {
      _Tab.expenses when ref.watch(canProvider('expenses.create')) && ref.watch(seeMoneyProvider) =>
        AdaptiveFab(key: const Key('money-add-expense'), onPressed: () => addExpense(context, ref), icon: Icons.add, label: l.addExpense),
      _Tab.payments when ref.watch(canProvider('payments.create')) => AdaptiveFab(
        key: const Key('money-add-payment'),
        onPressed: () => addPayment(context, ref),
        icon: Icons.payments_outlined,
        label: l.addPayment,
      ),
      _Tab.budgets when ref.watch(canProvider('budgets.create')) =>
        AdaptiveFab(key: const Key('money-add-budget'), onPressed: () => addBudget(context, ref), icon: Icons.add, label: l.addBudget),
      _Tab.loans => loanFab(context, ref),
      _Tab.finance => financeFab(context, ref),
      _ => null,
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(l.money),
        bottom: tabs.isEmpty
            ? null
            : TabBar(
                controller: _tc,
                isScrollable: tabs.length > 3,
                tabs: [
                  for (final t in tabs)
                    Tab(
                      key: Key('money-tab-${t.name}'),
                      text: switch (t) {
                        _Tab.workers => l.workers,
                        _Tab.expenses => l.expenses,
                        _Tab.payments => l.payments,
                        _Tab.dues => l.dues,
                        _Tab.budgets => l.budgets,
                        _Tab.loans => l.ln_loans,
                        _Tab.finance => l.ln_finance,
                      },
                    ),
                ],
              ),
      ),
      floatingActionButton: fab,
      body: tabs.isEmpty
          ? EmptyState(icon: Icons.lock_outline, title: l.money)
          : TabBarView(
              controller: _tc,
              children: [
                for (final t in tabs)
                  switch (t) {
                    _Tab.workers => const _WorkersList(),
                    _Tab.expenses => const _ExpensesList(),
                    _Tab.payments => const PaymentsList(),
                    _Tab.dues => const DuesView(),
                    _Tab.budgets => const BudgetsList(),
                    _Tab.loans => const LoanList(),
                    _Tab.finance => const FinanceList(),
                  },
              ],
            ),
    );
  }
}

/// The add-expense dialog (Expenses FAB and Today › Record); queued offline.
Future<void> addExpense(BuildContext context, WidgetRef ref) async {
  final l = AppLocalizations.of(context);
  final lang = Localizations.localeOf(context).languageCode;
  List<MoneyLookup> cats;
  try {
    cats = await ref.read(_expenseCategoriesProvider(lang).future);
  } catch (e) {
    if (context.mounted) showMoneyError(context, e);
    return;
  }
  if (!context.mounted) return;
  final body = await showAmountDialog(context, title: l.addExpense, categories: cats);
  if (body == null || !context.mounted) return;
  try {
    final row = await ref.read(moneyRepositoryProvider).expense(body);
    if (!context.mounted) return;
    if (row == null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.savedOffline)));
    await ref.read(moneyListProvider(_expenses).notifier).refresh();
  } catch (e) {
    if (context.mounted) showMoneyError(context, e);
  }
}

/// Attendance for the whole crew on one screen (Today › Record, Money › Workers › Take attendance); the same roster
/// as More › Team › Attendance.
class AttendancePage extends StatelessWidget {
  const AttendancePage({super.key});

  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: Text(AppLocalizations.of(context).attendance)), body: const AttendanceRoster());
}

class _WorkersList extends ConsumerWidget {
  const _WorkersList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final state = ref.watch(moneyListProvider(_people));
    final ctrl = ref.read(moneyListProvider(_people).notifier);
    return ContentWidth(
      child: PagedListView<MoneyRow>(
        state: state,
        onRefresh: ctrl.refresh,
        onLoadMore: ctrl.loadMore,
        tools: ListTools(ctrl, filters: [
          ListFilter('type', l.typeLabel, options: optionsOf(
            const ['daily', 'permanent', 'seasonal', 'contract', 'family'],
            (t) => personTypeLabel(l, t),
          )),
          ListFilter('active', l.statusLabel, options: [('true', l.activeLabel), ('false', l.workerLeft), ('', l.allLabel)]),
          ...farmFilter(ref, l),
        ]),
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (ref.watch(canProvider('attendance.create')))
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Tokens.sm),
                child: FilledButton.tonalIcon(
                  key: const Key('workers-take-attendance'),
                  onPressed: () => context.push('/money/attendance'),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text(l.takeAttendance),
                ),
              ),
          ],
        ),
        empty: EmptyState(
          icon: Icons.groups_outlined,
          title: l.noWorkers,
          action: ref.watch(canProvider('people.create'))
              ? TextButton(
                  key: const Key('money-to-team'),
                  onPressed: () => context.push('/more/team?tab=workers'),
                  child: Text(l.addWorkersInTeam),
                )
              : null,
        ),
        itemBuilder: (c, r) => Card(
          child: ListTile(
            key: Key('worker-${r.name}'),
            leading: const Icon(Icons.person_outline),
            title: Text(r.name),
            // Balance in the (wrapping) subtitle, not trailing: long amounts at large text fit on small phones.
            subtitle: Wrap(
              spacing: Tokens.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(personTypeLabel(l, r.json['type'] as String? ?? '')),
                if (r.balance != null) BalanceChip(balance: r.balance!),
              ],
            ),
            onTap: () => context.go('/money/worker/${r.id}?name=${Uri.encodeComponent(r.name)}'),
          ),
        ),
      ),
    );
  }
}

/// One day's roster: every worker (names only, `/v1/attendance-roster`) with a status choice; saved in one request
/// (through the Outbox, so it works offline). Re-saving a day updates it.
class AttendanceRoster extends ConsumerStatefulWidget {
  const AttendanceRoster({super.key});

  @override
  ConsumerState<AttendanceRoster> createState() => _AttendanceRosterState();
}

class _AttendanceRosterState extends ConsumerState<AttendanceRoster> {
  DateTime _day = DateTime.now();
  final Map<String, String> _marks = {};
  List<MoneyRow>? _people;
  Object? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = ref.read(moneyRepositoryProvider);
    try {
      final all = (await repo.get('/v1/attendance-roster')).json['items'] as List? ?? const [];
      Map<String, String> marks = {};
      try {
        marks = await repo.attendanceOn(_ymd(_day));
      } catch (_) {} // offline with no cached copy: start empty
      if (!mounted) return;
      setState(() {
        // everyone working now, and whoever was marked that day but has left since
        _people = [
          for (final x in all.cast<Map<dynamic, dynamic>>())
            if (x['active'] != false || marks.containsKey(x['id'])) MoneyRow(x.cast<String, dynamic>()),
        ];
        _marks
          ..clear()
          ..addAll(marks);
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context);
    setState(() => _saving = true);
    try {
      final row = await ref.read(moneyRepositoryProvider).attendanceDay(_ymd(_day), [
        for (final e in _marks.entries) {'person_id': e.key, 'status': e.value},
      ]);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(row == null ? l.savedOffline : l.attendanceSaved)));
      }
    } catch (e) {
      if (mounted) showMoneyError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final people = _people;
    if (_error != null && people == null) {
      return EmptyState(icon: Icons.cloud_off, title: l.offlineData, action: TextButton(onPressed: _load, child: Text(l.retry)));
    }
    if (people == null) return const Center(child: CircularProgressIndicator());
    if (people.isEmpty) return EmptyState(icon: Icons.groups_outlined, title: l.noWorkers);
    return ContentWidth(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.event),
            title: Text(_ymd(_day)),
            trailing: TextButton(
              onPressed: () async {
                final d = await showDatePicker(
                  context: context,
                  initialDate: _day,
                  firstDate: DateTime.now().subtract(const Duration(days: 365)),
                  lastDate: DateTime.now(),
                );
                if (d == null) return;
                setState(() => _day = d);
                await _load();
              },
              child: Text(l.date),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: people.length,
              padding: const EdgeInsets.only(bottom: 96),
              itemBuilder: (c, i) {
                final p = people[i];
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(Tokens.sm),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.name, style: Theme.of(c).textTheme.titleMedium),
                        Wrap(
                          spacing: Tokens.xs,
                          children: [
                            for (final s in const ['present', 'half', 'absent', 'leave', 'off'])
                              ChoiceChip(
                                key: Key('att-${p.name}-$s'),
                                label: Text(attLabel(l, s)),
                                selected: _marks[p.id] == s,
                                onSelected: (_) => setState(() => _marks[p.id] = s),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(Tokens.sm),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('att-save'),
                  onPressed: _saving || _marks.isEmpty ? null : _save,
                  icon: const Icon(Icons.check),
                  label: Text(l.saveAttendance),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

List<(String, String)> _moneyStatuses(AppLocalizations l) =>
    [('posted', l.statusPosted), ('pending', l.pendingApproval), ('rejected', l.rejected)];

class _ExpensesList extends ConsumerWidget {
  const _ExpensesList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final state = ref.watch(moneyListProvider(_expenses));
    final ctrl = ref.read(moneyListProvider(_expenses).notifier);
    final lang = Localizations.localeOf(context).languageCode;
    final cats = {for (final c in ref.watch(_expenseCategoriesProvider(lang)).value ?? const <MoneyLookup>[]) c.id: c.label};
    final canEdit = ref.watch(canProvider('expenses.edit'));

    Future<void> edit(MoneyRow r) async {
      final ok = await editEntity(
        context,
        ref,
        base: '/v1/expenses',
        title: l.editExpense,
        keyPrefix: 'expense',
        row: ApiRow(r.json),
        canDelete: ref.read(canProvider('expenses.delete')),
        fields: [
          FieldSpec('amount', l.amount, FieldKind.number, required: true, min: 0),
          FieldSpec('category', l.category, FieldKind.choice, required: true, options: [for (final e in cats.entries) (e.key, e.value)]),
          FieldSpec('date', l.date, FieldKind.date, required: true),
          FieldSpec(
            'method',
            l.paymentMethod,
            FieldKind.choice,
            options: [('cash', l.methodCash), ('upi', 'UPI'), ('bank', l.methodBank), ('credit', l.credit)],
          ),
          FieldSpec('notes', l.notesNoNames, FieldKind.multiline),
        ],
      );
      if (ok) await ctrl.refresh();
    }

    return ContentWidth(
      child: PagedListView<MoneyRow>(
        state: state,
        onRefresh: ctrl.refresh,
        onLoadMore: ctrl.loadMore,
        tools: ListTools(ctrl, filters: [
          ListFilter('category', l.category, options: [for (final e in cats.entries) (e.key, e.value)]),
          ListFilter.date('date', l.date),
          ListFilter('status', l.statusLabel, options: _moneyStatuses(l)),
          ...farmFilter(ref, l),
        ]),
        empty: EmptyState(icon: Icons.payments_outlined, title: l.noExpenses),
        itemBuilder: (c, r) => Card(
          child: ListTile(
            key: Key('expense-${r.id}'),
            leading: const Icon(Icons.payments_outlined),
            onTap: canEdit && r.amount != null ? () => edit(r) : null,
            trailing: canEdit && r.amount != null ? const Icon(Icons.edit_outlined) : null,
            title: Text(r.amount == null ? (cats[r.json['category']] ?? l.expenses) : moneyText(ref, c, r.amount!)),
            subtitle: Text(
              [
                if (r.amount != null) cats[r.json['category']] ?? l.expenses,
                r.json['date'] ?? '',
                if (r.status == 'pending') l.pendingApproval,
                if (r.status == 'rejected') l.rejected,
                if ((r.json['notes'] as String? ?? '').isNotEmpty) r.json['notes'],
              ].join(' · '),
            ),
          ),
        ),
      ),
    );
  }
}
