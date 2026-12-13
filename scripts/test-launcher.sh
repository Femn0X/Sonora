#!/usr/bin/env bash
#
# Tests for sonora.sh. It never touches Docker, pnpm or your database: it runs the launcher in a temporary copy of a
# project, with stand-in `docker`, `pnpm`, `curl` and `lsof` programs that log every call, so the ORDER and CONTENT of what
# the launcher does can be asserted.
#
#   bash scripts/test-launcher.sh

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAUNCHER="$HERE/../sonora.sh"
PASS=0; FAIL=0; FAILED=()
TMP_ROOT="$(mktemp -d)"
trap 'pkill -f "^sleep 4242$" 2>/dev/null; rm -rf "$TMP_ROOT"' EXIT

ok_()  { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no_()  { FAIL=$((FAIL + 1)); FAILED+=("$CURRENT: $1"); printf '  \033[31m✗\033[0m %s\n' "$1"; }
check() { if eval "$2"; then ok_ "$1"; else no_ "$1"; fi; }
section() { CURRENT="$1"; printf '\n%s\n' "$1"; }

# --- a fake project + stand-in programs ----------------------------------------------------------------------------
new_project() {
  SB="$(mktemp -d "$TMP_ROOT/proj.XXXX")"
  mkdir -p "$SB/bin" "$SB/apps/api/prisma" "$SB/apps/web" "$SB/packages/schema"
  cp "$LAUNCHER" "$SB/sonora.sh"
  cat > "$SB/docker-compose.yml" <<'YML'
services:
  postgres:
    image: postgres:16
    environment:
      POSTGRES_USER: sonora
      POSTGRES_PASSWORD: "p@ss:w/rd%1"
      POSTGRES_DB: sonora
YML
  echo '{"name":"root"}' > "$SB/package.json"; echo 'lockfileVersion: 9' > "$SB/pnpm-lock.yaml"
  echo '{"name":"@sonora/api"}' > "$SB/apps/api/package.json"; echo '{"name":"@sonora/web"}' > "$SB/apps/web/package.json"
  echo '{"name":"@sonora/schema"}' > "$SB/packages/schema/package.json"
  echo 'model User { id String @id }' > "$SB/apps/api/prisma/schema.prisma"
  echo 'NEXT_PUBLIC_API_URL=http://localhost:4000' > "$SB/apps/web/.env.local.example"
  CALLS="$SB/calls.log"; : > "$CALLS"

  cat > "$SB/bin/docker" <<STUB
#!/usr/bin/env bash
echo "docker \$*" >> "$CALLS"
case "\$1" in
  info) [ "\${DOCKER_DOWN:-0}" = 1 ] && exit 1; exit 0 ;;
  compose)
    shift
    [ "\$1" = version ] && exit 0
    case "\$*" in
      *pg_isready*) [ "\${DB_NEVER_READY:-0}" = 1 ] && exit 1
                    n=\$(cat "$SB/ready.count" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$SB/ready.count"
                    [ \$n -ge \${READY_AFTER:-1} ] && exit 0 || exit 1 ;;
      *logs*) echo "fake postgres log line"; exit 0 ;;
    esac
    exit 0 ;;
esac
exit 0
STUB
  cat > "$SB/bin/pnpm" <<STUB
#!/usr/bin/env bash
echo "pnpm \$*" >> "$CALLS"
case "\$*" in
  "-v") echo 9.0.0 ;;
  "install") mkdir -p "$SB/node_modules" ;;
  *"migrate deploy"*) [ "\${MIGRATE_FAIL:-0}" = 1 ] && { echo "P3009 migrate failed"; exit 1; }; echo "migrations applied" ;;
  *"@sonora/api dev"*) echo "api listening"; exec sleep 4242 ;;
  *"@sonora/web dev"*) echo "web ready"; exec sleep 4242 ;;
esac
exit 0
STUB
  cat > "$SB/bin/curl" <<STUB
#!/usr/bin/env bash
exit 0
STUB
  cat > "$SB/bin/lsof" <<STUB
#!/usr/bin/env bash
[ -n "\${BUSY_PORT:-}" ] && case "\$*" in *":\$BUSY_PORT"*) exit 0 ;; esac
exit 1
STUB
  chmod +x "$SB"/bin/*
}

# run the launcher in the fake project; OUT/RC capture everything
run() { OUT="$(cd "$SB" && PATH="$SB/bin:$PATH" bash ./sonora.sh "$@" 2>&1 < "${STDIN_FILE:-/dev/null}")"; RC=$?; }
calls() { cat "$CALLS"; }
line_of() { grep -n -m1 -- "$1" "$CALLS" | cut -d: -f1; }
count() { grep -c -- "$1" "$CALLS"; }

# --- scenarios -------------------------------------------------------------------------------------------------------

section "first run: install, env files, database, generate, migrate, seed - in that order"
new_project; run setup
check "exits successfully" '[ "$RC" = 0 ]'
check "installs dependencies" '[ "$(count "pnpm install")" = 1 ]'
check "starts only Postgres by default" 'grep -q "up -d postgres$" "$CALLS" && ! grep -q "redis" "$CALLS"'
check "waits for Postgres with pg_isready as the right user/db" 'grep -q "pg_isready -U sonora -d sonora" "$CALLS"'
I=$(line_of "pnpm install"); U=$(line_of "up -d postgres"); G=$(line_of "prisma generate"); M=$(line_of "migrate deploy"); S=$(line_of "db:seed")
check "order: install < database < generate < migrate < seed" '[ -n "$I" ] && [ "$I" -lt "$U" ] && [ "$U" -lt "$G" ] && [ "$G" -lt "$M" ] && [ "$M" -lt "$S" ]'
check "writes DATABASE_URL from docker-compose.yml, with the password percent-encoded" 'grep -q "^DATABASE_URL=\"postgresql://sonora:p%40ss%3Aw%2Frd%251@localhost:5432/sonora?schema=public\"$" "$SB/apps/api/.env"'
check "creates the web env file from the example" 'grep -q NEXT_PUBLIC_API_URL "$SB/apps/web/.env.local"'

section "second run: nothing to install or generate, but migrate + seed still run (idempotent)"
: > "$CALLS"; run setup
check "exits successfully" '[ "$RC" = 0 ]'
check "does NOT reinstall" '[ "$(count "pnpm install")" = 0 ]'
check "does NOT regenerate the Prisma client" '[ "$(count "prisma generate")" = 0 ]'
check "still applies migrations and seeds" '[ "$(count "migrate deploy")" = 1 ] && [ "$(count "db:seed")" = 1 ]'
check "says dependencies are up to date" 'echo "$OUT" | grep -q "up to date"'

section "change detection"
echo "# changed" >> "$SB/pnpm-lock.yaml"; : > "$CALLS"; run setup
check "a changed lockfile triggers an install" '[ "$(count "pnpm install")" = 1 ]'
check "...but not a Prisma generate" '[ "$(count "prisma generate")" = 0 ]'
echo "model Project { id String @id }" >> "$SB/apps/api/prisma/schema.prisma"; : > "$CALLS"; run setup
check "a changed Prisma schema triggers generate" '[ "$(count "prisma generate")" = 1 ]'
check "...but not an install" '[ "$(count "pnpm install")" = 0 ]'
: > "$CALLS"; run setup --no-install
check "--no-install skips install even when it would run" '[ "$(count "pnpm install")" = 0 ]'

section "your env files are never overwritten"
new_project; printf 'DATABASE_URL="postgresql://me:mine@db.example:5432/custom"\nOTHER=1\n' > "$SB/apps/api/.env"; run setup
check "existing DATABASE_URL is left exactly as is" 'grep -q "me:mine@db.example" "$SB/apps/api/.env" && [ "$(grep -c DATABASE_URL "$SB/apps/api/.env")" = 1 ]'
new_project; printf 'OTHER=1\nSECRET=keepme\n' > "$SB/apps/api/.env"; run setup
check ".env without DATABASE_URL gets one appended, keeping the other lines" 'grep -q "^OTHER=1$" "$SB/apps/api/.env" && grep -q "^SECRET=keepme$" "$SB/apps/api/.env" && grep -q "^DATABASE_URL=" "$SB/apps/api/.env"'
new_project; echo 'NEXT_PUBLIC_API_URL=http://custom:9' > "$SB/apps/web/.env.local"; run setup
check "existing web .env.local is untouched" 'grep -q "custom:9" "$SB/apps/web/.env.local"'

section "compose values: quoted, unquoted, extra spaces"
new_project; printf 'services:\n  postgres:\n    environment:\n      POSTGRES_USER:   dev\n      POSTGRES_PASSWORD: plain\n      POSTGRES_DB: "mydb"\n' > "$SB/docker-compose.yml"; run setup
check "parses them all" 'grep -q "postgresql://dev:plain@localhost:5432/mydb" "$SB/apps/api/.env"'
new_project; printf 'services:\n  postgres:\n    image: postgres\n' > "$SB/docker-compose.yml"; run setup
check "unreadable compose file -> clear message, not a broken .env" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "Couldn.t read the database login" && [ ! -s "$SB/apps/api/.env" ]'

section "failure handling"
new_project; DB_NEVER_READY=1 SONORA_DB_WAIT=2 run setup
check "database never ready -> fails with the reason and the postgres log" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "didn.t become ready" && echo "$OUT" | grep -q "fake postgres log line"'
check "...and does not try to migrate" '[ "$(count "migrate deploy")" = 0 ]'
new_project; MIGRATE_FAIL=1 run setup
check "failed migration -> stops, explains, and does not seed" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "Migrations failed" && [ "$(count "db:seed")" = 0 ]'
new_project; DOCKER_DOWN=1 run setup
check "Docker not running -> says so BEFORE installing anything" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "not running" && [ "$(count "pnpm install")" = 0 ]'
new_project; rm "$SB/bin/docker"; run doctor
check "doctor: Docker missing -> reported, exit 1" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "Docker is not installed"'
new_project; run doctor
check "doctor: healthy setup -> exit 0" '[ "$RC" = 0 ] && echo "$OUT" | grep -q "All good"'
new_project; run bogus
check "unknown command -> exit 2 with usage" '[ "$RC" = 2 ] && echo "$OUT" | grep -q "Unknown option"'

section "reset-db is destructive, so it asks"
new_project; mkdir -p "$SB/apps/api/.data/storage"; echo x > "$SB/apps/api/.data/storage/f"; echo "no" > "$SB/in"; STDIN_FILE="$SB/in" run reset-db
check "anything but RESET cancels, changing nothing" '[ "$RC" != 0 ] && [ "$(count "DROP DATABASE")" = 0 ] && [ -f "$SB/apps/api/.data/storage/f" ] && echo "$OUT" | grep -q Cancelled'
echo "RESET" > "$SB/in"; : > "$CALLS"; STDIN_FILE="$SB/in" run reset-db
check "typing RESET drops and recreates the database" '[ "$RC" = 0 ] && grep -q "DROP DATABASE IF EXISTS \"sonora\" WITH (FORCE)" "$CALLS" && grep -q "CREATE DATABASE \"sonora\"" "$CALLS"'
check "...clears the saved song data" '[ ! -d "$SB/apps/api/.data" ]'
D=$(line_of "DROP DATABASE"); M=$(line_of "migrate deploy"); S=$(line_of "db:seed")
check "...then migrates and seeds again, in order" '[ "$D" -lt "$M" ] && [ "$M" -lt "$S" ]'
new_project; : > "$CALLS"; run reset-db --yes
check "--yes skips the question" '[ "$RC" = 0 ] && [ "$(count "DROP DATABASE")" = 1 ]'

section "stop / status / --all"
new_project; run stop
check "stop runs 'compose stop' (data kept)" 'grep -q "compose -f .*docker-compose.yml stop" "$CALLS" && ! grep -q " down" "$CALLS"'
new_project; run db --all
check "--all also starts Redis and MinIO" 'grep -q "up -d postgres redis minio" "$CALLS"'

# A background job in a non-interactive shell starts with SIGINT IGNORED, and an ignored signal can't be trapped. A real
# terminal runs the launcher in the foreground with default signal handling, so reproduce that by resetting SIGINT first.
start_launcher() { # start_launcher OUTFILE
  ( cd "$SB" && PATH="$SB/bin:$PATH" exec python3 -c 'import os, signal
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execvp("bash", ["bash", "./sonora.sh", "start"])' > "$1" 2>&1 ) &
  LP=$!
}
wait_for() { for _ in $(seq 1 60); do grep -q -- "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
servers_running() { pgrep -f "^sleep 4242$" | wc -l | tr -d " "; }
stop_launcher() { kill -"$1" "$LP" 2>/dev/null; for _ in $(seq 1 50); do kill -0 "$LP" 2>/dev/null || break; sleep 0.1; done; sleep 0.3; }

section "start: runs both servers, prefixes their logs, and Ctrl+C stops EVERYTHING"
new_project
start_launcher "$SB/start.out"
wait_for "$SB/start.out" "Web app is up"; wait_for "$SB/start.out" "web ready"; wait_for "$SB/start.out" "api listening"
check "reports both URLs" 'grep -q "API is up" "$SB/start.out" && grep -q "http://localhost:3000" "$SB/start.out"'
check "prefixes log lines with [api] and [web]" 'grep -q "^\[api\] api listening" "$SB/start.out" && grep -q "^\[web\] web ready" "$SB/start.out"'
check "both servers are running" '[ "$(servers_running)" -ge 2 ]'
check "writes a pidfile while running" '[ -f "$SB/.sonora/run.pid" ]'
OUT="$(cd "$SB" && PATH="$SB/bin:$PATH" timeout 20 bash ./sonora.sh start 2>&1)"; RC=$?
check "a second start is refused while the first runs" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "running already"'
check "...and that refusal didn't disturb the first one" '[ "$(servers_running)" -ge 2 ] && kill -0 "$LP" 2>/dev/null'
stop_launcher INT
check "the launcher exits after Ctrl+C" '! kill -0 "$LP" 2>/dev/null'
check "Ctrl+C leaves NO server processes behind" '[ "$(servers_running)" = 0 ]'
check "...removes the pidfile and says it stopped" '[ ! -f "$SB/.sonora/run.pid" ] && grep -q "Stopped" "$SB/start.out"'
check "logs are also kept on disk" '[ -s "$SB/.sonora/logs/api.log" ] && [ -s "$SB/.sonora/logs/web.log" ]'

section "start: a plain kill (SIGTERM) also shuts everything down"
new_project
start_launcher "$SB/start.out"
wait_for "$SB/start.out" "web ready"; wait_for "$SB/start.out" "api listening"
stop_launcher TERM
check "no server processes left after SIGTERM" '[ "$(servers_running)" = 0 ] && [ ! -f "$SB/.sonora/run.pid" ]'

section "a stale pidfile (a crashed earlier run) doesn't block starting"
new_project; mkdir -p "$SB/.sonora"; echo 999999 > "$SB/.sonora/run.pid"
start_launcher "$SB/start.out"
wait_for "$SB/start.out" "web ready"; wait_for "$SB/start.out" "Web app is up"
check "starts normally" 'grep -q "Web app is up" "$SB/start.out"'
stop_launcher INT
check "...and cleans up after itself" '[ "$(servers_running)" = 0 ]'

section "start refuses busy ports (and does not leave anything running)"
new_project; BUSY_PORT=4000 run start
check "API port busy -> clear message" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "Port 4000 is already in use"'
new_project; BUSY_PORT=3000 run start
check "web port busy -> clear message" '[ "$RC" != 0 ] && echo "$OUT" | grep -q "Port 3000 is already in use"'
check "nothing was started" '[ "$(pgrep -f "^sleep 4242$" | wc -l | tr -d " ")" = 0 ]'

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then printf 'Failed:\n'; printf '  - %s\n' "${FAILED[@]}"; exit 1; fi
