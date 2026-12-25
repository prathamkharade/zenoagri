import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/preferences.dart';
import '../../app/theme/app_theme.dart';
import '../../core/access/org_access.dart';
import '../../core/config/env.dart';
import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/utils/save_file.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../shared/widgets/paged_list_view.dart';
import '../auth/application/auth_controller.dart';
import '../team/presentation/org_settings_dialog.dart';
import 'farm_deletion.dart';

/// Consent purposes shown to users. Keys must match backend togglePurposes (internal/users).
const _purposes = {
  'marketing': ('Product news by email', 'Occasional updates about new features.'),
  'analytics': ('Usage analytics', 'Anonymous statistics that help us improve the app.'),
  'crash_reports': ('Crash reports', 'Send diagnostics when the app crashes.'),
};

final _consentsProvider = FutureProvider.autoDispose<Map<String, bool>>((ref) async {
  final r = await ref.read(dioProvider).get<Map<String, dynamic>>('/v1/me/consents');
  return (r.data!['consents'] as Map).map((k, v) => MapEntry(k as String, v as bool));
});

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final prefs = ref.watch(preferencesProvider);
    final consents = ref.watch(_consentsProvider);
    final auth = ref.watch(authControllerProvider);
    final user = auth is AuthSignedIn ? auth.user : null;
    final member = user != null && !user.isPlatformAdmin;
    bool can(String code) => ref.watch(canProvider(code));

    return Scaffold(
      appBar: AppBar(title: Text(l.more)),
      body: ContentWidth(
        child: ListView(padding: const EdgeInsets.symmetric(vertical: Tokens.sm), children: [
          if (user != null) ListTile(leading: const CircleAvatar(child: Icon(Icons.person)), title: Text(user.displayName), subtitle: Text(user.username ?? user.email ?? '')),
          if (user != null && user.isPlatformAdmin)
            ListTile(leading: const Icon(Icons.admin_panel_settings_outlined), title: Text(l.adminPanel), onTap: () => context.go('/admin')),
          if (member) ...[
            for (final e in moreEntries)
              if (e.visible(can, seeMoney: ref.watch(seeMoneyProvider)))
                if (e.path == null)
                  _Header(e.label(l))
                else
                  ListTile(
                    key: Key(e.key),
                    leading: Icon(e.icon),
                    title: Text(e.label(l)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.go(e.path!),
                  ),
            if (can('settings.edit'))
              ListTile(key: const Key('more-farm-settings'), leading: const Icon(Icons.tune), title: Text(l.farmSettings), onTap: () => showOrgSettings(context, ref)),
          ],
          _Header(l.appearance),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Tokens.md),
            child: SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(value: ThemeMode.system, icon: const Icon(Icons.brightness_auto), label: Text(AppLocalizations.of(context).themeAuto)),
                ButtonSegment(value: ThemeMode.light, icon: const Icon(Icons.light_mode), label: Text(AppLocalizations.of(context).themeLight)),
                ButtonSegment(value: ThemeMode.dark, icon: const Icon(Icons.dark_mode), label: Text(AppLocalizations.of(context).themeDark)),
              ],
              selected: {prefs.themeMode},
              onSelectionChanged: (s) => ref.read(preferencesProvider.notifier).setThemeMode(s.first),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.language),
            title: Text(l.language),
            trailing: DropdownButton<String>(
              value: prefs.locale?.languageCode ?? '',
              underline: const SizedBox.shrink(),
              items: [
                DropdownMenuItem(value: '', child: Text(l.systemDefault)),
                for (final loc in AppLocalizations.supportedLocales)
                  DropdownMenuItem(value: loc.languageCode, child: Text(_languageNames[loc.languageCode] ?? loc.languageCode)),
              ],
              onChanged: (v) => ref.read(preferencesProvider.notifier).setLocale(v == null || v.isEmpty ? null : Locale(v)),
            ),
          ),
          _Header(l.privacy),
          consents.when(
            loading: () => const ListTile(title: LinearProgressIndicator()),
            error: (e, _) => ListTile(title: Text(ApiException.from(e).message), trailing: TextButton(onPressed: () => ref.invalidate(_consentsProvider), child: Text(l.retry))),
            data: (c) => Column(children: [
              for (final p in _purposes.entries)
                SwitchListTile(
                  title: Text(p.value.$1),
                  subtitle: Text(p.value.$2),
                  value: c[p.key] ?? false,
                  onChanged: (v) async {
                    await ref.read(dioProvider).put<void>('/v1/me/consents', data: {'purpose': p.key, 'granted': v});
                    ref.invalidate(_consentsProvider);
                  },
                ),
            ]),
          ),
          ListTile(leading: const Icon(Icons.download_outlined), title: Text(l.downloadData), onTap: () => _export(context, ref)),
          ListTile(leading: const Icon(Icons.policy_outlined), title: Text(AppLocalizations.of(context).privacyPolicy), onTap: () => launchUrl(Uri.parse(Env.privacyUrl))),
          ListTile(leading: const Icon(Icons.gavel_outlined), title: Text(AppLocalizations.of(context).terms), onTap: () => launchUrl(Uri.parse(Env.termsUrl))),
          ListTile(
            key: const Key('more-licences'),
            leading: const Icon(Icons.description_outlined),
            title: Text(AppLocalizations.of(context).openSourceLicences),
            onTap: () => showLicensePage(context: context, applicationName: Env.appName, applicationVersion: Env.appVersion),
          ),
          const Divider(),
          ListTile(leading: const Icon(Icons.logout), title: Text(l.signOut), onTap: () => ref.read(authControllerProvider.notifier).signOut()),
          ListTile(leading: const Icon(Icons.devices), title: Text(l.signOutEverywhere), onTap: () => ref.read(authControllerProvider.notifier).signOut(everywhere: true)),
          ListTile(
            leading: Icon(Icons.delete_forever_outlined, color: Theme.of(context).colorScheme.error),
            title: Text(l.deleteAccount, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            onTap: () => _delete(context, ref),
          ),
          if (user != null && !user.isPlatformAdmin && (ref.watch(orgAccessProvider).value?.isOwner ?? false))
            const FarmDeletionTile(),
          const SizedBox(height: Tokens.lg),
          Center(child: Text('${Env.appName} ${Env.appVersion}', style: Theme.of(context).textTheme.bodySmall)),
        ]),
      ),
    );
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    try {
      final r = await ref.read(dioProvider).get<List<int>>('/v1/me/export', options: Options(responseType: ResponseType.bytes));
      final where = await saveFile(Uint8List.fromList(r.data!), 'my-data.json', 'application/json');
      if (context.mounted) showError(context, 'Saved to $where');
    } catch (e) {
      if (context.mounted) showError(context, ApiException.from(e).message);
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final l = AppLocalizations.of(context);
    final c = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.deleteAccount),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(l.deleteAccountBody),
          const SizedBox(height: Tokens.md),
          TextField(controller: c, decoration: const InputDecoration(hintText: 'DELETE')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l.cancel)),
          ValueListenableBuilder(
            valueListenable: c,
            builder: (_, v, _) => FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
              onPressed: v.text == 'DELETE' ? () => Navigator.pop(ctx, true) : null,
              child: Text(l.deleteAccount),
            ),
          ),
        ],
      ),
    );
    c.dispose();
    if (ok != true) return;
    try {
      await ref.read(dioProvider).delete<void>('/v1/me', data: {'confirm': 'DELETE'});
      await ref.read(authControllerProvider.notifier).forgetLocally();
    } catch (e) {
      if (context.mounted) showError(context, ApiException.from(e).message);
    }
  }
}

/// One row of the More tab (M14): each opens its own screen. A row with no [path] is a heading, shown when any
/// row under it is. Order and paths are the navigation contract (tests check every old Settings item is here).
class MoreEntry {
  const MoreEntry(this.key, this.icon, this.label, this.path, this.codes, {this.money = false});
  final String key;
  final IconData icon;
  final String Function(AppLocalizations) label;
  final String? path;

  /// Any one of these codes shows the row; empty = everyone in a farm. A heading lists the codes of its rows.
  final List<String> codes;

  /// Also needs see_money (amounts are the whole screen).
  final bool money;

  bool visible(bool Function(String) can, {bool seeMoney = true}) =>
      (!money || seeMoney) && (codes.isEmpty || codes.any(can));
}

const _buyingCodes = ['purchases.view', 'trips.view', 'parties.view', 'market.view'];
final moreEntries = <MoreEntry>[
  MoreEntry('more-farm', Icons.agriculture_outlined, (l) => l.farm, '/more/farm', const ['structure.view']),
  MoreEntry('more-work', Icons.task_alt_outlined, (l) => l.work, '/more/work', const ['activities.view']),
  MoreEntry('more-harvest', Icons.shopping_basket_outlined, (l) => l.harvestSales, '/more/sales', const ['harvest.view', 'sales.view']),
  MoreEntry('more-books', Icons.menu_book_outlined, (l) => l.bk_books, '/more/books', const ['ledger.view'], money: true),
  MoreEntry('more-insights', Icons.insights_outlined, (l) => l.insights, '/more/insights', const ['reports.view', 'alerts.view']),
  MoreEntry('more-ask', Icons.smart_toy_outlined, (l) => l.askFarm, '/more/ask', const ['reports.view']),
  MoreEntry('more-weather', Icons.cloud_outlined, (l) => l.weather, '/more/weather', const ['weather.view']),
  MoreEntry('more-assets', Icons.precision_manufacturing_outlined, (l) => l.nav_machinesMeters, '/more/machines',
      const ['assets.view', 'water.view', 'energy.view', 'sensors.view', 'tests.view']),
  MoreEntry('more-records', Icons.folder_shared_outlined, (l) => l.records, '/more/records',
      const ['cover.view', 'knowledge.view', 'documents.view', 'risks.view', 'waste.view']),
  MoreEntry('more-gate', Icons.door_front_door_outlined, (l) => l.vis_title, '/more/visitors', const ['visitors.view']),
  MoreEntry('more-files', Icons.perm_media_outlined, (l) => l.files, '/more/files', const []),
  MoreEntry('more-team', Icons.manage_accounts_outlined, (l) => l.team, '/more/team', const ['members.view', 'people.view', 'roles.view', 'attendance.view']),
  MoreEntry('more-approvals', Icons.verified_outlined, (l) => l.approvals, '/more/approvals', const ['approvals.view']),
  MoreEntry('more-h-buying', Icons.local_shipping_outlined, (l) => l.nav_buying, null, _buyingCodes),
  MoreEntry('more-requests', Icons.playlist_add_check, (l) => l.nav_purchaseRequests, '/more/buying/requests', const ['purchases.view']),
  MoreEntry('more-rfqs', Icons.request_quote_outlined, (l) => l.nav_rfqsQuotes, '/more/buying/rfqs', const ['purchases.view']),
  MoreEntry('more-trips', Icons.local_shipping_outlined, (l) => l.trips, '/more/buying/trips', const ['trips.view']),
  MoreEntry('more-parties', Icons.handshake_outlined, (l) => l.nav_vendorsParties, '/more/buying/parties', const ['parties.view']),
  MoreEntry('more-prices', Icons.trending_up, (l) => l.mp_tab, '/more/buying/prices', const ['market.view']),
  MoreEntry('more-h-settings', Icons.settings_outlined, (l) => l.settings, null, const []),
  MoreEntry('more-names', Icons.label_outline, (l) => l.mod_catalog, '/more/names', const ['catalog.create', 'catalog.edit']),
  MoreEntry('more-alert-settings', Icons.rule_outlined, (l) => l.alertsCosts, '/more/alerts', const ['alerts.view']),
  MoreEntry('more-notifications', Icons.notifications_outlined, (l) => l.notifications, '/more/notifications', const []),
];

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.lg, Tokens.md, Tokens.sm),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

/// Each language named in its own script, so a user can find theirs whatever the current language is.
const _languageNames = {'en': 'English', 'hi': 'हिन्दी'};
