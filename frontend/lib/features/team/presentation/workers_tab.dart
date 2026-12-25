import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/confirm.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../money/application/money_controllers.dart';
import '../../money/data/money_repository.dart';
import '../../money/presentation/attendance_calendar.dart';
import '../../money/presentation/money_widgets.dart';
import '../../money/presentation/worker_form.dart';

const peopleKey = (path: '/v1/people', person: null);

void refreshWorkers(WidgetRef ref, [String? id]) {
  ref.invalidate(moneyListProvider(peopleKey));
  ref.invalidate(attendanceRosterProvider);
  if (id != null) ref.invalidate(personProvider(id));
}

Future<void> addWorker(BuildContext context, WidgetRef ref) async {
  if (await showWorkerForm(context, ref) != null) refreshWorkers(ref);
}

/// Deletes a worker after asking whether their attendance and money entries go too. True when deleted.
Future<bool> deleteWorker(BuildContext context, WidgetRef ref, MoneyRow w) async {
  final l = AppLocalizations.of(context);
  final canRecords =
      ref.read(canProvider('worker_money.delete')) && ref.read(canProvider('attendance.delete')) && ref.read(seeMoneyProvider);
  final open = w.balance != null && w.balance!.abs() >= 0.005 ? moneyText(ref, context, w.balance!.abs()) : null;
  var records = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dc) => StatefulBuilder(
      builder: (dc, set) => AlertDialog(
        title: Text(l.deleteWorkerQ(w.name)),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.deleteWorkerBody),
            if (open != null)
              Padding(
                padding: const EdgeInsets.only(top: Tokens.sm),
                child: Text(l.deleteWorkerBalance(open), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            if (canRecords)
              CheckboxListTile(
                key: const Key('worker-delete-records'),
                contentPadding: EdgeInsets.zero,
                value: records,
                title: Text(l.deleteWorkerRecords),
                onChanged: (v) => set(() => records = v ?? false),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
          FilledButton(key: const Key('confirm-ok'), onPressed: () => Navigator.of(dc).pop(true), child: Text(l.delete)),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return false;
  try {
    await ref.read(moneyRepositoryProvider).deleteWorker(w.id, records: records);
  } catch (e) {
    if (context.mounted) showMoneyError(context, e);
    return false;
  }
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.workerDeleted)));
  return true;
}

/// More → People & access → Workers: everyone who works on the farm. Add, edit and delete them here; Money → Workers
/// shows the same people for paying them.
class WorkersTab extends ConsumerWidget {
  const WorkersTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final ctrl = ref.read(moneyListProvider(peopleKey).notifier);
    final canEdit = ref.watch(canProvider('people.edit')), canDelete = ref.watch(canProvider('people.delete'));
    return ContentWidth(
      child: PagedListView<MoneyRow>(
        state: ref.watch(moneyListProvider(peopleKey)),
        onRefresh: ctrl.refresh,
        onLoadMore: ctrl.loadMore,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.sm, Tokens.md, 0),
          child: Text(l.workersHint, style: Theme.of(context).textTheme.bodySmall),
        ),
        tools: ListTools(
          ctrl,
          filters: [
            ListFilter('type', l.typeLabel, options: optionsOf(personTypes, (t) => personTypeLabel(l, t))),
            ListFilter(
              'active',
              l.statusLabel,
              options: [('true', l.activeLabel), ('false', l.workerLeft), ('', l.allLabel)],
            ),
            ...farmFilter(ref, l),
          ],
        ),
        empty: EmptyState(icon: Icons.groups_outlined, title: l.noWorkers),
        itemBuilder: (c, w) => Card(
          child: ListTile(
            key: Key('team-worker-${w.name}'),
            leading: const Icon(Icons.person_outline),
            title: Text(w.name),
            subtitle: Text(
              [
                personTypeLabel(l, w.json['type'] as String? ?? ''),
                if (w.json['farm_name'] != null) '${w.json['farm_name']}',
                if (w.json['active'] == false) l.workerLeft,
                if (w.json['username'] != null) l.signsInAs('${w.json['username']}'),
              ].join(' · '),
            ),
            trailing: EditDeleteMenu(
              key: Key('worker-menu-${w.name}'),
              onEdit: !canEdit
                  ? null
                  : () async {
                      if (await showWorkerForm(context, ref, person: w) != null) refreshWorkers(ref, w.id);
                    },
              onDelete: !canDelete
                  ? null
                  : () async {
                      if (await deleteWorker(context, ref, w)) refreshWorkers(ref);
                    },
            ),
            onTap: () => context.push('/more/team/worker/${w.id}?name=${Uri.encodeComponent(w.name)}'),
          ),
        ),
      ),
    );
  }
}

/// One worker's records: details, attendance and every money entry; each can be edited or deleted.
class WorkerRecordPage extends ConsumerWidget {
  const WorkerRecordPage({super.key, required this.personId, this.name});
  final String personId;
  final String? name;

  MoneyListKey get _ledger => (path: '/v1/worker-ledger', person: personId);

  void _reload(WidgetRef ref) {
    refreshWorkers(ref, personId);
    ref.invalidate(moneyListProvider(_ledger));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final person = ref.watch(personProvider(personId));
    final p = person.value;
    final money = ref.watch(canProvider('worker_money.view'));
    return Scaffold(
      appBar: AppBar(
        title: Text(p?.name ?? name ?? '', overflow: TextOverflow.ellipsis),
        actions: [
          if (p != null && ref.watch(canProvider('people.edit')))
            IconButton(
              key: const Key('worker-edit'),
              tooltip: l.editWorker,
              icon: const Icon(Icons.edit_outlined),
              onPressed: () async {
                if (await showWorkerForm(context, ref, person: p) != null) _reload(ref);
              },
            ),
          if (p != null && ref.watch(canProvider('people.delete')))
            IconButton(
              key: const Key('worker-delete'),
              tooltip: l.deleteWorker,
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                if (!await deleteWorker(context, ref, p)) return;
                refreshWorkers(ref);
                if (context.mounted) context.pop();
              },
            ),
        ],
      ),
      body: ContentWidth(
        child: Column(
          children: [
            if (p != null) _details(context, ref, p),
            Expanded(child: money ? _entries(context, ref) : const SizedBox.shrink()),
          ],
        ),
      ),
    );
  }

  Widget _details(BuildContext context, WidgetRef ref, MoneyRow p) {
    final l = AppLocalizations.of(context);
    final rate = p.json['wage_rate'] as num?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          title: Text(personTypeLabel(l, p.json['type'] as String? ?? '')),
          subtitle: Text(
            [
              if (p.json['phone'] != null) '${p.json['phone']}',
              if (p.json['farm_name'] != null) '${p.json['farm_name']}',
              if (rate != null) '${l.wageRate}: ${moneyText(ref, context, rate)}',
              if (p.json['joined_on'] != null) '${l.joinedOn}: ${p.json['joined_on']}',
              if (p.json['active'] == false) l.workerLeft,
              if (p.json['username'] != null) l.signsInAs('${p.json['username']}'),
            ].join(' · '),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Tokens.md),
          child: Wrap(
            spacing: Tokens.sm,
            runSpacing: Tokens.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (p.balance != null) BalanceChip(balance: p.balance!),
              if (ref.watch(canProvider('attendance.view')))
                OutlinedButton.icon(
                  key: const Key('worker-attendance'),
                  icon: const Icon(Icons.calendar_month_outlined),
                  label: Text(l.attendance),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: Text(p.name, overflow: TextOverflow.ellipsis)),
                        body: AttendanceCalendar(personId: personId),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _entries(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final ctrl = ref.read(moneyListProvider(_ledger).notifier);
    return PagedListView<MoneyRow>(
      state: ref.watch(moneyListProvider(_ledger)),
      onRefresh: ctrl.refresh,
      onLoadMore: ctrl.loadMore,
      header: ListTile(title: Text(l.moneyEntries, style: Theme.of(context).textTheme.titleMedium)),
      tools: ListTools(
        ctrl,
        search: false,
        filters: [
          ListFilter('kind', l.typeLabel, options: optionsOf(ledgerKinds, (k) => ledgerKindLabel(l, k))),
          ListFilter.date('date', l.date),
        ],
      ),
      empty: EmptyState(icon: Icons.receipt_long_outlined, title: l.noLedger),
      itemBuilder: (c, r) {
        return WorkerEntryTile(r, onChanged: () => _reload(ref));
      },
    );
  }
}
