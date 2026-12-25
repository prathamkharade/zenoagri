// Shared helpers for the end-to-end tests (Android emulator / Chrome against the real API): app start, sign-in,
// TOTP, the API client, step logging and the failure wrapper. Each *_test.dart in this folder uses them.
import 'dart:ui' show PlatformDispatcher;

import 'package:app/app/app.dart';
import 'package:app/bootstrap.dart';
import 'package:app/core/config/env.dart';
import 'package:app/core/storage/local_cache.dart';
import 'package:app/core/storage/secure_store.dart';
import 'package:app/features/auth/application/auth_controller.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const e2eAdminUser = String.fromEnvironment('E2E_ADMIN_USER');
const e2eAdminPassword = String.fromEnvironment('E2E_ADMIN_PASSWORD');
const e2eTotpSecret = String.fromEnvironment('E2E_TOTP_SECRET');
const e2eNewPassword = 'e2e-owner-password-1';

Future<void> pumpUntil(WidgetTester t, Finder f, {Duration timeout = const Duration(seconds: 20)}) async {
  final start = DateTime.now(), end = start.add(timeout);
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 200));
    if (f.evaluate().isNotEmpty) {
      _acc('pumpUntil', start);
      _slow(start, 'pumpUntil $f');
      return;
    }
  }
  // Describe the screen so a failed run explains itself (no screenshot needed).
  final inputs = find
      .byType(EditableText)
      .evaluate()
      .map((e) => '"${(e.widget as EditableText).controller.text}"')
      .join(', ');
  final menu = find
      .byType(MenuItemButton)
      .evaluate()
      .map((e) => (e.widget as MenuItemButton).child)
      .whereType<Text>()
      .map((t) => t.data)
      .join(', ');
  final pickers = find
      .byType(DropdownMenu<String>)
      .evaluate()
      .map((e) {
        final d = e.widget as DropdownMenu<String>;
        return '${d.dropdownMenuEntries.length} entries (${d.dropdownMenuEntries.take(8).map((x) => x.label).join('/')})';
      })
      .join('; ');
  final focus = FocusManager.instance.primaryFocus?.toString() ?? 'none';
  final texts = find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().take(40).join(' | ');
  // Printed at once too: a run the script kills at its time limit never shows the failure message.
  debugPrint('E2E SCREEN (waiting for $f): $texts');
  throw TestFailure(
    'Timed out waiting for $f\n  texts: $texts\n  inputs: [$inputs]\n  menu items: [$menu]\n  pickers: [$pickers]\n  focus: $focus',
  );
}

/// Lets animations finish: pumps until no frame is pending (a route transition, a tab slide), at most 1 s, so a
/// spinner that animates forever cannot hold it (that is why it is not pumpAndSettle). It used to pump a fixed 1 s:
/// 160 calls per journey made that three quarters of the run.
Future<void> settle(WidgetTester t) async {
  final start = DateTime.now();
  await t.pump(const Duration(milliseconds: 50));
  for (var i = 0; i < 19 && t.binding.hasScheduledFrame; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
  _acc('settle', start);
}

/// Measuring aid: time spent per helper in the current journey, printed at its end (`E2E COST`).
final _cost = <String, (int, int)>{};
void _acc(String k, DateTime start) {
  final (n, ms) = _cost[k] ?? (0, 0);
  _cost[k] = (n + 1, ms + DateTime.now().difference(start).inMilliseconds);
}

void printCosts() {
  debugPrint('E2E COST ${_cost.entries.map((e) => '${e.key}=${e.value.$1}x/${e.value.$2}ms').join(' ')}');
  _cost.clear();
}

/// Last step reached; included in the failure message (on web, prints stay in the browser console).
var _reached = 'start';

/// Debugging aid: --dart-define=E2E_STOP_AFTER=STEP_NAME ends the flow (as a pass) when that step starts.
const _stopAfter = String.fromEnvironment('E2E_STOP_AFTER');

class _Stop implements Exception {}

/// Debugging aid: --dart-define=E2E_FAIL_AFTER=STEP_NAME fails there (checks that failures are reported).
const _failAfter = String.fromEnvironment('E2E_FAIL_AFTER');

/// In the browser, enterText does not reliably move focus first; tap the field, then type.
Future<void> typeInto(WidgetTester t, Finder field, String text) async {
  await t.tap(field);
  await t.pump(const Duration(milliseconds: 200));
  await t.enterText(field, text);
  await t.pump(const Duration(milliseconds: 200));
}

/// Picks [label] from a filterable DropdownMenu: type a filter, reopen the menu if the browser closed it, tap.
Future<void> pickFromMenu(WidgetTester t, String filter, String label) async {
  final picker = find.byType(DropdownMenu<String>);
  final item = find.widgetWithText(MenuItemButton, label);
  await typeInto(t, picker, filter);
  if (item.evaluate().isEmpty) {
    await t.tap(picker);
    await settle(t);
  }
  await pumpUntil(t, item);
  await t.tap(item);
  await settle(t);
}

/// Waits until no snackbar is showing (they sit over bottom-right buttons for ~4 s).
Future<void> noSnackBar(WidgetTester t) async {
  final start = DateTime.now();
  // Dismiss them (their text was already checked where it matters) instead of waiting ~4 s each.
  for (final e in find.byType(ScaffoldMessenger).evaluate()) {
    final m = (e as StatefulElement).state;
    if (m is ScaffoldMessengerState) m.clearSnackBars();
  }
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (find.byType(SnackBar).evaluate().isNotEmpty && DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 250));
  }
  _acc('noSnackBar', start);
  _slow(start, 'noSnackBar');
}

/// Measuring aid: a single wait over 2 s prints `E2E SLOW <ms> <what>`.
void _slow(DateTime start, String what) {
  final ms = DateTime.now().difference(start).inMilliseconds;
  if (ms > 2000) debugPrint('E2E SLOW $ms ${what.length > 160 ? what.substring(0, 160) : what}');
}

DateTime? _stepStart;

/// Prints how long the step that just ended took (`E2E TIME <ms> <step>`), for finding slow steps.
void stepTimeEnd() {
  if (_stepStart != null) {
    debugPrint('E2E TIME ${DateTime.now().difference(_stepStart!).inMilliseconds} $_reached');
  }
  _stepStart = null;
}

void step(String s) {
  if (s == _stopAfter) throw _Stop();
  if (s == _failAfter) throw TestFailure('forced failure at "$s"');
  stepTimeEnd();
  _reached = s;
  _stepStart = DateTime.now();
  debugPrint('E2E STEP: $s');
}

// ---- TOTP (RFC 6238, SHA-1, 30 s, 6 digits) — the server rejects a code used twice,
// so each sign-in waits for a fresh time step.
int _lastStep = -1;

List<int> _base32(String s) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  var bits = 0, value = 0;
  final out = <int>[];
  for (final ch in s.toUpperCase().replaceAll('=', '').split('')) {
    value = (value << 5) | alphabet.indexOf(ch);
    bits += 5;
    if (bits >= 8) {
      out.add((value >> (bits - 8)) & 0xff);
      bits -= 8;
    }
  }
  return out;
}

Future<String> freshTotp() async {
  var step = DateTime.now().millisecondsSinceEpoch ~/ 30000;
  while (step <= _lastStep) {
    await Future<void>.delayed(const Duration(seconds: 1));
    step = DateTime.now().millisecondsSinceEpoch ~/ 30000;
  }
  _lastStep = step;
  final msg = List<int>.generate(8, (i) => (step >> (8 * (7 - i))) & 0xff);
  final h = Hmac(sha1, _base32(e2eTotpSecret)).convert(msg).bytes;
  final o = h.last & 0x0f;
  final bin = ((h[o] & 0x7f) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3];
  return (bin % 1000000).toString().padLeft(6, '0');
}

// ---- API helper for steps without a screen yet
class Api {
  Api._(this.token, [this._relogin]);
  String token;

  /// Signs in again: the access token lives 15 min (ACCESS_TOKEN_TTL) and the flow runs longer (M14-B4).
  final Future<Api> Function()? _relogin;
  static final _dio = Dio(BaseOptions(baseUrl: Env.apiBaseUrl, validateStatus: (_) => true));

  /// The API allows 10 sign-in requests per minute per IP (a security control the test respects):
  /// on 429, wait and retry like a patient user.
  static Future<Response<Map<String, dynamic>>> _patient(Future<Response<Map<String, dynamic>>> Function() send) async {
    for (var i = 0; ; i++) {
      final r = await send();
      if (r.statusCode == 429) debugPrint('E2E SLOW 15000 rate limited (429), waiting');
      if (r.statusCode != 429 || i == 8) return r;
      await Future<void>.delayed(const Duration(seconds: 15));
    }
  }

  static Api? _admin;

  /// Platform admin sign-in for API calls (password + a fresh TOTP code). Kept for the whole run: every journey of
  /// the regression needs it, and a fresh TOTP step costs up to 30 s each time.
  static Future<Api> loginAdmin() async => _admin ??= await _loginAdminFresh();

  static Future<Api> _loginAdminFresh() async {
    final code = await freshTotp();
    final r = await _patient(
      () => _dio.post<Map<String, dynamic>>(
        '/v1/auth/login',
        data: {'username': e2eAdminUser, 'password': e2eAdminPassword, 'totp_code': code},
      ),
    );
    expect(r.statusCode, 200, reason: 'admin login: ${r.data}');
    return Api._(r.data!['access_token'] as String, _loginAdminFresh);
  }

  /// A sensor posting with its device token (no user session).
  static Future<(int, Map<String, dynamic>)> ingest(String deviceToken, Object body) async {
    final r = await _dio.post<Map<String, dynamic>>(
      '/v1/ingest',
      data: body,
      options: Options(headers: {'Authorization': 'Bearer $deviceToken'}),
    );
    return (r.statusCode!, r.data ?? const <String, dynamic>{});
  }

  /// A device call with its token (M10b: pull commands, ack).
  static Future<(int, Map<String, dynamic>)> device(
    String deviceToken,
    String method,
    String path, [
    Object? body,
  ]) async {
    final r = await _dio.request<Map<String, dynamic>>(
      path,
      data: body,
      options: Options(method: method, headers: {'Authorization': 'Bearer $deviceToken'}),
    );
    return (r.statusCode!, r.data ?? const <String, dynamic>{});
  }

  static Future<Api> login(String username, String password) async {
    final start = DateTime.now();
    try {
      return await _login(username, password);
    } finally {
      _acc('login', start);
    }
  }

  static Future<Api> _login(String username, String password) async {
    final r = await _patient(
      () => _dio.post<Map<String, dynamic>>('/v1/auth/login', data: {'username': username, 'password': password}),
    );
    expect(r.statusCode, 200, reason: 'login $username: ${r.data}');
    return Api._(r.data!['access_token'] as String, () => login(username, password));
  }

  Future<(int, Map<String, dynamic>)> call(String method, String path, [Object? body]) async {
    final start = DateTime.now();
    try {
      return await _call(method, path, body);
    } finally {
      _acc('api', start);
    }
  }

  Future<(int, Map<String, dynamic>)> _call(String method, String path, [Object? body]) async {
    Future<Response<Map<String, dynamic>>> send() => _patient(
      () => _dio.request<Map<String, dynamic>>(
        path,
        data: body,
        options: Options(method: method, headers: {'Authorization': 'Bearer $token'}),
      ),
    );
    var r = await send();
    if (r.statusCode == 401 && _relogin != null && !path.startsWith('/v1/auth/')) {
      token = (await _relogin()).token; // expired access token: sign in again, retry once
      r = await send();
    }
    return (r.statusCode!, r.data ?? const <String, dynamic>{});
  }
}

// ---- UI steps
Future<void> signIn(WidgetTester t, String username, String password, {bool totp = false}) async {
  await pumpUntil(t, find.widgetWithText(TextField, 'Username'));
  await typeInto(t, find.widgetWithText(TextField, 'Username'), username);
  await typeInto(t, find.widgetWithText(TextField, 'Password'), password);
  await _tapSignIn(t);
  if (totp) {
    await pumpUntil(t, find.widgetWithText(TextField, '6-digit code'));
    await typeInto(t, find.widgetWithText(TextField, '6-digit code'), await freshTotp());
    await _tapSignIn(t, refreshTotp: true);
  }
}

/// After sign-in the app returns to the previous page (e.g. Settings, which links to the panel).
Future<void> openAdminPanel(WidgetTester t) async {
  await pumpUntil(t, find.text('Admin panel'));
  if (find.text('Farms').evaluate().isEmpty) {
    await t.tap(find.text('Admin panel').first);
    await pumpUntil(t, find.text('Farms'));
  }
}

/// Taps "Sign in"; if the server rate-limits (10/min per IP), waits and tries again.
Future<void> _tapSignIn(WidgetTester t, {bool refreshTotp = false}) async {
  for (var i = 0; i < 8; i++) {
    await t.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await settle(t);
    await t.pump(const Duration(seconds: 1));
    if (find.textContaining('Too many requests').evaluate().isEmpty) return;
    await Future<void>.delayed(const Duration(seconds: 15));
    await t.pump(const Duration(seconds: 5)); // let the snackbar go
    if (refreshTotp) await typeInto(t, find.widgetWithText(TextField, '6-digit code'), await freshTotp());
  }
}

/// The More list is lazy and keeps its scroll position, and it grew in M10c-B8 (Ask your farm): from the top, scroll
/// down until the tile is built, then bring it into view.
Future<void> revealMore(WidgetTester t, String key) async {
  await pumpUntil(t, find.byType(ListView));
  await t.fling(find.byType(ListView).first, const Offset(0, 2000), 3000);
  await settle(t);
  for (var i = 0; i < 20 && find.byKey(Key(key)).evaluate().isEmpty; i++) {
    await t.drag(find.byType(ListView).first, const Offset(0, -200));
    await settle(t);
  }
  await t.ensureVisible(find.byKey(Key(key)));
  await settle(t);
}

Future<void> signOutFromSettings(WidgetTester t) async {
  await pumpUntil(t, find.byType(ListView));
  await t.scrollUntilVisible(find.text('Sign out'), 200, scrollable: find.byType(Scrollable).last);
  // The longer More list (Ask your farm, M10c-B8) can leave Sign out under the bottom bar, where a tap lands on
  // the bar: call the row's action instead (signing out is not what this helper tests).
  await t.pumpAndSettle();
  t.widget<ListTile>(find.ancestor(of: find.text('Sign out').first, matching: find.byType(ListTile)).first).onTap!();
  await pumpUntil(t, find.widgetWithText(TextField, 'Username'));
}

Future<void> tapMenu(WidgetTester t, String rowText, String tooltip, String action) async {
  final row = find.ancestor(of: find.textContaining(rowText), matching: find.byType(ListTile)).first;
  // The list may still be moving (tab slide, refresh): if the menu did not open, tap again.
  for (var i = 0; i < 3 && find.text(action).evaluate().isEmpty; i++) {
    await settle(t);
    await t.tap(find.descendant(of: row, matching: find.byTooltip(tooltip)));
    await settle(t);
  }
  await pumpUntil(t, find.text(action));
  await t.tap(find.text(action).last);
}

/// Enrols a farm through the admin UI and returns (username, temporary password).
Future<(String, String)> enrolViaUi(WidgetTester t, String code) async {
  await t.tap(find.text('Enrol farm'));
  await pumpUntil(t, find.widgetWithText(TextField, 'Farm code (username prefix)'));
  await typeInto(t, find.widgetWithText(TextField, 'Farm code (username prefix)'), code);
  await typeInto(t, find.widgetWithText(TextField, 'Farm name'), 'E2E farm $code');
  step('enrol: pick state');
  await pickFromMenu(t, 'Mahar', 'Maharashtra');
  step('enrol: owner fields');
  await typeInto(t, find.widgetWithText(TextField, 'Owner name'), 'Owner $code');
  await typeInto(t, find.widgetWithText(TextField, 'Owner login (after the dot)'), 'owner');
  await t.tap(find.text('The owner is 18 or older'));
  step('enrol: submit');
  await t.tap(find.widgetWithText(FilledButton, 'Enrol'));
  await pumpUntil(t, find.text('Temporary password'));
  step('enrol: read password');
  final text = t.widget<SelectableText>(find.byType(SelectableText)).data!;
  final user = RegExp(r'Username: (\S+)').firstMatch(text)!.group(1)!;
  final pw = RegExp(r'Password: (\S+)').firstMatch(text)!.group(1)!;
  await t.tap(find.text('Done'));
  await pumpUntil(t, find.textContaining(code));
  return (user, pw);
}


var _started = false;

/// Starts the real app; error handling goes back to the test framework (otherwise a failing expectation hangs).
/// Called again in the same run (the regression runs journey after journey in one build), it first throws the old
/// app away: the widget tree, the saved session and the cached data, so the next journey starts at sign-in.
Future<void> startApp() async {
  if (_started) {
    // Sign out through the app (on web the session is an HttpOnly cookie only the server can end).
    final app = find.byType(App).evaluate();
    if (app.isNotEmpty) {
      try {
        await ProviderScope.containerOf(app.first)
            .read(authControllerProvider.notifier)
            .signOut()
            .timeout(const Duration(seconds: 10));
      } catch (_) {/* a broken journey may have left no session: the resets below still hold */}
    }
    runApp(const SizedBox.shrink());
    await Future<void>.delayed(const Duration(milliseconds: 100)); // the root attaches: the old tree is unmounted
    await SecureStore().writeRefresh(null);
    await LocalCache.clearUserData();
  }
  _started = true;
  final onError = FlutterError.onError;
  final onPlatformError = PlatformDispatcher.instance.onError;
  await bootstrap(() => const App());
  FlutterError.onError = onError;
  PlatformDispatcher.instance.onError = onPlatformError;
}

/// Runs one e2e flow: E2E_STOP_AFTER ends it quietly, a failure names the last step reached.
Future<void> runE2E(WidgetTester t, Future<void> Function(WidgetTester) flow) async {
  _reached = 'start';
  _stepStart = DateTime.now();
  try {
    await flow(t);
    stepTimeEnd();
    printCosts();
  } on _Stop {
    return;
  } catch (e, st) {
    debugPrint('E2E STACK: $st');
    // Debugging aid: --dart-define=E2E_HOLD_ON_FAIL=SECONDS keeps the page open for a DevTools screenshot.
    const hold = int.fromEnvironment('E2E_HOLD_ON_FAIL');
    if (hold > 0) await Future<void>.delayed(const Duration(seconds: hold));
    throw TestFailure('E2E failed after step "$_reached": ${e is TestFailure ? e.message : e}');
  }
}

/// M14: a bottom-bar / rail tab by its label (the label can also be a word on the page, e.g. "More").
Finder navTab(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is NavigationBar || w is NavigationRail), matching: find.text(label));

/// M14: pop the open pages of the current tab.
Future<void> popAll(WidgetTester t) async {
  while (find.byTooltip('Back').evaluate().isNotEmpty) {
    await t.tap(find.byTooltip('Back').last);
    await settle(t);
  }
}

/// M14: open an entry of the More tab (Farm, Work, Harvest & sales, ...) from wherever the test is.
Future<void> goMore(WidgetTester t, String key) async {
  await popAll(t);
  await noSnackBar(t); // a snackbar sits over the bottom bar
  FocusManager.instance.primaryFocus?.unfocus(); // and so does the keyboard left by the last form
  await settle(t);
  await t.tap(navTab('More'));
  await settle(t);
  await popAll(t);
  await revealMore(t, key);
  await t.tap(find.byKey(Key(key)));
  await settle(t);
}

/// M14-B4: open More › Farm › Crop batches (`batches`) or Nursery (`nursery`). A one-farm account lands on the map,
/// whose menu has the same entries; with more farms the list shows them as chips.
Future<void> openFarmEntry(WidgetTester t, String entry) async {
  await goMore(t, 'more-farm');
  await pumpUntil(t, find.byWidgetPredicate((w) => w.key == Key('farm-$entry') || w.key == const Key('map-menu')));
  await settle(t);
  if (find.byKey(Key('farm-$entry')).evaluate().isNotEmpty) {
    await t.tap(find.byKey(Key('farm-$entry')));
  } else {
    await t.tap(find.byKey(const Key('map-menu')));
    await settle(t);
    await t.tap(find.byKey(Key('map-$entry')));
  }
  await settle(t);
}

/// M14: open the Store tab (stock items, purchases; was More › Stock) at its list.
Future<void> openStore(WidgetTester t, {Object? ready}) async {
  await popAll(t);
  await noSnackBar(t);
  FocusManager.instance.primaryFocus?.unfocus();
  await settle(t);
  await t.tap(navTab('Store'));
  await settle(t);
  await popAll(t);
  await pumpUntil(t, ready == null ? find.byType(TabBar) : (ready is Finder ? ready : find.byKey(ready as Key)));
  await settle(t);
  // The Store tab keeps its page (More › Stock used to open a fresh one): pull to refresh, as a user would, so
  // writes made through the API since the last visit show.
  final list = find.descendant(of: find.byType(RefreshIndicator), matching: find.byType(Scrollable));
  if (list.evaluate().isNotEmpty) {
    await t.fling(list.first, const Offset(0, 400), 1000);
    await settle(t);
  }
}


// ---- Journeys: shared setup and navigation (regression_test.dart runs the j_*.dart journeys in one build)

/// A run-unique number for names and codes.
int runId() => DateTime.now().millisecondsSinceEpoch % 100000000;

/// A fresh org made by the admin through the API, its owner's own password set; [api] is the owner's client.
class E2EOrg {
  E2EOrg._(this.code, this.owner, this.api);
  final String code, owner;
  final Api api;

  /// POST that must answer 201.
  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body) async {
    final (st, r) = await api.call('POST', path, body);
    expect(st, 201, reason: '$path $r');
    return r;
  }

  Future<Map<String, dynamic>> get(String path) async => (await api.call('GET', path)).$2;

  /// A member with [role] (role name or id), own password set. Returns (username, member id, member body).
  Future<(String, String)> member(String name, String login, String role) async {
    var roleId = role;
    if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(role)) {
      final roles = await get('/v1/org/roles');
      roleId = (roles['items'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['name'] == role)['id'] as String;
    }
    final worker = await post('/v1/people', {'name': name}); // a login is given to a worker
    final m = await post('/v1/org/members', {'person_id': worker['id'], 'login': login, 'role_id': roleId, 'age_confirmed': true});
    final temp = await Api.login('$code.$login', m['temporary_password'] as String);
    final (st, _) = await temp.call('POST', '/v1/auth/password/change',
        {'current_password': m['temporary_password'], 'new_password': e2eNewPassword});
    expect(st, 204);
    return ('$code.$login', (m['member'] as Map)['id'] as String);
  }

  /// Farm `Home <run>` › block North › field `Field <run>` › plot P1 (what most journeys stand on).
  Future<({Map<String, dynamic> farm, Map<String, dynamic> block, Map<String, dynamic> field, Map<String, dynamic> plot})>
      structure(int run) async {
    final farm = await post('/v1/farms', {'name': 'Home $run'});
    final block = await post('/v1/blocks', {'farm_id': farm['id'], 'name': 'North'});
    final field = await post('/v1/fields', {'block_id': block['id'], 'name': 'Field $run'});
    final plot = await post('/v1/plots', {'field_id': field['id'], 'name': 'P1'});
    return (farm: farm, block: block, field: field, plot: plot);
  }

  /// The id of an activity type by its code (spray, harvest, weeding, ...).
  Future<String Function(String)> activityTypes() async {
    final types = await get('/v1/ref/lookups/activity_type');
    return (code) =>
        ((types['items'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['code'] == code))['id'] as String;
  }

  /// Moves the org to the admin plan [plan] (e.g. `large`: sensors, pump control).
  Future<void> setPlan(String plan) async {
    final admin = await Api.loginAdmin();
    final (_, orgs) = await admin.call('GET', '/v1/admin/orgs?q=$code');
    final o = (orgs['items'] as List).cast<Map<String, dynamic>>().singleWhere((o) => o['code'] == code);
    final (_, plans) = await admin.call('GET', '/v1/admin/plans');
    final p = (plans['items'] as List).cast<Map<String, dynamic>>().singleWhere((p) => p['code'] == plan);
    final (st, out) = await admin.call('PATCH', '/v1/admin/orgs/${o['id']}', {'plan_id': p['id'], 'version': o['version']});
    expect(st, 200, reason: '$out');
  }

  /// Switches modules on (e.g. ['livestock']).
  Future<void> modulesOn(List<String> modules) async {
    final org = await get('/v1/org');
    final (st, out) = await api.call('PATCH', '/v1/org/settings', {'modules_on': modules, 'version': org['version']});
    expect(st, 200, reason: '$out');
  }
}

Future<E2EOrg> newOrg(String prefix) async {
  final run = runId();
  final admin = await Api.loginAdmin();
  final (_, regions) = await admin.call('GET', '/v1/ref/regions?country=IN');
  final mh = (regions['items'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['name'] == 'Maharashtra');
  final code = '$prefix$run';
  final (st, org) = await admin.call('POST', '/v1/admin/orgs', {
    'code': code,
    'name': 'E2E $prefix $run',
    'country_code': 'IN',
    'region_id': mh['id'],
    'owner': {'name': 'Owner', 'login': 'owner'},
    'age_confirmed': true,
  });
  expect(st, 201, reason: '$org');
  final owner = (org['owner'] as Map).cast<String, dynamic>();
  final temp = await Api.login(owner['username'] as String, owner['temporary_password'] as String);
  final (stP, _) = await temp.call('POST', '/v1/auth/password/change',
      {'current_password': owner['temporary_password'], 'new_password': e2eNewPassword});
  expect(stP, 204);
  final a = await Api.login(owner['username'] as String, e2eNewPassword);
  return E2EOrg._(code, owner['username'] as String, a);
}

/// Starts the app and signs [username] in through the UI; waits for the bottom bar.
Future<void> startAs(WidgetTester t, String username) async {
  await startApp();
  await signIn(t, username, e2eNewPassword);
  await pumpUntil(t, find.text('More'));
  await settle(t);
}

/// Opens a More entry and waits for [ready] (a Key or a Finder) on the page it opens.
Future<void> openMore(WidgetTester t, String key, Object ready) async {
  await goMore(t, key);
  await pumpUntil(t, ready is Finder ? ready : find.byKey(ready as Key));
  await settle(t);
  await noSnackBar(t);
}

/// A bottom-bar tab (Farm and Work are More entries since M14), with its page stack popped.
Future<void> goTab(WidgetTester t, String tab) async {
  if (tab == 'Farm' || tab == 'Work') return goMore(t, tab == 'Farm' ? 'more-farm' : 'more-work');
  await popAll(t);
  await noSnackBar(t); // a snackbar sits over the bottom bar
  FocusManager.instance.primaryFocus?.unfocus(); // and so does the keyboard left by the last form
  await t.pump(const Duration(seconds: 1));
  await settle(t);
  await t.tap(find.text(tab).last);
  await settle(t);
  await popAll(t); // each tab keeps its own page stack
}

/// M15: a Money tab (`workers`, `expenses`, `payments`, `dues`, `budgets`, `loans`, `finance`); the tab bar scrolls.
Future<void> goMoneyTab(WidgetTester t, String tab) async {
  await goTab(t, 'Money');
  await tapKey(t, Key('money-tab-$tab'));
}

/// Lazy lists: scroll the page's vertical list until [f] is built and on screen.
Future<void> scrollTo(WidgetTester t, Finder f) async {
  final vertical = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
  if (f.evaluate().isEmpty) await t.scrollUntilVisible(f, 200, scrollable: vertical.last);
  await t.ensureVisible(f);
  await settle(t);
}

Future<void> tapKey(WidgetTester t, Key k) async {
  await pumpUntil(t, find.byKey(k));
  await t.ensureVisible(find.byKey(k));
  await settle(t);
  await t.tap(find.byKey(k));
  await settle(t);
}

/// Polls GET [path] until [ok]; a write made in the UI reaches the server through the Outbox a moment later.
Future<Map<String, dynamic>> pollApi(
    WidgetTester t, Api a, String path, bool Function(Map<String, dynamic>) ok, String what) async {
  final start = DateTime.now();
  for (var i = 0; i < 50; i++) {
    await t.pump(const Duration(milliseconds: 200));
    final (_, out) = await a.call('GET', path);
    if (ok(out)) {
      _slow(start, 'pollApi $what');
      return out;
    }
  }
  throw TestFailure('$what never reached the API ($path)');
}
