import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/pagination/paged.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../../shared/widgets/record_form.dart' show ymd;
import '../data/money_repository.dart';
import 'money_page.dart' show AttendanceRoster;
import 'money_widgets.dart';

const attStatuses = ['present', 'half', 'absent', 'leave', 'off'];

/// The mark of a status: a colour and a letter-like icon, never colour alone (RULES §14).
(Color, IconData) attMark(BuildContext context, String s) {
  final c = StatusColors.of(context);
  return switch (s) {
    'present' => (c.ok, Icons.check),
    'half' => (c.warn, Icons.contrast),
    'absent' => (c.danger, Icons.close),
    'leave' => (c.info, Icons.beach_access_outlined),
    _ => (Theme.of(context).colorScheme.outline, Icons.remove),
  };
}

/// Every worker the member may mark (id, name, active), former ones too: their days stay readable.
final attendanceRosterProvider = FutureProvider.autoDispose<List<({String id, String name, bool active})>>((ref) async {
  final r = await ref.read(moneyRepositoryProvider).get('/v1/attendance-roster');
  return [
    for (final x in (r.json['items'] as List? ?? const []).cast<Map<dynamic, dynamic>>())
      (id: x['id'] as String, name: x['name'] as String? ?? '', active: x['active'] != false),
  ];
});

/// One worker's marks of one month, by day of the month.
final attendanceMonthProvider = FutureProvider.autoDispose.family<Map<int, MoneyRow>, (String, DateTime)>((ref, k) async {
  final (person, month) = k;
  final p = await ref
      .read(moneyRepositoryProvider)
      .list(
        '/v1/attendance',
        ListQuery(
          sort: '-date',
          limit: 40,
          filters: {
            'person_id': person,
            'date][gte': ymd(month),
            'date][lte': ymd(DateTime(month.year, month.month + 1, 0)),
          },
        ),
        null,
      );
  return {for (final r in p.items) DateTime.parse(r.json['date'] as String).day: r};
});

/// More → People & access → Attendance: the whole crew on one day, or one worker's month as a calendar.
class AttendanceTab extends ConsumerStatefulWidget {
  const AttendanceTab({super.key, this.personId});

  /// Opens the calendar of this worker (from the worker's page).
  final String? personId;

  @override
  ConsumerState<AttendanceTab> createState() => _AttendanceTabState();
}

class _AttendanceTabState extends ConsumerState<AttendanceTab> {
  late bool _calendar = widget.personId != null || !ref.read(canProvider('attendance.create'));

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      children: [
        if (ref.watch(canProvider('attendance.create')))
          Padding(
            padding: const EdgeInsets.all(Tokens.sm),
            child: SegmentedButton<bool>(
              key: const Key('att-view'),
              segments: [
                ButtonSegment(value: false, icon: const Icon(Icons.fact_check_outlined), label: Text(l.attDaily)),
                ButtonSegment(value: true, icon: const Icon(Icons.calendar_month_outlined), label: Text(l.attCalendar)),
              ],
              selected: {_calendar},
              onSelectionChanged: (s) => setState(() => _calendar = s.first),
            ),
          ),
        Expanded(child: _calendar ? AttendanceCalendar(personId: widget.personId) : const AttendanceRoster()),
      ],
    );
  }
}

/// A worker's month: a coloured mark on each day, totals below. Tap a day to correct it.
class AttendanceCalendar extends ConsumerStatefulWidget {
  const AttendanceCalendar({super.key, this.personId});
  final String? personId;

  @override
  ConsumerState<AttendanceCalendar> createState() => _AttendanceCalendarState();
}

class _AttendanceCalendarState extends ConsumerState<AttendanceCalendar> {
  late String? _person = widget.personId;
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  /// Marks waiting to sync (offline): shown until the server's own row arrives.
  final _queued = <String, String>{};

  void _shift(int by) => setState(() => _month = DateTime(_month.year, _month.month + by));

  Future<void> _tap(String person, DateTime day, MoneyRow? row) async {
    final l = AppLocalizations.of(context);
    final now = _queued['$person ${ymd(day)}'] ?? row?.status;
    final canClear = row != null && ref.read(canProvider('attendance.delete'));
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sc) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(MaterialLocalizations.of(sc).formatFullDate(day), style: Theme.of(sc).textTheme.titleMedium)),
            for (final s in attStatuses)
              ListTile(
                key: Key('att-pick-$s'),
                leading: Icon(attMark(sc, s).$2, color: attMark(sc, s).$1),
                title: Text(attLabel(l, s)),
                trailing: now == s ? const Icon(Icons.radio_button_checked) : null,
                onTap: () => Navigator.of(sc).pop(s),
              ),
            if (canClear)
              ListTile(
                key: const Key('att-pick-clear'),
                leading: const Icon(Icons.delete_outline),
                title: Text(l.attClear),
                onTap: () => Navigator.of(sc).pop(''),
              ),
          ],
        ),
      ),
    );
    if (pick == null || pick == now || !mounted) return;
    final repo = ref.read(moneyRepositoryProvider);
    try {
      if (pick.isEmpty) {
        await repo.sendJson('DELETE', '/v1/attendance/${row!.id}');
      } else {
        final saved = await repo.attendanceDay(ymd(day), [
          {'person_id': person, 'status': pick},
        ]);
        if (!mounted) return;
        if (saved == null) {
          setState(() => _queued['$person ${ymd(day)}'] = pick);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.savedOffline)));
          return;
        }
      }
      _queued.remove('$person ${ymd(day)}');
      ref.invalidate(attendanceMonthProvider((person, _month)));
    } catch (e) {
      if (mounted) showMoneyError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final roster = ref.watch(attendanceRosterProvider);
    return switch (roster) {
      AsyncValue(value: final people?) when people.isEmpty => EmptyState(icon: Icons.groups_outlined, title: l.noWorkers),
      AsyncValue(value: final people?) => _view(context, l, people),
      AsyncError(:final error) => ErrorState(
        message: ApiException.from(error).message,
        onRetry: () => ref.invalidate(attendanceRosterProvider),
      ),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }

  Widget _view(BuildContext context, AppLocalizations l, List<({String id, String name, bool active})> people) {
    final person = people.any((p) => p.id == _person)
        ? _person!
        : (people.where((p) => p.active).firstOrNull ?? people.first).id;
    final ml = MaterialLocalizations.of(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = DateUtils.getDaysInMonth(_month.year, _month.month);
    final lead = DateUtils.firstDayOffset(_month.year, _month.month, ml);
    final data = ref.watch(attendanceMonthProvider((person, _month)));
    final marks = data.value ?? const <int, MoneyRow>{};
    final canMark = ref.watch(canProvider('attendance.create'));
    String? status(int d) => _queued['$person ${ymd(DateTime(_month.year, _month.month, d))}'] ?? marks[d]?.status;
    final count = {for (final s in attStatuses) s: 0};
    for (var d = 1; d <= days; d++) {
      final s = status(d);
      if (s != null) count[s] = (count[s] ?? 0) + 1;
    }
    final worked = count['present']! + count['half']! / 2;
    final past = _month.isAfter(today) ? 0 : (DateTime(_month.year, _month.month, days).isAfter(today) ? today.day : days);
    final unmarked = (past - [for (var d = 1; d <= past; d++) status(d)].nonNulls.length).clamp(0, days);

    Widget cell(int d) {
      final day = DateTime(_month.year, _month.month, d);
      final s = status(d);
      final future = day.isAfter(today);
      final mark = s == null ? null : attMark(context, s);
      final label = '${ml.formatFullDate(day)}: ${s == null ? l.attNotMarked : attLabel(l, s)}';
      return Semantics(
        button: canMark && !future,
        label: label,
        excludeSemantics: true,
        child: InkWell(
          key: Key('att-day-$d'),
          borderRadius: BorderRadius.circular(8),
          onTap: canMark && !future && data.hasValue ? () => _tap(person, day, marks[d]) : null,
          child: Container(
            margin: const EdgeInsets.all(2),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: mark?.$1.withValues(alpha: .18),
              border: Border.all(
                color: day == today
                    ? Theme.of(context).colorScheme.primary
                    : mark?.$1 ?? Theme.of(context).colorScheme.outlineVariant,
                width: day == today ? 2 : 1,
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            child: FittedBox(
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('$d', style: TextStyle(color: future ? Theme.of(context).disabledColor : null)),
                    Icon(mark?.$2 ?? Icons.circle_outlined, size: 18, color: mark?.$1 ?? Colors.transparent),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return ContentWidth(
      child: ListView(
        key: const Key('att-calendar'),
        padding: const EdgeInsets.fromLTRB(Tokens.sm, Tokens.sm, Tokens.sm, Tokens.xl),
        children: [
          DropdownButtonFormField<String>(
            key: ValueKey('att-person-$person'),
            initialValue: person,
            isExpanded: true,
            decoration: InputDecoration(labelText: l.chooseWorker),
            items: [
              for (final p in people)
                DropdownMenuItem(
                  value: p.id,
                  child: Text(p.active ? p.name : l.attLeftWorker(p.name), overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => _person = v),
          ),
          Row(
            children: [
              IconButton(
                key: const Key('att-prev'),
                tooltip: l.prevMonth,
                icon: const Icon(Icons.chevron_left),
                onPressed: () => _shift(-1),
              ),
              Expanded(
                child: Text(
                  ml.formatMonthYear(_month),
                  key: const Key('att-month'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                key: const Key('att-next'),
                tooltip: l.nextMonth,
                icon: const Icon(Icons.chevron_right),
                onPressed: _month.year == now.year && _month.month == now.month ? null : () => _shift(1),
              ),
            ],
          ),
          SizedBox(height: 4, child: data.isLoading ? const LinearProgressIndicator() : null),
          if (data.hasError && !data.isLoading)
            ErrorState(
              message: ApiException.from(data.error!).message,
              onRetry: () => ref.invalidate(attendanceMonthProvider((person, _month))),
            )
          else ...[
            Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Text(
                      ml.narrowWeekdays[(ml.firstDayOfWeekIndex + i) % 7],
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
            GridView.count(
              crossAxisCount: 7,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: MediaQuery.sizeOf(context).width > 600 ? 1.5 : 0.85,
              children: [for (var i = 0; i < lead; i++) const SizedBox.shrink(), for (var d = 1; d <= days; d++) cell(d)],
            ),
            const SizedBox(height: Tokens.md),
            Text(
              l.attTotalDays(worked == worked.roundToDouble() ? '${worked.round()}' : '$worked'),
              key: const Key('att-worked'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: Tokens.sm),
            Wrap(
              spacing: Tokens.sm,
              runSpacing: Tokens.xs,
              children: [
                for (final s in attStatuses)
                  Chip(
                    key: Key('att-total-$s'),
                    avatar: Icon(attMark(context, s).$2, size: 18, color: attMark(context, s).$1),
                    label: Text('${attLabel(l, s)}: ${count[s]}'),
                  ),
                if (unmarked > 0) Chip(key: const Key('att-total-none'), label: Text('${l.attNotMarked}: $unmarked')),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
