import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/access/org_access.dart';
import '../../../core/network/api_exception.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../shared/data/entity_api.dart';
import '../../../shared/widgets/adaptive_fab.dart';
import '../../../shared/widgets/confirm.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../../shared/widgets/record_form.dart';
import '../../auth/application/auth_controller.dart';
import '../../money/presentation/attendance_calendar.dart';
import '../application/team_controllers.dart';
import '../data/team_repository.dart';
import 'workers_tab.dart';

void _snack(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

void _error(BuildContext context, Object e) => _snack(context, ApiException.from(e).message);

/// More → People & access: members (logins, on their own or for a worker), workers and their records, roles (what a
/// member can see and do) and the crew's attendance. Tabs the role cannot view are left out.
class TeamPage extends ConsumerStatefulWidget {
  const TeamPage({super.key, this.initialTab});

  /// members, workers, roles or attendance (`?tab=`).
  final String? initialTab;

  @override
  ConsumerState<TeamPage> createState() => _TeamPageState();
}

class _TeamPageState extends ConsumerState<TeamPage> with TickerProviderStateMixin {
  TabController? _tc;
  List<String> _tabs = const [];

  /// The shell keeps this page alive: a later `/more/team?tab=…` link switches the tab.
  @override
  void didUpdateWidget(TeamPage old) {
    super.didUpdateWidget(old);
    if (widget.initialTab != old.initialTab) _show(widget.initialTab);
  }

  void _show(String? tab) {
    final i = _tabs.indexOf(tab ?? '');
    if (i >= 0) _tc?.index = i;
  }

  @override
  void dispose() {
    _tc?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final tabs = [
      if (ref.watch(canProvider('members.view'))) 'members',
      if (ref.watch(canProvider('people.view'))) 'workers',
      if (ref.watch(canProvider('roles.view'))) 'roles',
      if (ref.watch(canProvider('attendance.view'))) 'attendance',
    ];
    if (_tc == null || !listEquals(tabs, _tabs)) {
      final keep = _tc == null || _tabs.isEmpty ? widget.initialTab : _tabs[_tc!.index.clamp(0, _tabs.length - 1)];
      _tc?.dispose();
      _tc = TabController(length: tabs.length, vsync: this, initialIndex: math.max(0, tabs.indexOf(keep ?? '')))
        ..addListener(() => setState(() {}));
      _tabs = tabs;
    }
    final current = tabs.isEmpty ? '' : tabs[_tc!.index.clamp(0, tabs.length - 1)];
    final fab = switch (current) {
      'members' when ref.watch(canProvider('members.create')) => AdaptiveFab(
        key: const Key('team-add-member'),
        onPressed: () => addMember(context, ref),
        icon: Icons.person_add_alt,
        label: l.addMember,
      ),
      'workers' when ref.watch(canProvider('people.create')) => AdaptiveFab(
        key: const Key('team-add-worker'),
        onPressed: () => addWorker(context, ref),
        icon: Icons.person_add_alt,
        label: l.addWorker,
      ),
      'roles' when ref.watch(canProvider('roles.create')) => AdaptiveFab(
        key: const Key('team-add-role'),
        onPressed: () => context.push('/more/team/role'),
        icon: Icons.add,
        label: l.addRole,
      ),
      _ => null,
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(l.team),
        bottom: tabs.length < 2
            ? null
            : TabBar(
                controller: _tc,
                isScrollable: tabs.length > 2,
                tabs: [
                  for (final t in tabs)
                    Tab(
                      key: Key('team-tab-$t'),
                      text: switch (t) {
                        'members' => l.members,
                        'workers' => l.workers,
                        'roles' => l.roles,
                        _ => l.attendance,
                      },
                    ),
                ],
              ),
      ),
      floatingActionButton: fab,
      body: tabs.isEmpty
          ? EmptyState(icon: Icons.lock_outline, title: l.team)
          : TabBarView(
              controller: _tc,
              children: [
                for (final t in tabs)
                  switch (t) {
                    'members' => const _MembersList(),
                    'workers' => const WorkersTab(),
                    'roles' => const _RolesList(),
                    _ => const AttendanceTab(),
                  },
              ],
            ),
    );
  }
}

class _MembersList extends ConsumerWidget {
  const _MembersList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final state = ref.watch(membersProvider);
    final ctrl = ref.read(membersProvider.notifier);
    final auth = ref.watch(authControllerProvider);
    final canEdit = ref.watch(canProvider('members.edit')), canDelete = ref.watch(canProvider('members.delete'));
    return ContentWidth(
      child: PagedListView<Member>(
        state: state,
        onRefresh: ctrl.refresh,
        onLoadMore: ctrl.loadMore,
        tools: ListTools(ctrl, filters: [
          ListFilter('role_id', l.role, load: () async => [for (final r in await ref.read(rolesProvider.future)) (r.id, r.name)]),
          ListFilter('active', l.statusLabel, options: [('true', l.memberActive), ('false', l.memberInactive)]),
        ]),
        empty: EmptyState(icon: Icons.groups_outlined, title: l.noMembers),
        header: Padding(
          padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.sm, Tokens.md, 0),
          child: Text(l.addToMembersHint, style: Theme.of(context).textTheme.bodySmall),
        ),
        itemBuilder: (c, m) {
          final self = auth is AuthSignedIn && auth.user.id == m.id;
          return Card(
          child: ListTile(
            key: Key('member-${m.name}'),
            leading: Icon(m.isOwner ? Icons.verified_user_outlined : Icons.person_outline),
            title: Text(m.name),
            subtitle: Text(
              [
                m.roleName,
                if (m.title.isNotEmpty) m.title,
                m.username,
                if (!m.active) l.memberInactive,
                if (m.active && m.mustChangePassword) l.mustChangePw,
              ].join(' · '),
            ),
            onTap: canEdit ? () => editMember(context, ref, m) : null,
            trailing: self
                ? null
                : PopupMenuButton<String>(
                    key: Key('member-menu-${m.name}'),
                    tooltip: l.more,
                    enabled: canEdit || canDelete,
                    onSelected: (a) => switch (a) {
                      'edit' => editMember(context, ref, m),
                      'reset' => resetMemberPassword(context, ref, m),
                      _ => deleteMember(context, ref, m),
                    },
                    itemBuilder: (_) => [
                      if (canEdit) PopupMenuItem(key: const Key('menu-edit'), value: 'edit', child: Text(l.edit)),
                      if (canEdit) PopupMenuItem(key: const Key('menu-reset'), value: 'reset', child: Text(l.resetPassword)),
                      if (canDelete) PopupMenuItem(key: const Key('menu-delete'), value: 'delete', child: Text(l.delete)),
                    ],
                  ),
          ),
        );
        },
      ),
    );
  }
}

/// Add a member: type a name, or pick one of the workers who cannot sign in yet; a username and a role → the server
/// creates the login → the one-time password is shown.
Future<void> addMember(BuildContext context, WidgetRef ref) async {
  final l = AppLocalizations.of(context);
  final List<Role> roles;
  var workers = const <(String, String)>[];
  final String code;
  try {
    roles = await ref.read(rolesProvider.future);
    code = (await ref.read(orgInfoProvider.future))['code'] as String? ?? '';
  } catch (e) {
    if (context.mounted) _error(context, e);
    return;
  }
  if (ref.read(canProvider('people.view'))) {
    try {
      workers = [
        for (final w in await ref.read(entityApiProvider).rows('/v1/people?filter[active]=true&sort=name'))
          if (w['username'] == null) (w['id'] as String, w['name'] as String? ?? ''),
      ];
    } catch (_) {} // the member can still be typed
  }
  if (!context.mounted) return;
  final isOwner = ref.read(orgAccessProvider).value?.isOwner ?? false;
  final choices = [
    for (final r in roles)
      if (!r.isOwner || isOwner) r,
  ];
  final name = TextEditingController(), login = TextEditingController(), title = TextEditingController();
  String? roleId, workerId;
  var adult = false;
  final body = await showDialog<Map<String, dynamic>>(
    context: context,
    builder: (dc) => StatefulBuilder(
      builder: (dc, set) {
        final ok = name.text.trim().isNotEmpty && login.text.trim().isNotEmpty && roleId != null && adult;
        return AlertDialog(
          title: Text(l.addMember),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (workers.isNotEmpty)
                DropdownButtonFormField<String?>(
                  key: const Key('member-worker'),
                  initialValue: workerId,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: l.fromWorkersOptional),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('—')),
                    for (final (id, name) in workers)
                      DropdownMenuItem(
                        value: id,
                        child: Text(name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => set(() {
                    workerId = v;
                    name.text = v == null ? '' : workers.firstWhere((w) => w.$1 == v).$2;
                  }),
                ),
              TextField(
                key: const Key('member-name'),
                controller: name,
                enabled: workerId == null, // a chosen worker keeps their name
                decoration: InputDecoration(labelText: l.name),
                onChanged: (_) => set(() {}),
              ),
              TextField(
                key: const Key('member-login'),
                controller: login,
                autocorrect: false,
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9._-]'))],
                decoration: InputDecoration(
                  labelText: l.memberLogin,
                  helperText: l.memberLoginHelp(code),
                  helperMaxLines: 2,
                ),
                onChanged: (_) => set(() {}),
              ),
              DropdownButtonFormField<String>(
                key: const Key('member-role'),
                initialValue: roleId,
                isExpanded: true,
                decoration: InputDecoration(labelText: l.memberRole),
                items: [
                  for (final r in choices)
                    DropdownMenuItem(
                      value: r.id,
                      child: Text(r.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => set(() => roleId = v),
              ),
              TextField(
                controller: title,
                decoration: InputDecoration(labelText: l.memberTitle),
              ),
              CheckboxListTile(
                key: const Key('member-age'),
                contentPadding: EdgeInsets.zero,
                value: adult,
                title: Text(l.memberAge),
                onChanged: (v) => set(() => adult = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dc).pop(), child: Text(l.cancel)),
            FilledButton(
              key: const Key('member-save'),
              onPressed: !ok
                  ? null
                  : () => Navigator.of(dc).pop({
                      if (workerId != null) 'person_id': workerId else 'name': name.text.trim(),
                      'login': login.text.trim(),
                      'role_id': roleId,
                      if (title.text.trim().isNotEmpty) 'title': title.text.trim(),
                      'age_confirmed': true,
                    }),
              child: Text(l.save),
            ),
          ],
        );
      },
    ),
  );
  if (body == null || !context.mounted) return;
  try {
    final (m, pw) = await ref.read(teamRepositoryProvider).addMember(body);
    ref.invalidate(rolesProvider);
    refreshWorkers(ref);
    await ref.read(membersProvider.notifier).refresh();
    if (context.mounted) await showPassword(context, m.name, m.username, pw);
  } catch (e) {
    if (context.mounted) _error(context, e);
  }
}

/// Username + temporary password, once, with copy buttons.
Future<void> showPassword(BuildContext context, String name, String username, String password) {
  final l = AppLocalizations.of(context);
  Widget row(String label, String value, Key key) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: SelectableText(
      value,
      key: key,
      style: const TextStyle(fontFamily: 'monospace', fontSize: 18),
    ),
    trailing: IconButton(
      tooltip: l.copy,
      icon: const Icon(Icons.copy),
      onPressed: () async {
        await Clipboard.setData(ClipboardData(text: value));
        if (context.mounted) _snack(context, l.copied);
      },
    ),
  );
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dc) => AlertDialog(
      title: Text(l.tempPasswordTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.tempPasswordBody(name)),
          const SizedBox(height: Tokens.sm),
          row(l.memberLogin, username, const Key('member-username')),
          row(l.tempPasswordTitle, password, const Key('member-password')),
        ],
      ),
      actions: [
        FilledButton(key: const Key('member-done'), onPressed: () => Navigator.of(dc).pop(), child: Text(l.done)),
      ],
    ),
  );
}

/// Edit a member: name, username, role, title, farms they can see, who they report to and whether they can sign in;
/// reset their password. Yourself: only your name. The server refuses changes to an owner (unless you are one), to
/// someone whose role can do more than yours, and removing the last owner, with a message.
Future<void> editMember(BuildContext context, WidgetRef ref, Member m) async {
  final l = AppLocalizations.of(context);
  final api = ref.read(entityApiProvider);
  final auth = ref.read(authControllerProvider);
  final self = auth is AuthSignedIn && auth.user.id == m.id;
  final isOwner = ref.read(orgAccessProvider).value?.isOwner ?? false;
  List<Role> roles = const [];
  List<(String, String)> farms = const [], people = const [];
  if (!self) {
    try {
      roles = await ref.read(rolesProvider.future);
    } catch (_) {} // roles.view missing: the role cannot be changed here
    try {
      farms = await api.options('/v1/farms', (x) => x['name'] as String? ?? '');
      people = await api.members();
    } catch (_) {}
  }
  if (!context.mounted) return;
  final scope = (m.json['scope'] as Map?)?.cast<String, dynamic>();
  final finer = ((scope?['blocks'] as List?) ?? const []).isNotEmpty || ((scope?['fields'] as List?) ?? const []).isNotEmpty;
  final login = m.username.contains('.') ? m.username.substring(m.username.indexOf('.') + 1) : m.username;
  final body = await showRecordForm(
    context,
    title: l.editMember,
    keyPrefix: 'member',
    initial: {...m.json, 'login': login, 'farms': (scope?['farms'] as List?) ?? const []},
    fields: [
      FieldSpec('name', l.name, FieldKind.text, required: true, helper: self ? l.memberIsYou : null),
      if (!self) ...[
        FieldSpec('login', l.memberLogin, FieldKind.text, required: true),
        if (roles.isNotEmpty)
          FieldSpec(
            'role_id',
            l.memberRole,
            FieldKind.choice,
            required: true,
            options: [
              for (final r in roles)
                if (!r.isOwner || isOwner || r.id == m.roleId) (r.id, r.name),
            ],
          ),
        FieldSpec('title', l.memberTitle, FieldKind.text),
        if (farms.length > 1 && !m.isOwner && !finer)
          FieldSpec('farms', l.memberFarms, FieldKind.refs, load: () async => farms, helper: l.memberFarmsAll),
        if (people.length > 1)
          FieldSpec(
            'reports_to',
            l.reportsTo,
            FieldKind.ref,
            helper: l.reportsToHelp,
            load: () async => [
              for (final p in people)
                if (p.$1 != m.id) p,
            ],
          ),
        FieldSpec('active', l.memberActive, FieldKind.toggle),
      ],
    ],
  );
  if (body == null || body.isEmpty || !context.mounted) return;
  if (body.containsKey('farms')) {
    final f = (body.remove('farms') as List?) ?? const [];
    f.isEmpty ? body['clear_scope'] = true : body['scope'] = {'farms': f};
  }
  if (body.containsKey('reports_to') && body['reports_to'] == null) {
    body
      ..remove('reports_to')
      ..['clear_reports_to'] = true;
  }
  if (body.containsKey('title')) body['title'] ??= '';
  try {
    if (self) {
      await api.patch('/v1/me', 0, {'name': body['name']});
    } else {
      await ref.read(teamRepositoryProvider).updateMember(m.id, {...body, 'version': m.version});
    }
    ref.invalidate(rolesProvider);
    refreshWorkers(ref);
    await ref.read(membersProvider.notifier).refresh();
  } catch (e) {
    if (context.mounted) _error(context, e);
  }
}

Future<void> deleteMember(BuildContext context, WidgetRef ref, Member m) async {
  final l = AppLocalizations.of(context);
  if (!await confirmDelete(context, title: l.deleteMember, body: l.deleteMemberConfirm(m.name)) || !context.mounted) return;
  try {
    await ref.read(teamRepositoryProvider).removeMember(m.id);
    ref.invalidate(rolesProvider);
    refreshWorkers(ref);
    await ref.read(membersProvider.notifier).refresh();
  } catch (e) {
    if (context.mounted) _error(context, e);
  }
}

Future<void> resetMemberPassword(BuildContext context, WidgetRef ref, Member m) async {
  final l = AppLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (dc) => AlertDialog(
      content: Text(l.resetPasswordConfirm),
      actions: [
        TextButton(onPressed: () => Navigator.of(dc).pop(false), child: Text(l.cancel)),
        FilledButton(key: const Key('confirm-ok'), onPressed: () => Navigator.of(dc).pop(true), child: Text(l.resetPassword)),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  try {
    final pw = await ref.read(teamRepositoryProvider).resetPassword(m.id);
    if (context.mounted) await showPassword(context, m.name, m.username, pw);
    await ref.read(membersProvider.notifier).refresh();
  } catch (e) {
    if (context.mounted) _error(context, e);
  }
}

class _RolesList extends ConsumerWidget {
  const _RolesList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final roles = ref.watch(rolesProvider);
    return ContentWidth(
      child: roles.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) =>
            ErrorState(message: ApiException.from(e).message, onRetry: () => ref.invalidate(rolesProvider)),
        data: (items) => RefreshIndicator(
          onRefresh: () => ref.refresh(rolesProvider.future),
          child: ListView(
            padding: const EdgeInsets.only(bottom: fabClearance),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.sm, Tokens.md, 0),
                child: Text(l.rolesHint, style: Theme.of(context).textTheme.bodySmall),
              ),
              for (final r in items)
                Card(
                  child: ListTile(
                    key: Key('role-${r.name}'),
                    leading: Icon(r.isOwner ? Icons.verified_user_outlined : Icons.badge_outlined),
                    title: Text(r.name),
                    subtitle: Text(
                      [
                        l.roleMembers(r.members),
                        if (r.seeMoney) l.group_money,
                        if (r.visibility == 'assigned') l.visibilityAssigned,
                      ].join(' · '),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/more/team/role?id=${r.id}'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
