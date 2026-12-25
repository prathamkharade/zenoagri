import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/access/org_access.dart';
import '../../../core/format/org_format.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/confirm.dart';
import '../../../shared/widgets/list_tools.dart' show optionsOf;
import '../../../shared/widgets/record_form.dart';
import '../data/money_repository.dart';

/// Amount in the org's currency (falls back to a plain number while the format loads).
String moneyText(WidgetRef ref, BuildContext context, num v) {
  final f = ref.watch(orgFormatProvider).value;
  final lang = Localizations.localeOf(context).languageCode;
  return f == null ? v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2) : f.money(v, uiLocale: lang, decimals: 0);
}

const ledgerKinds = ['advance', 'loan', 'wage_earned', 'bonus', 'deduction', 'repayment', 'wage_paid', 'adjustment'];

/// What "Give" and "Received" on a worker can record: every entry type, the usual one first.
const giveKinds = ['advance', 'loan', 'wage_paid', 'bonus', 'wage_earned'];
const receivedKinds = ['repayment', 'deduction', 'adjustment'];

/// Types that only change what is owed: no money changes hands, so no payment method.
const _owedOnly = ['bonus', 'wage_earned', 'deduction', 'adjustment'];

String ledgerKindLabel(AppLocalizations l, String k) => switch (k) {
  'advance' => l.ledger_advance,
  'loan' => l.ledger_loan,
  'wage_earned' => l.ledger_wage_earned,
  'bonus' => l.ledger_bonus,
  'deduction' => l.ledger_deduction,
  'repayment' => l.ledger_repayment,
  'wage_paid' => l.ledger_wage_paid,
  'adjustment' => l.ledger_adjustment,
  _ => k,
};

String attLabel(AppLocalizations l, String s) => switch (s) {
  'present' => l.att_present,
  'half' => l.att_half,
  'absent' => l.att_absent,
  'leave' => l.att_leave,
  'off' => l.att_off,
  _ => s,
};

/// Balance badge: arrow + text, never colour alone (RULES §14). Positive = the worker owes the farm.
class BalanceChip extends ConsumerWidget {
  const BalanceChip({super.key, required this.balance});
  final num balance;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    if (!ref.watch(seeMoneyProvider)) return const SizedBox.shrink();
    if (balance.abs() < 0.005) return Text(l.nothingOwed, style: Theme.of(context).textTheme.bodySmall);
    final owes = balance > 0;
    final amount = moneyText(ref, context, balance.abs());
    return Chip(
      avatar: Icon(owes ? Icons.call_received : Icons.call_made, size: 18),
      label: Text(owes ? l.workerOwes(amount) : l.farmOwes(amount)),
    );
  }
}

/// One entry of a worker's money: kind, amount, date and what happened to it. [extra] adds labels.
class LedgerTile extends ConsumerWidget {
  const LedgerTile(this.row, {super.key, this.extra = const [], this.trailing});
  final MoneyRow row;
  final List<String> extra;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final r = row;
    final reversed = r.json['reversed_by'] != null;
    final tags = [
      if (r.status == 'pending') l.pendingApproval,
      if (r.status == 'rejected') l.rejected,
      if (reversed) l.reversed,
      if (r.json['settled_by'] != null) l.settled,
      ...extra,
      if ((r.json['notes'] as String? ?? '').isNotEmpty) r.json['notes'] as String,
    ];
    return Card(
      child: ListTile(
        leading: Icon(
          (r.json['effect'] as num? ?? 0) >= 0 ? Icons.call_made : Icons.call_received,
          semanticLabel: ledgerKindLabel(l, r.kind),
        ),
        title: Text.rich(
          TextSpan(
            text: ledgerKindLabel(l, r.kind),
            children: [
              if (r.amount != null) ...[
                const TextSpan(text: ' · '),
                TextSpan(
                  text: moneyText(ref, context, r.amount!.abs()),
                  style: reversed || r.status == 'rejected' ? const TextStyle(decoration: TextDecoration.lineThrough) : null,
                ),
              ],
            ],
          ),
        ),
        subtitle: Text([r.json['date'] ?? '', ...tags].join(' · ')),
        trailing: trailing,
      ),
    );
  }
}

/// A worker's money entry with Edit / Delete (Money › Workers and People & access). Pay from a task changes on the task.
class WorkerEntryTile extends ConsumerWidget {
  const WorkerEntryTile(this.row, {super.key, required this.onChanged});
  final MoneyRow row;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final r = row;
    final see = ref.watch(seeMoneyProvider);
    final fromTask = r.json['activity_id'] != null;
    final pair = r.json['reversed_by'] != null || r.json['reverses'] != null;
    return LedgerTile(
      r,
      extra: [if (fromTask) l.entryFromTask],
      trailing: fromTask
          ? null
          : EditDeleteMenu(
              key: Key('entry-menu-${r.id}'),
              onEdit: see && !pair && ref.watch(canProvider('worker_money.edit')) ? () => _edit(context, ref, r) : null,
              onDelete: see && ref.watch(canProvider('worker_money.delete')) ? () => _delete(context, ref, r) : null,
            ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, MoneyRow r) async {
    final l = AppLocalizations.of(context);
    final ok = await editEntity(
      context,
      ref,
      base: '/v1/worker-ledger',
      title: l.editEntry,
      keyPrefix: 'entry',
      row: ApiRow(r.json),
      fields: [
        if (r.json['period_from'] == null) // calculated wages stay wages
          FieldSpec(
            'kind',
            l.typeLabel,
            FieldKind.choice,
            required: true,
            options: optionsOf(ledgerKinds, (k) => ledgerKindLabel(l, k)),
          ),
        FieldSpec('amount', l.amount, FieldKind.number, required: true, min: r.kind == 'adjustment' ? null : 0),
        FieldSpec('date', l.date, FieldKind.date, required: true),
        FieldSpec(
          'method',
          l.paymentMethod,
          FieldKind.choice,
          options: [('cash', l.methodCash), ('upi', 'UPI'), ('bank', l.methodBank)],
        ),
        FieldSpec('notes', l.notesNoNames, FieldKind.multiline),
      ],
    );
    if (ok) onChanged();
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, MoneyRow r) async {
    final l = AppLocalizations.of(context);
    if (!await confirmDelete(context, title: l.deleteEntryQ, body: l.deleteMoneyEntryBody) || !context.mounted) return;
    try {
      await ref.read(entityApiProvider).delete('/v1/worker-ledger/${r.id}');
    } catch (e) {
      if (context.mounted) showMoneyError(context, e);
    }
    onChanged();
  }
}

void showMoneyError(BuildContext context, Object e) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));

/// Amount + method (+ category for expenses; type out of [kinds] and date for a worker's money) + notes.
/// Returns the request body or null.
Future<Map<String, dynamic>?> showAmountDialog(
  BuildContext context, {
  required String title,
  List<MoneyLookup>? categories,
  bool settleOption = false,
  num? initialAmount,
  List<String> kinds = const [],
  bool askDate = false,
}) {
  final l = AppLocalizations.of(context);
  final amount = TextEditingController(
    text: initialAmount == null || initialAmount <= 0
        ? ''
        : initialAmount.toStringAsFixed(initialAmount == initialAmount.roundToDouble() ? 0 : 2),
  );
  final notes = TextEditingController();
  String? method = 'cash';
  String? category;
  var settle = false;
  var kind = kinds.firstOrNull;
  var date = DateTime.now();
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (dc) => StatefulBuilder(
      builder: (dc, set) {
        final value = double.tryParse(amount.text.trim());
        final cash = !_owedOnly.contains(kind);
        final signed = kind == 'adjustment';
        final canSettle = settleOption && (kind == null || kind == 'repayment' || kind == 'wage_paid');
        final ok = value != null && (signed ? value != 0 : value > 0) && (categories == null || category != null);
        return AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (kinds.length > 1)
                DropdownButtonFormField<String>(
                  key: const Key('money-kind'),
                  initialValue: kind,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l.typeLabel,
                    helperText: cash ? null : (signed ? l.correctionHelp : l.owedOnlyHelp),
                    helperMaxLines: 3,
                  ),
                  items: [
                    for (final k in kinds)
                      DropdownMenuItem(
                        value: k,
                        child: Text(ledgerKindLabel(l, k), overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => set(() => kind = v ?? kind),
                ),
              TextField(
                key: const Key('money-amount'),
                controller: amount,
                autofocus: true,
                keyboardType: TextInputType.numberWithOptions(decimal: true, signed: signed),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(signed ? r'[-0-9.]' : r'[0-9.]'))],
                decoration: InputDecoration(labelText: l.amount),
                onChanged: (_) => set(() {}),
              ),
              if (askDate)
                ListTile(
                  key: const Key('money-date'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.event_outlined),
                  title: Text(l.date),
                  subtitle: Text(ymd(date)),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: dc,
                      initialDate: date,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                    );
                    if (d != null) set(() => date = d);
                  },
                ),
              if (categories != null)
                DropdownButtonFormField<String>(
                  key: const Key('money-category'),
                  initialValue: category,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: l.category),
                  items: [for (final c in categories) DropdownMenuItem(value: c.id, child: Text(c.label))],
                  onChanged: (v) => set(() => category = v),
                ),
              if (cash) DropdownButtonFormField<String>(
                initialValue: method,
                decoration: InputDecoration(labelText: l.paymentMethod),
                items: [
                  DropdownMenuItem(value: 'cash', child: Text(l.methodCash)),
                  const DropdownMenuItem(value: 'upi', child: Text('UPI')),
                  DropdownMenuItem(value: 'bank', child: Text(l.methodBank)),
                ],
                onChanged: (v) => set(() => method = v),
              ),
              TextField(controller: notes, decoration: InputDecoration(labelText: l.notesNoNames)),
              if (canSettle)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: settle,
                  title: Text(l.settleAll),
                  onChanged: (v) => set(() => settle = v ?? false),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dc).pop(), child: Text(l.cancel)),
            FilledButton(
              key: const Key('money-save'),
              onPressed: !ok
                  ? null
                  : () => Navigator.of(dc).pop({
                      'kind': ?kind,
                      'amount': value,
                      if (askDate) 'date': ymd(date),
                      if (cash) 'method': ?method,
                      'category': ?category,
                      if (notes.text.trim().isNotEmpty) 'notes': notes.text.trim(),
                      if (canSettle && settle) 'settle_all': true,
                    }),
              child: Text(l.save),
            ),
          ],
        );
      },
    ),
  );
}
