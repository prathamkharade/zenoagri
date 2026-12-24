import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/access/org_access.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/adaptive_fab.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../ledger/presentation/books_widgets.dart';
import '../data/loans_repository.dart';
import 'loan_forms.dart';

/// Money › Loans and Money › Insurance & schemes tabs (M15; before: one "Loans & finance" screen, M13-B2): the
/// farm's loans (tap → schedule, receive / repay) and finance records (insurance, subsidies, schemes, tax dues).
/// Needs see_money and loans.view / finance_records.view.
Widget? loanFab(BuildContext context, WidgetRef ref) {
  if (!ref.watch(canProvider('loans.create'))) return null;
  return AdaptiveFab(
    key: const Key('loans-add'),
    onPressed: () async {
      final row = await showLoanForm(context, ref, null);
      if (row != null && context.mounted) {
        ref.invalidate(loanListProvider);
        await context.push('/money/loans/${row['id']}');
      }
    },
    icon: Icons.add,
    label: AppLocalizations.of(context).ln_addLoan,
  );
}

Widget? financeFab(BuildContext context, WidgetRef ref) {
  if (!ref.watch(canProvider('finance_records.create'))) return null;
  return AdaptiveFab(
    key: const Key('finance-add'),
    onPressed: () async {
      if (await showFinanceForm(context, ref, null)) ref.invalidate(financeListProvider);
    },
    icon: Icons.add,
    label: AppLocalizations.of(context).ln_addRecord,
  );
}

class LoanList extends ConsumerWidget {
  const LoanList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final state = ref.watch(loanListProvider);
    final ctrl = ref.read(loanListProvider.notifier);
    return ContentWidth(
      child: PagedListView<Json>(
        state: state,
        onRefresh: ctrl.refresh,
        onLoadMore: ctrl.loadMore,
        tools: ListTools(ctrl, filters: [
          ListFilter('status', l.statusLabel,
              options: optionsOf(const ['active', 'closed', 'written_off'], (s) => loanStatusLabel(l, s))),
          ListFilter('kind', l.typeLabel, options: optionsOf(loanKinds, (k) => loanKindLabel(l, k))),
        ]),
        empty: EmptyState(icon: Icons.account_balance_outlined, title: l.ln_noLoans),
        itemBuilder: (c, j) {
          final overdue = (j['overdue_amount'] as num? ?? 0) > 0;
          return Card(
            child: AmountRow(
              key: Key('loan-${j['id']}'),
              label: '${j['lender_name']} · ${loanKindLabel(l, '${j['kind']}')}',
              sub: [
                if (j['status'] != 'active') loanStatusLabel(l, '${j['status']}'),
                if (overdue) l.ln_overdueAmount(bookMoney(ref, c, j['overdue_amount'] as num)),
                if (!overdue && j['next_due_on'] != null)
                  l.ln_nextDue('${j['next_due_on']}', bookMoney(ref, c, j['next_due_amount'] as num? ?? 0)),
                if ('${j['purpose'] ?? ''}'.isNotEmpty) j['purpose'],
              ].join(' · '),
              amount: j['outstanding'] as num? ?? 0,
              onTap: () => context.push('/money/loans/${j['id']}'),
            ),
          );
        },
      ),
    );
  }
}

class FinanceList extends ConsumerWidget {
  const FinanceList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final state = ref.watch(financeListProvider);
    final ctrl = ref.read(financeListProvider.notifier);
    final canEdit = ref.watch(canProvider('finance_records.edit'));
    return ContentWidth(
      child: PagedListView<Json>(
        state: state,
        onRefresh: ctrl.refresh,
        onLoadMore: ctrl.loadMore,
        tools: ListTools(ctrl, filters: [
          ListFilter('kind', l.typeLabel, options: optionsOf(financeKinds, (k) => financeKindLabel(l, k))),
          ListFilter('status', l.statusLabel, options: optionsOf(financeStatuses, (s) => financeStatusLabel(l, s))),
        ]),
        empty: EmptyState(icon: Icons.policy_outlined, title: l.ln_noRecords),
        itemBuilder: (c, j) => Card(
          child: AmountRow(
            key: Key('finance-${j['id']}'),
            label: '${j['title']}',
            sub: [
              financeKindLabel(l, '${j['kind']}'),
              financeStatusLabel(l, '${j['status']}'),
              if (j['provider_name'] != null) j['provider_name'],
              if (j['due_on'] != null) l.ln_dueOn('${j['due_on']}'),
              if (j['end_on'] != null) l.ln_endsOn('${j['end_on']}'),
            ].join(' · '),
            amount: j['amount'] as num? ?? 0,
            onTap: canEdit
                ? () async {
                    if (await showFinanceForm(c, ref, j)) ref.invalidate(financeListProvider);
                  }
                : null,
          ),
        ),
      ),
    );
  }
}
