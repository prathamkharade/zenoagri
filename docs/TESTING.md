# Testing

| Layer | Tool | Where | Run |
|---|---|---|---|
| Go unit | `testing` + testify | `backend/**/_test.go` (secure, listquery, notify…) | `task test:api:unit` |
| API end-to-end | Fiber `app.Test` + real Postgres | `backend/internal/server/*_test.go` (one flow per milestone) | `task test:api` (needs `task infra:up`) |
| Flutter unit/widget | flutter_test + mocktail | `frontend/test/` | `task test:web` |
| Device end-to-end | integration_test on the Android emulator + real API | `frontend/integration_test/regression_test.dart` (journeys in `journeys/`, milestone files `m*_test.dart`) | `task test:e2e` = `bash frontend/tool/e2e_android.sh` |
| Browser end-to-end | the `flow` journeys in Chrome | same file, `E2E_ONLY=flow` | CI only (job `e2e-web`); locally only if a web-only bug needs it |
| Load | k6 (Docker, no install) | `infra/k6/smoke.js` | `task test:load` |
| Static / vulns | go vet, govulncheck, flutter analyze, gitleaks | CI | `task lint` |
| Security headers | securityheaders.com, SSL Labs | prod URL | manual, per release |
| Accessibility | TalkBack/VoiceOver, keyboard on web, `meetsGuideline` in widget tests | – | per feature |

Rules: every bug fix gets a failing test first; every new endpoint gets a line in an e2e journey — enforced: when the whole `internal/server` package runs
against a database, `coverage_test.go` fails if any API route was never called (list deliberate gaps in its
`notCovered` map with a reason; full report with `ROUTE_COVERAGE_OUT=<file>`); CI must be green
to deploy. Mock HTTP in Flutter tests by overriding `dioProvider` in `ProviderScope(overrides: [...])`.

### Who may do what (every user type)
- `TestRoleMatrix` (`internal/server/role_matrix_test.go`): each of the 8 farm role templates × every module's list,
  create, edit and delete route, every CSV export, approval decisions and meters per kind (≈ 2 000 checks): allowed
  exactly when the template (`perm.Templates()`) holds the code. A new module or route needs a row in
  `roleMatrixPaths`.
- `TestPlatformRoles` (`platform_roles_test.go`): every `/v1/admin` route (read from the router) × super_admin,
  support, catalog_editor and a farm owner; an admin route missing from `platformRules` fails the test.
- Both send empty bodies through `probe()`, which does not count toward route coverage (a real e2e test must still
  call each route).
- `frontend/test/permission_codes_test.dart`: every `module.action` code the app checks exists in the server registry.
- Android e2e "roles UI" steps: a Field worker, a Viewer and an Accountant each sign in on the phone (tabs shown,
  own tasks only, no add buttons, money only).

## Which test to run, and how long it may take
Every run has a hard time limit. If a run is not finished inside its limit, stop it and look at the last
`E2E STEP:` line in the log; never let a test run on. A regression run is not stopped by one failing journey
(`E2E JOURNEY FAIL`): let it finish, it lists every broken journey.

| Test | When | Command | Normal time | Hard limit |
|---|---|---|---|---|
| Go unit | every change | `go test ./internal/<pkg>/...` | seconds | 2 min |
| Screen sizes | any UI change | `flutter test test/responsive_test.dart` (every farmer screen and its dialogs, incl. farm map edit mode and Records, × 9 sizes 320×568 → 1920×1080 incl. 568×320 and 1280×800 landscape × text 1.0/1.5/Hindi 1.3, plus a dark-theme pass (`AppTheme.dark()`) at 360×800 and 1920×1080; fails on overflow or a hidden key control; dark screenshot tour: `DARK_TOUR=<dir> flutter test test/responsive_test.dart --plain-name dark` writes a PNG per screen with the real fonts and icons) + `test/theme_test.dart` (contrast: both schemes, `StatusColors`, plot-grid markers and their black/white labels, painter colours on dark surfaces) + `test/admin_responsive_test.dart` (admin panel: tabs, farm detail, enrol, merge, lookups with 25 lists × 9 sizes × text 1.0/1.5) | 90 s | 3 min |
| Flutter unit/widget | every Flutter change | `flutter test test/<file>` · all: `bash frontend/tool/test_all.sh` (the screen matrix cut into slices that run side by side; `screens` / `rest` for one half, `NAME='M16'` for matching tests) | < 1 min; all ~4 min | 5 min |
| API end-to-end (all milestones) | backend changes, end of milestone | `bash backend/tool/test_api.sh` (every test on its own copy of a migrated in-memory database, side by side, + route coverage; `… TestM16` for matching ones), or one after another: `TEST_DATABASE_URL=… go test -count=1 -p 1 ./...` (DB: Postgres 18; M10 sensors: `-run TestSensorsFlow ./internal/server/`, ~6 s; M10b automation: `-run TestAutomationFlow`, ~5 s; M10c-B8 Ask your farm / vendor clouds / timed stops: `-run TestIntegrationsAIB8`, ~4 s, fake Claude + vendor servers; live OWM: `OPENWEATHER_API_KEY=… go test -run OWMLive ./internal/weather`) | ~1 min | 5 min |
| Device end-to-end, one milestone | end of each batch (M13-B4 on) | `E2E_TEST=m13_b5 bash frontend/tool/e2e_android.sh` (`integration_test/m13_b<n>_test.dart`: own farm by API, owner signs in, only that batch's steps; m13_b4 trips, m13_b5 nursery + weather damage, m13_b6 bills + solar + market prices, m13_b7 visitor register, m13_b8 books reports + account ledger + journal reversal + manual market price, m14_b2 Today cards + one of each Record entry found in its list; `E2E_TEST=calc`: one batch with known numbers end to end, FIFO through a transfer, unpriced energy at the org rate, planned work excluded, sale discount + return, Insights card cost/kg · revenue/kg · profit, weeks = batch cost, books balanced — run after changing any cost/revenue/stock/ledger formula) | ~1 min + build | 20 min |
| Device end-to-end, one journey | a fix in one area, a failed journey | `E2E_ONLY=livestock bash frontend/tool/e2e_android.sh` (names below; several: `E2E_ONLY=insights,roles`) | 1–5 min + build | 20 min |
| Device end-to-end, regression (every journey) | before a release / when shared flows change — not per fix | `bash frontend/tool/e2e_android.sh`; after fixing what failed, `E2E_RESUME=1 bash frontend/tool/e2e_android.sh` runs only the journeys not yet passed | ~15 min + build (23 journeys, 2026-12-23) | 60 min (`E2E_TIMEOUT`) |
| Farmer's day on the demo farm (timed) | navigation or the Record sheet / pay-wages flow changed, before a release | `E2E_TEST=farmer_day bash frontend/tool/e2e_android.sh` (resets the demo farm; Today → Record harvest → Record sale → Money › Workers › Pay wages; prints `E2E FARMER DAY <s>`; 21.9 s on 2026-12-23) | ~1 min + build | 10 min |
| Play Store screenshots | navigation or a listed screen changed | `E2E_TEST=store_screenshots bash frontend/tool/e2e_android.sh` (8 PNGs to `docs/store/screenshots/`, always the light theme) | ~2 min + build | 10 min |
| Frame timing on a device (profile mode) | grid/map rendering changed, before a release | `flutter drive --profile -d emulator-5554 --driver=test_driver/perf_driver.dart --target=integration_test/perf_grid_test.dart` (emulator must be running) | ~3 min | 8 min |
| Browser end-to-end | CI | (CI) | 6+ min, slow | don't run locally by default |

### Device end-to-end on the Android emulator (the main UI check)

**Run only what changed.** After a fix, re-run the one failing test (`go test -run TestX ./internal/server/`,
`flutter test test/responsive_test.dart --plain-name "Trips"`, `E2E_ONLY=<journey> …`); full suites once at the end of a
batch, the whole device regression only before a release.

**Journeys.** `integration_test/regression_test.dart` runs every journey in one build (one APK, one install). Each
journey makes its own org through the API (`newOrg` in `e2e_support.dart`), signs its user in through the UI and
never relies on another journey, so any one can run alone and a failure stays inside it. A failing journey prints
`E2E JOURNEY FAIL <name> after step "..."` and the run goes on with the next one from a fresh app (signed out, cache
cleared). Names that passed collect in `frontend/build/e2e/passed.txt`; `E2E_RESUME=1` skips them, so after a fix
only the open journeys run again (then once more without it before a release, to see nothing else broke).

| Journey (`E2E_ONLY=`) | File | Covers |
|---|---|---|
| `admin` | `journeys/j01_admin.dart` | admin TOTP sign-in, enrol two farms (UI), forced password change, roles/members + cross-org 404, a farm's own catalogue item stays private, lookup add/rename, a value in use → deactivate, free → deleted |
| `farm_map` | `j15_farm_map.dart` | map editor by touch: 7-corner block, road line, wells placed and dragged, reshape, rename, delete + Undo, plants by row/plant range, a gap planted again, side text, row 1 at the bottom, grid started over |
| `farm_map_many` | `j16_farm_map_many.dart` | a crowded map: 2 farms, 4 blocks, 12 fields, plots, one of every building/well type; everything dragged around everything else at each level, zoomed too; owners follow, the other farm untouched |
| `farm_tasks` | `j02_farm_tasks.dart` | add farm (UI), + Record a task, Today overdue, tick done, Work list |
| `stock_spray` | `j03_stock_spray.dart` | Store item, purchase approval + receive, FIFO spray input, PPE prompt, a done task's input corrected |
| `money_workers` | `j04_money_workers.dart` | worker added in People & access, advance / paid back, attendance day + calendar correction, entry edited, login given and deleted, worker deleted with records |
| `harvest_sales` | `j05_harvest_sales.dart` | harvest lot, scan code → trace, QR label, sale, sale-line trace, sale corrected and deleted, spoiled weight corrected and taken back, return corrected and deleted |
| `machines_weather` | `j06_machines_weather.dart` | tractor, pump on one field, search + place filter, Vendors & parties opens and filters, hours reading opens service, breakdown, rain, asset page, meter chart |
| `insights` | `j07_insights.dart` | cost/kg, missing-area reason, low-stock alert ack, global search |
| `cover_records` | `j08_cover_records.dart` | cover plan + away moves the task, incident, risk |
| `sensors_pump` | `j09_sensors_pump.dart` | soil sensor token + dry alert, pump interlocks (block, confirm, auto stop, audit), device pages |
| `settings_pages` | `j10_settings_pages.dart` | role rename, digest off, threshold, budget, Work board + task rename, crop batch page |
| `livestock` | `j11_livestock.dart` | the whole M12 livestock walk, module on/off |
| `books_loans` | `j12_books_loans.dart` | Ask not set up, trial balance, journal, year close/reopen, loan + prepayment, insurance, journal corrected, year renamed, prepayment corrected |
| `procurement` | `j13_procurement.dart` | RFQ to three suppliers, award lowest landed cost → PO, partial/late receipts score, RFQ delete refused, goods receipt corrected and deleted |
| `roles` | `j14_roles.dart` | field worker / viewer / accountant on the phone |
| `m13_b4` … `m14_b4`, `calc` | `m*_test.dart`, `calc_test.dart` | the batch files (row above); each also runs alone with `E2E_TEST=<name>` |

Groups: `E2E_ONLY=flow` (the 14 journeys above, what CI runs in Chrome), `E2E_ONLY=milestones` (batch files + calc).
A new batch adds `integration_test/m<n>_b<k>_test.dart` (copy `m13_b4_test.dart`: setup by API, public `flow`) and
one line in the `journeys` map of `regression_test.dart`; a new area gets a journey file, never a longer old one.

`frontend/tool/e2e_android.sh` does everything and cleans up after itself (also on failure): a throwaway
Postgres 18 (Docker; on Windows inside WSL, port 55433), the Go API on :8080 with a fresh super admin + TOTP,
boots the emulator headless, runs the regression (or `E2E_TEST=<file>`), prints each `E2E STEP` and
`E2E JOURNEY PASS/FAIL` line with its seconds, and stops everything. Logs: `frontend/build/e2e/` (`e2e_android.log`,
`api.log`, `emulator.log`, `passed.txt`). Timing: each step prints `E2E TIME <ms> <step>`, each journey
`E2E COST` (time in settle / pumpUntil / snackbars / API / logins), and a single wait over 2 s `E2E SLOW` — look
there first when the run gets slower. Keep `settle()` frame-driven (never a fixed pump), dismiss snackbars instead
of waiting them out, and keep `AUTH_PER_MINUTE=300` in the script (10/min made logins wait 15 s, 14 times a run). Extra flutter args pass through, e.g.
`--dart-define=E2E_STOP_AFTER="farm UI: add farm"`.

Emulator: **Android 11 (API 30), AOSP ATD image** (Google's image for automated tests: fast boot, low RAM),
Pixel 3a screen, 2 GB RAM, i.e. an older budget phone like many farmers use. One-time setup (Windows, Git Bash;
uses Android Studio's Java):
```
export JAVA_HOME="C:/Program Files/Android/Android Studio/jbr"; SDK="$LOCALAPPDATA/Android/Sdk"
yes | "$SDK/cmdline-tools/latest/bin/sdkmanager.bat" "system-images;android-30;aosp_atd;x86_64" platform-tools emulator
echo no | "$SDK/cmdline-tools/latest/bin/avdmanager.bat" create avd -n acre_api30 -k "system-images;android-30;aosp_atd;x86_64" -d pixel_3a
# then set hw.ramSize=2048 in %USERPROFILE%/.android/avd/acre_api30.avd/config.ini
```
The first build on a new machine takes ~10 min (Gradle downloads the NDK and SDK platform once); after that ~20 s.
Debug builds allow plain http to the API (`android/app/src/debug/AndroidManifest.xml`); release stays https-only.

### Why not the browser test locally
`flutter drive -d chrome` rebuilds the whole web app every run and runs it as slow debug JavaScript; one run took
6 min when it worked and once hung for 30+ min. The same test file runs on the emulator in ~2 min and finds the
same bugs plus phone-only ones (it found three in M3: dialogs closing the wrong page, a list overwritten by a
racing load, Today and Work showing different task states).

### Writing device-safe UI steps
- After a navigation, `await settle(t)` before checking that the old page is gone (Android animates pages out).
- Don't wait for rows that may be off-screen on a small phone; scroll to the row you need.
- Dialogs and sheets close with their own context (`builder: (dialogCtx) => … Navigator.pop(dialogCtx)`), never the
  page's `context`: on phones the dialog lives on a different navigator.
- Steps whose screens don't exist yet call the API with the user's own login and are marked `[API]`.

## Large-farm timing (before a release, or after changing a list/report query)
The demo farm is small, so it says nothing about a farm with years of history. To time the API at scale
(~10 min; never against a real database):
1. A throwaway Postgres 18 and the API on it with `DEMO_PASSWORD` set (the demo farm is seeded at start).
2. `docker exec -i <db> psql -U app -d <db> -q < infra/scripts/scale_demo.sql` clones the demo records 400× (~8 years:
   44k activities, 35k lots, 22k sales, 171k journal lines, 426k history rows; ~530 MB, ~3 min).
3. Sign in as `demo.reviewer` and time every list the app calls on **127.0.0.1** (on Windows `localhost` adds ~0.2 s
   per connection), one warm-up call each; mind the per-minute rate limit (429). For slow ones,
   `ALTER SYSTEM SET log_min_duration_statement = 40` and `EXPLAIN ANALYZE` the logged SQL.
Result 2026-12-22 (after migration 0040): every list ≤ 0.13 s except `/v1/alerts` 0.25 s (200 rows).

**Dates in tests**: the farm's day is India time, CI runs in UTC. From 00:00 to 05:30 IST the two dates differ, so Go tests take
"today" and "n days ago" from `farmNow()` (`server_test.go`) when the server compares them with the farm's day, and CI's browser
job runs with `TZ=Asia/Kolkata`.
