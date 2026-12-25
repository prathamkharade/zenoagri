#!/usr/bin/env bash
# The API end-to-end tests (backend/internal/server), side by side: every test gets its own copy of one migrated database
# in a throwaway in-memory Postgres 18. ~1 min instead of ~5 one after another.
#   bash backend/tool/test_api.sh              every test + the route coverage check
#   bash backend/tool/test_api.sh TestM16      only tests matching (no coverage check)
#   JOBS=4                                     tests at a time
# Needs Go and Docker (on Windows: inside WSL). Uses port 55434; logs in backend/tmp/test_api/<test>.log.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
JOBS=${JOBS:-4}; PORT=55434; NAME=test-api-pg; OUT=$PWD/tmp/test_api
if command -v docker >/dev/null 2>&1; then DOCKER=(docker); else DOCKER=(wsl -e docker); fi
rm -rf "$OUT"; mkdir -p "$OUT/lock"
trap '"${DOCKER[@]}" stop $NAME >/dev/null 2>&1; [ -n "${AWAKE:-}" ] && kill "$AWAKE" 2>/dev/null' EXIT
if [ "${DOCKER[0]}" = wsl ]; then (wsl -e sleep 900 >/dev/null 2>&1) & AWAKE=$!; fi # WSL sleeps when nothing runs in it
"${DOCKER[@]}" run -d --rm --name $NAME --tmpfs //var/lib/postgresql:rw,size=3g -e POSTGRES_USER=app -e POSTGRES_PASSWORD=app -p $PORT:5432 \
  postgres:18-alpine postgres -c fsync=off -c synchronous_commit=off -c full_page_writes=off -c max_connections=200 >/dev/null || exit 1
psql() { "${DOCKER[@]}" exec -i $NAME psql -qU app -d postgres "$@"; }
for _ in $(seq 1 60); do psql -c 'SELECT 1' >/dev/null 2>&1 && break; sleep 0.5; done
sleep 1 # the image restarts the server once after init
HOST=localhost
if [ "${DOCKER[0]}" = wsl ] && ! (echo > /dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then HOST=$(wsl -e hostname -I | awk '{print $1}'); fi
url() { echo "postgres://app:app@$HOST:$PORT/$1?sslmode=disable"; }

BIN=$OUT/server.test.exe
go test -c -o "$BIN" ./internal/server || exit 1
cd internal/server || exit 1 # tests read testdata/
mapfile -t TESTS < <("$BIN" -test.list "${1:-.}" | grep '^Test')
psql -c 'CREATE DATABASE tpl' || exit 1
TEST_DATABASE_URL=$(url tpl) "$BIN" -test.run '^TestUnauthenticated$' >"$OUT/template.log" 2>&1 || { cat "$OUT/template.log"; exit 1; }
for t in "${TESTS[@]}"; do echo "CREATE DATABASE ${t,,} TEMPLATE tpl STRATEGY FILE_COPY;"; done | psql || exit 1

worker() {
  local t
  for t in "${TESTS[@]}"; do
    mkdir "$OUT/lock/$t" 2>/dev/null || continue
    if ROUTE_COVERAGE_OUT=$OUT/$t.cov TEST_DB_FRESH=1 TEST_DATABASE_URL=$(url "${t,,}") \
      timeout 180 "$BIN" -test.count=1 -test.v -test.run "^$t\$" >"$OUT/$t.log" 2>&1; then touch "$OUT/$t.ok"; else echo "FAIL $t (see $OUT/$t.log)"; fi
  done
}
W=(); for _ in $(seq 1 "$JOBS"); do worker & W+=($!); done; wait "${W[@]}"
N=$(find "$OUT" -name '*.ok' | wc -l); echo "passed $N of ${#TESTS[@]}"
CODE=0; [ "$N" = "${#TESTS[@]}" ] || CODE=1
if [ -z "${1:-}" ] && [ $CODE = 0 ]; then
  sort -u "$OUT"/*.cov >"$OUT/coverage.txt"
  MISS=$(comm -23 <(grep '^MISS' "$OUT/coverage.txt" | cut -c7- | sort) <(grep -E '^(ok|skip)' "$OUT/coverage.txt" | cut -c7- | sort -u))
  if [ -n "$MISS" ]; then printf 'routes no API test calls:\n%s\n' "$MISS"; CODE=1; else echo "every route is called"; fi
fi
exit $CODE
