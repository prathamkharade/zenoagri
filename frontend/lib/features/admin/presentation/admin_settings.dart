import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/preferences.dart';
import '../../../app/theme/app_theme.dart';
import '../../../core/config/env.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../shared/widgets/paged_list_view.dart';
import '../../auth/application/auth_controller.dart';
import 'admin_demo.dart';

/// Admin → Settings (M15): only what platform staff need for their own account, instead of the farmers' More page:
/// who is signed in, the theme, changing the password, signing out (here / everywhere); the demo farm card for
/// super_admin and support. English-only, like the rest of the panel.
class AdminSettingsTab extends ConsumerWidget {
  const AdminSettingsTab({super.key, required this.ops, required this.superAdmin});
  final bool ops;
  final bool superAdmin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final user = auth is AuthSignedIn ? auth.user : null;
    final prefs = ref.watch(preferencesProvider);
    return ContentWidth(
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: Tokens.sm),
        children: [
          if (user != null)
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.person)),
              title: Text(user.displayName),
              subtitle: Text('${user.username ?? user.email ?? ''} · ${user.platformRole}'),
            ),
          if (ops) DemoCard(canReset: superAdmin),
          const _Header('Appearance'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Tokens.md),
            child: SegmentedButton<ThemeMode>(
              key: const Key('admin-theme'),
              segments: const [
                ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto), label: Text('Auto')),
                ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode), label: Text('Light')),
                ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode), label: Text('Dark')),
              ],
              selected: {prefs.themeMode},
              onSelectionChanged: (s) => ref.read(preferencesProvider.notifier).setThemeMode(s.first),
            ),
          ),
          const _Header('Account'),
          ListTile(
            key: const Key('admin-change-password'),
            leading: const Icon(Icons.password),
            title: const Text('Change password'),
            subtitle: const Text('Your other devices are signed out'),
            onTap: () => _changePassword(context, ref),
          ),
          ListTile(
            key: const Key('admin-sign-out'),
            leading: const Icon(Icons.logout),
            title: const Text('Sign out'),
            onTap: () => ref.read(authControllerProvider.notifier).signOut(),
          ),
          ListTile(
            key: const Key('admin-sign-out-everywhere'),
            leading: const Icon(Icons.devices),
            title: const Text('Sign out everywhere'),
            onTap: () => ref.read(authControllerProvider.notifier).signOut(everywhere: true),
          ),
          const SizedBox(height: Tokens.lg),
          Center(child: Text('${Env.appName} ${Env.appVersion}', style: Theme.of(context).textTheme.bodySmall)),
        ],
      ),
    );
  }

  Future<void> _changePassword(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final current = TextEditingController();
    final next = TextEditingController();
    final body = await showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Change password'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('admin-pw-current'),
                controller: current,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Current password'),
              ),
              const SizedBox(height: Tokens.sm),
              TextField(
                key: const Key('admin-pw-new'),
                controller: next,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'New password (at least 10 characters)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ListenableBuilder(
            listenable: Listenable.merge([current, next]),
            builder: (_, _) => FilledButton(
              key: const Key('admin-pw-save'),
              onPressed: current.text.isEmpty || next.text.length < 10
                  ? null
                  : () => Navigator.pop(ctx, {'current_password': current.text, 'new_password': next.text}),
              child: const Text('Change'),
            ),
          ),
        ],
      ),
    );
    current.dispose();
    next.dispose();
    if (body == null) return;
    try {
      await ref.read(dioProvider).post<void>('/v1/auth/password/change', data: body);
      messenger.showSnackBar(const SnackBar(content: Text('Password changed')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    }
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Tokens.md, Tokens.lg, Tokens.md, Tokens.sm),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
  );
}
