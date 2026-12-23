#!/usr/bin/env bash
# Device end-to-end test on the Android emulator against a real Go API and a throwaway Postgres 18.
# One command, hard time limits, everything it starts is stopped again (also on failure / Ctrl-C).
#
#   bash frontend/tool/e2e_android.sh                         # every journey (integration_test/regression_test.dart)
#   E2E_ONLY=livestock,books_loans bash frontend/tool/e2e_android.sh   # only these journeys (one build)
#   E2E_RESUME=1 bash frontend/tool/e2e_android.sh            # only the journeys not yet passed (after a fix)
#   E2E_TEST=m13_b4 bash frontend/tool/e2e_android.sh         # one milestone file on its own
#
# Each journey runs on its own org, so any of them can run alone; a failing one is reported and the run goes on.
# Passed journey names collect in build/e2e/passed.txt (reset by a run without E2E_RESUME).
# First run on a new machine ~10 min more: Gradle downloads the NDK/platform once.
# Needs: Android SDK with AVD "acre_api30" (Android 11 ATD image; create it with the commands in
# docs/TESTING.md), Docker (on Windows: inside WSL), Go, Flutter. Uses ports 8080 (API) and 55433 (DB).
# The secrets below are throwaway test values (same as CI), never used outside tests.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
AVD=${E2E_AVD:-acre_api30}
# E2E_TEST picks the file: "regression" (default: every journey, filtered by E2E_ONLY / E2E_RESUME; "flow" and
# "all" are kept as names for it: flow = E2E_ONLY=flow) or a single file (E2E_TEST=m13_b4 → m13_b4_test.dart).
E2E_TEST=${E2E_TEST:-regression}
case "$E2E_TEST" in
  flow) E2E_ONLY=${E2E_ONLY:-flow}; E2E_TEST=regression ;;
  all) E2E_TEST=regression ;;
esac
TARGET="integration_test/${E2E_TEST}_test.dart"
if [ "$E2E_TEST" = regression ]; then DEFAULT_TIMEOUT=3600; else DEFAULT_TIMEOUT=1200; fi
TEST_TIMEOUT=${E2E_TIMEOUT:-$DEFAULT_TIMEOUT}   # seconds for build + test; the run is killed after this
BOOT_TIMEOUT=180
LOG_DIR=${E2E_LOG_DIR:-$ROOT/frontend/build/e2e}
mkdir -p "$LOG_DIR"
LOG=$LOG_DIR/e2e_android.log
API_LOG=$LOG_DIR/api.log
PASSED=$LOG_DIR/passed.txt
JOURNEY_DEFINES=()
if [ "$E2E_TEST" = regression ]; then
  [ "${E2E_RESUME:-}" = 1 ] || : > "$PASSED"
  touch "$PASSED"
  SKIP=$(sort -u "$PASSED" | tr '\n' ',' | sed 's/,$//')
  JOURNEY_DEFINES=(--dart-define=E2E_ONLY="${E2E_ONLY:-}" --dart-define=E2E_SKIP="$SKIP")
  if [ -n "$SKIP" ]; then echo "Resuming: skipping journeys that already passed: $SKIP"; fi
fi

SDK=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-${LOCALAPPDATA:-$HOME}/Android/Sdk}}
[ -d "$SDK" ] || SDK="$HOME/Library/Android/sdk"
ADB="$SDK/platform-tools/adb"; EMU="$SDK/emulator/emulator"
[ -x "$ADB.exe" ] && ADB="$ADB.exe" && EMU="$EMU.exe"

if command -v docker >/dev/null 2>&1; then DOCKER=(docker); else DOCKER=(wsl -e docker); fi
DB=e2e-android-pg
EXE=""; [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* ]] && EXE=.exe
API_BIN="$LOG_DIR/app$EXE"
API_PID=""; STARTED_EMU=0

cleanup() {
  [ -n "$API_PID" ] && kill "$API_PID" 2>/dev/null || true
  "${DOCKER[@]}" stop "$DB" >/dev/null 2>&1 || true
  if [ "${E2E_TEST:-}" = store_screenshots ]; then "$ADB" shell wm size reset >/dev/null 2>&1; "$ADB" shell wm density reset >/dev/null 2>&1; fi || true
  [ "$STARTED_EMU" = 1 ] && "$ADB" -s emulator-5554 emu kill >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

say() { printf '\n== %s\n' "$*"; }

if curl -sf -m 2 localhost:8080/healthz >/dev/null 2>&1; then
  echo "Port 8080 is already serving an API. Stop it first (this test needs a fresh database)." >&2; exit 1
fi

say "Postgres 18 (throwaway, port 55433)"
"${DOCKER[@]}" rm -f "$DB" >/dev/null 2>&1 || true
"${DOCKER[@]}" run -d --rm --name "$DB" -e POSTGRES_USER=app -e POSTGRES_PASSWORD=app -e POSTGRES_DB=app_e2e \
  -p 55433:5432 postgres:18-alpine >/dev/null
for i in $(seq 1 30); do "${DOCKER[@]}" exec "$DB" pg_isready -U app >/dev/null 2>&1 && break; sleep 1; done
# WSL's localhost relay sometimes stops forwarding (connection refused on Windows): then use the WSL address.
DB_HOST=localhost
if [ "${DOCKER[0]}" = wsl ] && ! (echo > /dev/tcp/127.0.0.1/55433) 2>/dev/null; then
  DB_HOST=$(wsl -e hostname -I | awk '{print $1}'); echo "localhost:55433 refused, using WSL address $DB_HOST"
fi

say "Android emulator ($AVD)"
if ! "$ADB" devices | grep -q "^emulator-5554"; then
  "$EMU" -avd "$AVD" -no-window -no-audio -no-boot-anim -no-snapshot-save -gpu swiftshader_indirect >"$LOG_DIR/emulator.log" 2>&1 &
  STARTED_EMU=1
fi

say "API"
(cd "$ROOT/backend" && go build -o "$API_BIN" ./cmd/app)
export APP_ENV=dev HTTP_ADDR=":8080" DATABASE_URL="postgres://app:app@$DB_HOST:55433/app_e2e?sslmode=disable" \
  CORS_ORIGINS="http://localhost:5000" JWT_SECRET="test-secret-test-secret-test-secret-123" \
  DATA_ENC_KEY="MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=" \
  DATA_INDEX_KEY="ZmVkY2JhOTg3NjU0MzIxMGZlZGNiYTk4NzY1NDMyMTA=" EMAIL_PROVIDER=console S3_ACCESS_KEY="" AUTH_PER_MINUTE=300
sleep 2
"$API_BIN" >"$API_LOG" 2>&1 &
API_PID=$!
for i in $(seq 1 60); do curl -sf -m 2 localhost:8080/v1/app/config >/dev/null 2>&1 && break; sleep 1; done
curl -sf -m 2 localhost:8080/v1/app/config >/dev/null || { echo "API did not start, see $API_LOG" >&2; exit 1; }
ADMIN_PW=e2e-admin-password-123
SECRET=$(printf '%s' "$ADMIN_PW" | "$API_BIN" create-admin e2eadmin super_admin | sed -nE 's/.*secret=([A-Z2-7]+).*/\1/p')
[ -n "$SECRET" ] || { echo "create-admin gave no TOTP secret" >&2; exit 1; }
EXTRA_DEFINES=()
if [ "${E2E_TEST:-}" = store_screenshots ] || [ "${E2E_TEST:-}" = farmer_day ]; then
  say "Demo farm (store screenshots, farmer day)"
  DEMO_PW=e2e-demo-password-123
  DEMO_PASSWORD="$DEMO_PW" "$API_BIN" demo-reset
  EXTRA_DEFINES=(--dart-define=E2E_DEMO_PASSWORD="$DEMO_PW")
fi

say "Waiting for the emulator to boot (max ${BOOT_TIMEOUT}s)"
timeout "$BOOT_TIMEOUT" "$ADB" wait-for-device shell 'while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 1; done'

# A run that was cut off leaves the app's data (a session for a database that no longer exists): start clean.
"$ADB" shell pm clear com.zenoagri.app >/dev/null 2>&1 || true

SHOTS_DIR=$ROOT/docs/store/screenshots
if [ "${E2E_TEST:-}" = store_screenshots ] || [ "${E2E_TEST:-}" = farmer_day ]; then
  # Play: 9:16 phone screenshots, 1080 px wide or more (recommended for promotion). Reset in cleanup.
  "$ADB" shell wm size 1080x1920 && "$ADB" shell wm density 420
  mkdir -p "$SHOTS_DIR"; : > "$LOG"   # no stale markers from an earlier run
  # The test prints "E2E SHOT <name>" and holds the screen for 4 s: capture each one once.
  ( done_list=" "
    for _ in $(seq 1 3600); do
      for n in $(grep -ao 'E2E SHOT [0-9a-z_]*' "$LOG" 2>/dev/null | cut -d' ' -f3); do
        case "$done_list" in *" $n "*) continue ;; esac
        sleep 1.5   # let the last frame settle
        "$ADB" exec-out screencap -p > "$SHOTS_DIR/$n.png"
        done_list="$done_list$n "; echo "== saved $SHOTS_DIR/$n.png"
      done
      grep -aq 'E2E SHOTS DONE' "$LOG" 2>/dev/null && break
      sleep 0.3
    done ) &
fi

# The lot scanner asks for the camera; a system dialog would block the test. Grant it once the test build is
# installed (flutter test reinstalls the app, so poll until the grant sticks).
( for _ in $(seq 1 600); do
    "$ADB" shell pm grant com.zenoagri.app android.permission.CAMERA >/dev/null 2>&1 && break
    sleep 1
  done ) &
say "Test (max ${TEST_TIMEOUT}s, full log: $LOG)"
cd "$ROOT/frontend"
set +e
timeout "$TEST_TIMEOUT" flutter test $TARGET -d emulator-5554 \
  --dart-define=ENV=dev --dart-define=API_BASE_URL=http://10.0.2.2:8080 \
  --dart-define=E2E_ADMIN_USER=e2eadmin --dart-define=E2E_ADMIN_PASSWORD="$ADMIN_PW" \
  --dart-define=E2E_TOTP_SECRET="$SECRET" "${EXTRA_DEFINES[@]}" "${JOURNEY_DEFINES[@]}" "$@" 2>&1 | tee "$LOG" \
  | grep --line-buffered -E "E2E STEP|E2E SCREEN|E2E SHOT|E2E FARMER|E2E JOURNEY|E2E SUMMARY|E2E TIME|E2E SLOW|E2E COST|E2E failed|Built |All tests passed|Some tests failed"
rc=${PIPESTATUS[0]}
set -e
if [ "$E2E_TEST" = regression ]; then
  grep -ao 'E2E JOURNEY PASS [0-9a-z_]*' "$LOG" | cut -d' ' -f4 >> "$PASSED" || true
  OPEN=$(grep -ao 'E2E JOURNEY FAIL [0-9a-z_]*' "$LOG" | cut -d' ' -f4 | tr '\n' ' ' || true)
  if [ -n "$OPEN" ]; then echo "Failed journeys: $OPEN  (fix, then: E2E_RESUME=1 bash frontend/tool/e2e_android.sh)" >&2; fi
fi
if [ "$rc" = 124 ]; then echo "TIMED OUT after ${TEST_TIMEOUT}s (last step above). Log: $LOG" >&2
elif [ "$rc" != 0 ]; then grep -A8 "E2E failed" "$LOG" | head -12 >&2 || true; echo "FAILED. Log: $LOG, API log: $API_LOG" >&2
else echo "PASSED"; fi
exit "$rc"
