import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../data/ledger_repository.dart';
import 'books_widgets.dart';

String _status(AppLocalizations l, Json j) => [
  if (j['status'] == 'pending') l.bk_pending,
  if (j['status'] == 'rejected') l.bk_rejected,
  if (j['reverses'] != null) l.bk_reversal,
  if (j['reversed_by'] != null) l.bk_reversed,
].join(' · ');

/// Books → Journal: every entry, newest first; tap → its lines (and Reverse for a manual journal).
class JournalList extends ConsumerWidget {
  const JournalList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final state = ref.watch(journalListProvider);
    final ctrl = ref.read(journalListProvider.notifier);
    return ContentWidth(
      child: PagedListView<Json>(
        state: state,
        onRefresh: ctrl.refresh,
        onLoadMore: ctrl.loadMore,
        tools: ListTools(ctrl, filters: [
          ListFilter('source_entity', l.typeLabel, options: optionsOf(
            const ['purchases', 'sales', 'sale_returns', 'payments', 'expenses', 'worker_ledger', 'stock_moves', 'assets', 'journal'],
            (s) => sourceLabel(l, s),
          )),
          ListFilter.date('date', l.date),
          ListFilter('corrected', l.bk_corrected, options: [('true', l.bk_showCorrected)]),
        ]),
        empty: EmptyState(icon: Icons.menu_book_outlined, title: l.bk_noEntries),
        itemBuilder: (c, j) {
          final st = _status(l, j);
          return Card(
            child: AmountRow(
              key: Key('journal-${j['no']}'),
              label: '${j['narration']}',
              sub: [j['no'], j['date'], sourceLabel(l, '${j['source_entity']}'), if (st.isNotEmpty) st].join(' · '),
              amount: j['amount'] as num,
              onTap: () => showEntrySheet(context, ref, j['id'] as String),
            ),
          );
        },
      ),
    );
  }
}

/// One entry with its lines.
Future<void> showEntrySheet(BuildContext context, WidgetRef ref, String id) async {
  final l = AppLocalizations.of(context);
  final reversed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (c) => Consumer(
      builder: (c, ref, _) => FutureBuilder<Json>(
        future: ref.read(ledgerRepositoryProvider).journal(id),
        builder: (c, s) {
          if (s.hasError) {
            return Padding(padding: const EdgeInsets.all(Tokens.lg), child: Text(bookError(l, s.error!)));
          }
          if (!s.hasData) {
            return const Padding(
              padding: EdgeInsets.all(Tokens.xl),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          final j = s.data!;
          final lines = rowsOf(j['lines']);
          // only a manual journal is corrected here; the others follow the record they come from
          final manual = j['source_entity'] == 'journal' && j['reverses'] == null && j['reversed_by'] == null;
          final canEdit = manual && ref.watch(canProvider('ledger.edit'));
          final canReverse = manual && !canEdit && j['status'] == 'posted' && ref.watch(canProvider('ledger.create'));
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text('${j['narration']}', style: Theme.of(c).textTheme.titleMedium),
                    subtitle: Text(
                      [
                        j['no'],
                        j['date'],
                        sourceLabel(l, '${j['source_entity']}'),
                        _status(l, j),
                      ].where((x) => '$x'.isNotEmpty).join(' · '),
                    ),
                  ),
                  const Divider(),
                  for (final x in lines)
                    AmountRow(
                      label: '${x['account_code']} · ${x['account_name']}',
                      sub: [
                        (x['debit'] as num) > 0 ? l.bk_debit : l.bk_credit,
                        if (x['party_name'] != null) x['party_name'],
                        if (x['person_name'] != null) x['person_name'],
                        if ('${x['memo'] ?? ''}'.isNotEmpty) x['memo'],
                      ].join(' · '),
                      amount: (x['debit'] as num) > 0 ? x['debit'] as num : x['credit'] as num,
                    ),
                  if (canEdit)
                    Padding(
                      padding: const EdgeInsets.all(Tokens.md),
                      child: Wrap(
                        spacing: Tokens.sm,
                        runSpacing: Tokens.sm,
                        children: [
                          OutlinedButton.icon(
                            key: const Key('journal-edit'),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, Tokens.touch)),
                            icon: const Icon(Icons.edit_outlined),
                            label: Text(l.edit),
                            onPressed: () async {
                              if (await showJournalForm(c, ref, old: j) && c.mounted) Navigator.pop(c, true);
                            },
                          ),
                          OutlinedButton.icon(
                            key: const Key('journal-delete'),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, Tokens.touch)),
                            icon: const Icon(Icons.delete_outline),
                            label: Text(l.delete),
                            onPressed: () async {
                              final gone = await deleteRow(
                                c,
                                ref,
                                '/v1/ledger/journals/$id',
                                title: l.deleteEntryQ,
                                body: j['status'] == 'posted' ? l.bk_deleteJournalBody : null,
                              );
                              if (gone && c.mounted) Navigator.pop(c, true);
                            },
                          ),
                        ],
                      ),
                    ),
                  if (canReverse)
                    Padding(
                      padding: const EdgeInsets.all(Tokens.md),
                      child: OutlinedButton.icon(
                        key: const Key('journal-reverse'),
                        icon: const Icon(Icons.undo),
                        label: Text(l.bk_reverse),
                        onPressed: () async {
                          final ok = await showDialog<bool>(
                            context: c,
                            builder: (d) => AlertDialog(
                              content: Text(l.bk_reverseQ),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(d, false), child: Text(l.cancel)),
                                FilledButton(
                                  key: const Key('journal-reverse-confirm'),
                                  onPressed: () => Navigator.pop(d, true),
                                  child: Text(l.bk_reverse),
                                ),
                              ],
                            ),
                          );
                          if (ok != true) return;
                          try {
                            await ref.read(ledgerRepositoryProvider).reverse(id);
                            if (c.mounted) Navigator.pop(c, true);
                          } catch (e) {
                            if (c.mounted) showBookError(c, e);
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
  if (reversed == true) {
    ref.invalidate(journalListProvider);
    ref.invalidate(ledgerReportProvider);
    ref.invalidate(ledgerAccountsProvider);
  }
}

class _Line {
  _Line();
  _Line.of(Json x) : account = x['account_id'] as String?, party = x['party_id'] as String?, memo = '${x['memo'] ?? ''}' {
    String t(Object? v) => v is num && v > 0 ? (v == v.roundToDouble() ? '${v.toInt()}' : '$v') : '';
    debit.text = t(x['debit']);
    credit.text = t(x['credit']);
  }
  String? account;

  /// Kept from the entry being corrected (the form does not show them).
  String? party;
  String memo = '';
  final debit = TextEditingController();
  final credit = TextEditingController();
  num get dr => num.tryParse(debit.text.trim()) ?? 0;
  num get cr => num.tryParse(credit.text.trim()) ?? 0;
}

/// New manual journal: date, narration, ≥ 2 lines on active accounts; Save only when debits equal credits.
/// Online (the books must agree with the server). Returns true when saved.
/// [old] corrects a journal: the server reverses it and enters this one instead.
Future<bool> showJournalForm(BuildContext context, WidgetRef ref, {Json? old}) async {
  final l = AppLocalizations.of(context);
  List<Json> accounts;
  try {
    final used = {for (final x in rowsOf(old?['lines'])) x['account_id']};
    accounts = (await ref.read(
      ledgerAccountsProvider.future,
    )).where((a) => a['active'] == true || used.contains(a['id'])).toList();
  } catch (e) {
    if (context.mounted) showBookError(context, e);
    return false;
  }
  if (!context.mounted) return false;
  var date = old?['date'] as String? ?? ymd(DateTime.now());
  final narration = TextEditingController(text: old?['narration'] as String? ?? '');
  final lines = old == null ? [_Line(), _Line()] : [for (final x in rowsOf(old['lines'])) _Line.of(x)];
  String? err;
  var saving = false;
  final amountFmt = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))];
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        final dr = lines.fold<num>(0, (s, x) => s + x.dr);
        final cr = lines.fold<num>(0, (s, x) => s + x.cr);
        final balanced = dr > 0 && (dr - cr).abs() < 0.005;
        final valid =
            balanced &&
            narration.text.trim().isNotEmpty &&
            lines.every((x) => x.account != null && ((x.dr > 0) != (x.cr > 0)));
        return Dialog.fullscreen(
          child: Scaffold(
            appBar: AppBar(
              leading: IconButton(
                icon: const Icon(Icons.close),
                tooltip: l.cancel,
                onPressed: () => Navigator.pop(c, false),
              ),
              title: Text(old == null ? l.bk_newJournal : l.bk_editJournal),
              actions: [
                TextButton(
                  key: const Key('journal-save'),
                  onPressed: !valid || saving
                      ? null
                      : () async {
                          set(() => saving = true);
                          try {
                            final repo = ref.read(ledgerRepositoryProvider);
                            final body = {
                              'date': date,
                              'narration': narration.text.trim(),
                              'lines': [
                                for (final x in lines)
                                  {
                                    'account_id': x.account,
                                    if (x.dr > 0) 'debit': x.dr,
                                    if (x.cr > 0) 'credit': x.cr,
                                    'party_id': ?x.party,
                                    if (x.memo.isNotEmpty) 'memo': x.memo,
                                  },
                              ],
                            };
                            await (old == null ? repo.createJournal(body) : repo.updateJournal('${old['id']}', body));
                            if (c.mounted) Navigator.pop(c, true);
                          } catch (e) {
                            set(() {
                              saving = false;
                              err = bookError(l, e);
                            });
                          }
                        },
                  child: Text(l.save),
                ),
              ],
            ),
            body: ContentWidth(
              child: ListView(
                padding: const EdgeInsets.all(Tokens.md),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: DateButton(label: l.date, value: date, onPicked: (v) => set(() => date = v)),
                  ),
                  const SizedBox(height: Tokens.sm),
                  TextField(
                    key: const Key('journal-narration'),
                    controller: narration,
                    maxLength: 500,
                    decoration: InputDecoration(labelText: l.bk_narration),
                    onChanged: (_) => set(() {}),
                  ),
                  for (var i = 0; i < lines.length; i++)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(Tokens.sm),
                        child: Column(
                          children: [
                            DropdownButtonFormField<String>(
                              key: Key('journal-account-$i'),
                              initialValue: lines[i].account,
                              isExpanded: true,
                              decoration: InputDecoration(labelText: l.bk_account),
                              items: [
                                for (final a in accounts)
                                  DropdownMenuItem(
                                    value: a['id'] as String,
                                    child: Text('${a['code']} · ${a['name']}', overflow: TextOverflow.ellipsis),
                                  ),
                              ],
                              onChanged: (v) => set(() => lines[i].account = v),
                            ),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    key: Key('journal-debit-$i'),
                                    controller: lines[i].debit,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    inputFormatters: amountFmt,
                                    decoration: InputDecoration(labelText: l.bk_debit),
                                    onChanged: (_) => set(() {}),
                                  ),
                                ),
                                const SizedBox(width: Tokens.sm),
                                Expanded(
                                  child: TextField(
                                    key: Key('journal-credit-$i'),
                                    controller: lines[i].credit,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    inputFormatters: amountFmt,
                                    decoration: InputDecoration(labelText: l.bk_credit),
                                    onChanged: (_) => set(() {}),
                                  ),
                                ),
                                if (lines.length > 2)
                                  IconButton(
                                    tooltip: l.bk_removeLine,
                                    icon: const Icon(Icons.remove_circle_outline),
                                    onPressed: () => set(() => lines.removeAt(i)),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const Key('journal-add-line'),
                      icon: const Icon(Icons.add),
                      label: Text(l.bk_addLine),
                      onPressed: lines.length >= 100 ? null : () => set(() => lines.add(_Line())),
                    ),
                  ),
                  ListTile(
                    key: const Key('journal-balance'),
                    leading: Icon(balanced ? Icons.check_circle_outline : Icons.error_outline),
                    title: Text(balanced ? l.bk_balanced : l.bk_notBalanced(bookMoney(ref, c, (dr - cr).abs()))),
                  ),
                  if (err != null) Text(err!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
  return ok == true;
}
