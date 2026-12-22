import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/widgets/adaptive_fab.dart';
import '../../../shared/widgets/paged_list_view.dart' show ContentWidth, EmptyState;
import '../../assets/application/assets_controllers.dart';
import '../../insights/application/insights_controllers.dart';
import '../application/work_controllers.dart';
import '../data/work_repository.dart';
import 'record_sheet.dart';
import 'spray.dart';
import 'task_tile.dart';

/// Today tab (APP.md Screens): overdue and due-today tasks for me and my team, "All tasks", a weather card
/// (opens Weather; the weather call is cached offline), an open-alerts card (opens the inbox) and "+ Record".
/// Kept in the main bundle: it is the first screen after sign-in.
class TodayPage extends ConsumerWidget {
  const TodayPage({super.key});

  static Future<void> _done(BuildContext context, TodayController ctrl, WorkRow r) async {
    final changes = await doneChanges(context, r);
    if (changes == null) return;
    try {
      await ctrl.markDone(r, changes);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final t = Theme.of(context).textTheme;
    final today = ref.watch(todayProvider);
    final ctrl = ref.read(todayProvider.notifier);
    final canDone = ref.watch(canProvider('activities.edit'));
    final canRecord = recordOptions((c) => ref.watch(canProvider(c)), seeMoney: ref.watch(seeMoneyProvider)).isNotEmpty;
    final canTasks = ref.watch(canProvider('activities.view'));
    final canWeather = ref.watch(canProvider('weather.view'));
    final canAlerts = ref.watch(canProvider('alerts.view'));
    Future<void> refresh() async {
      if (canWeather) ref.invalidate(weatherProvider);
      if (canAlerts) ref.invalidate(alertsProvider);
      await ctrl.refresh();
    }

    return Scaffold(
      appBar: AppBar(title: Text(l.today)),
      floatingActionButton: !canRecord
          ? null
          : AdaptiveFab(key: const Key('record'), onPressed: () => showRecordSheet(context, ref), icon: Icons.add, label: l.record),
      body: ContentWidth(
        child: RefreshIndicator(
          onRefresh: refresh,
          child: today.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => ListView(
              children: [EmptyState(icon: Icons.cloud_off_outlined, title: ApiException.from(e).message)],
            ),
            data: (d) => ListView(
              padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.md, Tokens.md, fabClearance),
              children: [
                if (d.fromCache)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Tokens.sm),
                    child: Text(l.offlineData),
                  ),
                if (canWeather) const _WeatherCard(),
                if (canAlerts) const _AlertsCard(),
                if (d.overdue.isEmpty && d.dueToday.isEmpty) EmptyState(icon: Icons.wb_sunny_outlined, title: l.nothingDue, message: l.nothingDueBody),
                if (d.overdue.isNotEmpty) ...[
                  Text('${l.overdue} (${d.overdueTotal})', key: const Key('today-overdue'), style: t.titleMedium),
                  for (final r in d.overdue)
                    TaskTile(
                      row: r,
                      onTap: r.pending ? null : () => context.push('/more/work/task/${r.id}'),
                      onDone: canDone ? () => _done(context, ctrl, r) : null,
                    ),
                  if (d.overdueTotal > d.overdue.length)
                    Padding(
                      padding: const EdgeInsets.only(top: Tokens.xs),
                      child: Text(l.overdueMore(d.overdueTotal - d.overdue.length), key: const Key('today-overdue-more')),
                    ),
                  const SizedBox(height: Tokens.md),
                ],
                if (d.dueToday.isNotEmpty) ...[
                  Text('${l.dueToday} (${d.dueToday.length})', style: t.titleMedium),
                  for (final r in d.dueToday)
                    TaskTile(
                      row: r,
                      onTap: r.pending ? null : () => context.push('/more/work/task/${r.id}'),
                      onDone: canDone ? () => _done(context, ctrl, r) : null,
                    ),
                ],
                if (canTasks)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const Key('today-all-tasks'),
                      onPressed: () => context.push('/more/work'),
                      icon: const Icon(Icons.list_alt_outlined),
                      label: Text(l.today_allTasks),
                    ),
                  ),
                if (d.openObservations != null && d.openObservations! > 0) ...[
                  const SizedBox(height: Tokens.md),
                  Card(
                    child: ListTile(leading: const Icon(Icons.bug_report_outlined), title: Text(l.openObservations(d.openObservations!))),
                  ),
                ],
                const SizedBox(height: 80),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _num(num? n) => n == null ? '–' : (n == n.roundToDouble() ? n.toInt().toString() : n.toStringAsFixed(1));

/// Today's weather and the next two days; tap → More › Weather. Hidden while loading or when there is none.
class _WeatherCard extends ConsumerWidget {
  const _WeatherCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final d = ref.watch(weatherProvider).value;
    if (d == null) return const SizedBox.shrink();
    final fc = (d['forecast'] as List? ?? const []).whereType<Map<dynamic, dynamic>>().toList();
    final days = (d['days'] as List? ?? const []).whereType<Map<dynamic, dynamic>>().toList();
    final today = fc.isNotEmpty ? fc.first : (days.isNotEmpty ? days.first : null);
    if (today == null) return const SizedBox.shrink();
    String line(Map<dynamic, dynamic> x) => [
      if (x['tmin'] != null || x['tmax'] != null) '${_num(x['tmin'] as num?)}–${_num(x['tmax'] as num?)} °C',
      if (x['rain_mm'] != null) '${_num(x['rain_mm'] as num?)} mm',
      if ((x['summary'] as String?)?.isNotEmpty == true) x['summary'],
    ].join(' · ');
    return Card(
      key: const Key('today-weather'),
      child: ListTile(
        leading: const Icon(Icons.wb_sunny_outlined),
        title: Text('${l.today_weatherToday}: ${line(today)}'),
        subtitle: fc.length < 2
            ? null
            : Text(
                [for (final x in fc.skip(1).take(2)) '${x['date'] ?? ''}: ${line(x)}'].join('\n'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/more/weather'),
      ),
    );
  }
}

/// Count of open (not yet seen) alerts; tap → the alerts inbox. Hidden while loading or offline without a copy.
class _AlertsCard extends ConsumerWidget {
  const _AlertsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final a = ref.watch(alertsProvider).value;
    if (a == null) return const SizedBox.shrink();
    final open = a.where((x) => x['status'] == 'open').length;
    return Card(
      key: const Key('today-alerts'),
      child: ListTile(
        leading: Icon(open > 0 ? Icons.notifications_active_outlined : Icons.notifications_none),
        title: Text(open > 0 ? l.today_openAlerts(open) : l.today_noAlerts),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/more/insights?tab=alerts'),
      ),
    );
  }
}
