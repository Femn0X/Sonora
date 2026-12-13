#!/usr/bin/env bash
#
# Sonora launcher: one command to install what's missing, bring up the database, apply the SQL migrations,
# seed the demo user and start the app.
#
#   ./sonora.sh            install if needed, database + migrations + seed, then start API and web   (same as "start")
#   ./sonora.sh setup      everything except starting the servers
#   ./sonora.sh db         just the database: start Postgres, migrate, seed
#   ./sonora.sh stop       stop the database containers (your data is kept)
#   ./sonora.sh reset-db   DROP and recreate the database (asks first; also clears saved song data)
#   ./sonora.sh status     what is running / reachable
#   ./sonora.sh doctor     check that the tools this needs are installed
#
# Options: --open (open the browser), --yes (don't ask), --all (also start Redis + MinIO), --no-install
# Needs: Node 18+, pnpm, Docker. macOS and Linux (on Windows use WSL or Git Bash).

set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT" || exit 1

STATE_DIR="$ROOT/.sonora"
API_PORT="${PORT:-4000}"
WEB_PORT="${WEB_PORT:-3000}"
DB_WAIT="${SONORA_DB_WAIT:-60}"
COMPOSE_FILE="$ROOT/docker-compose.yml"
API_ENV="$ROOT/apps/api/.env"
WEB_ENV="$ROOT/apps/web/.env.local"
STAMP="$ROOT/node_modules/.sonora-install-stamp"
SCHEMA_STAMP="$STATE_DIR/prisma-schema.stamp"
PIDFILE="$STATE_DIR/run.pid"

if [ -t 1 ]; then
  BOLD=$(printf '\033[1m'); DIM=$(printf '\033[2m'); RED=$(printf '\033[31m'); GREEN=$(printf '\033[32m'); YELLOW=$(printf '\033[33m'); RESET=$(printf '\033[0m')
else
  BOLD=""; DIM=""; RED=""; GREEN=""; YELLOW=""; RESET=""
fi
info() { printf '%s\n' "${BOLD}▸${RESET} $*"; }
ok()   { printf '%s\n' "${GREEN}✓${RESET} $*"; }
warn() { printf '%s\n' "${YELLOW}!${RESET} $*"; }
bad()  { printf '%s\n' "${RED}✗${RESET} $*" >&2; }
die()  { bad "$*"; exit 1; }

OPEN_BROWSER=0; ASSUME_YES=0; START_ALL=0; SKIP_INSTALL=0
have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------------------------------------------
# prerequisites
# ---------------------------------------------------------------------------------------------------------------

COMPOSE_CMD=""
detect_compose() {
  if have docker && docker compose version >/dev/null 2>&1; then COMPOSE_CMD="docker compose"
  elif have docker-compose; then COMPOSE_CMD="docker-compose"
  else COMPOSE_CMD=""; fi
}
compose() { $COMPOSE_CMD -f "$COMPOSE_FILE" "$@"; }

node_major() { node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0; }

# Print a line per problem; return non-zero if any "hard" requirement is missing.
check_tools() {
  local need_docker="$1" problems=0
  if ! have node; then bad "Node.js is not installed. Install Node 18 or newer: https://nodejs.org"; problems=1
  elif [ "$(node_major)" -lt 18 ]; then bad "Node $(node -v) is too old; Sonora needs Node 18 or newer."; problems=1
  else ok "Node $(node -v)"; fi

  if ! have pnpm; then
    if have corepack && corepack enable >/dev/null 2>&1 && have pnpm; then ok "pnpm enabled via corepack"
    else bad "pnpm is not installed. Run: npm install -g pnpm   (or: corepack enable)"; problems=1; fi
  else ok "pnpm $(pnpm -v 2>/dev/null)"; fi

  if [ "$need_docker" = 1 ]; then
    detect_compose
    if ! have docker; then bad "Docker is not installed. Install Docker Desktop: https://www.docker.com/products/docker-desktop"; problems=1
    elif ! docker info >/dev/null 2>&1; then bad "Docker is installed but not running. Start Docker Desktop and try again."; problems=1
    elif [ -z "$COMPOSE_CMD" ]; then bad "Docker Compose is missing (needs the 'docker compose' plugin)."; problems=1
    else ok "Docker is running ($COMPOSE_CMD)"; fi
  fi
  return $problems
}

port_busy() {
  local port="$1"
  if have lsof; then lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; return $?; fi
  if have nc; then nc -z localhost "$port" >/dev/null 2>&1; return $?; fi
  return 1
}

# ---------------------------------------------------------------------------------------------------------------
# install (only when something changed)
# ---------------------------------------------------------------------------------------------------------------

checksum() {
  if have shasum; then shasum -a 256; elif have sha256sum; then sha256sum; else cksum; fi
}

dependency_fingerprint() {
  { cat pnpm-lock.yaml package.json 2>/dev/null; cat apps/*/package.json packages/*/package.json 2>/dev/null; } | checksum | awk '{print $1}'
}

ensure_install() {
  if [ "$SKIP_INSTALL" = 1 ]; then warn "Skipping install (--no-install)"; return 0; fi
  local now; now="$(dependency_fingerprint)"
  if [ -d node_modules ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$now" ]; then
    ok "Dependencies are up to date"; return 0
  fi
  info "Installing dependencies (first run, or package files changed)..."
  pnpm install || die "pnpm install failed. Scroll up for the reason; fix it and run ./sonora.sh again."
  mkdir -p node_modules && printf '%s' "$now" > "$STAMP"
  ok "Dependencies installed"
}

# ---------------------------------------------------------------------------------------------------------------
# environment files (never overwrites yours)
# ---------------------------------------------------------------------------------------------------------------

compose_value() { # compose_value POSTGRES_USER
  sed -n "s/^[[:space:]]*$1:[[:space:]]*\"\{0,1\}\([^\"#]*[^\"# ]\)\"\{0,1\}[[:space:]]*\$/\1/p" "$COMPOSE_FILE" | head -1
}

# Percent-encode a value for use inside a URL (a password containing @ : / % # would otherwise break DATABASE_URL).
urlencode() {
  local LC_ALL=C s="$1" out="" i c
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in [a-zA-Z0-9._~-]) out+="$c" ;; *) out+="$(printf '%%%02X' "'$c")" ;; esac
  done
  printf '%s' "$out"
}

database_url_from_compose() {
  local u p d
  u="$(compose_value POSTGRES_USER)"; p="$(compose_value POSTGRES_PASSWORD)"; d="$(compose_value POSTGRES_DB)"
  [ -n "$u" ] && [ -n "$p" ] && [ -n "$d" ] || return 1
  printf 'postgresql://%s:%s@localhost:5432/%s?schema=public' "$(urlencode "$u")" "$(urlencode "$p")" "$(urlencode "$d")"
}

ensure_env_files() {
  if [ ! -f "$API_ENV" ]; then
    local url; url="$(database_url_from_compose)" || die "Couldn't read the database login from docker-compose.yml. Create apps/api/.env with DATABASE_URL=... yourself."
    printf 'DATABASE_URL="%s"\n' "$url" > "$API_ENV"
    ok "Created apps/api/.env from docker-compose.yml"
  elif ! grep -q '^[[:space:]]*DATABASE_URL=' "$API_ENV"; then
    local url; url="$(database_url_from_compose)" || die "apps/api/.env has no DATABASE_URL and docker-compose.yml doesn't say what it should be."
    printf '\nDATABASE_URL="%s"\n' "$url" >> "$API_ENV"
    ok "Added DATABASE_URL to apps/api/.env"
  else
    ok "apps/api/.env found (left untouched)"
  fi
  if [ ! -f "$WEB_ENV" ]; then
    if [ -f "$ROOT/apps/web/.env.local.example" ]; then cp "$ROOT/apps/web/.env.local.example" "$WEB_ENV"
    else printf 'NEXT_PUBLIC_API_URL=http://localhost:%s\n' "$API_PORT" > "$WEB_ENV"; fi
    ok "Created apps/web/.env.local"
  fi
}

# ---------------------------------------------------------------------------------------------------------------
# database
# ---------------------------------------------------------------------------------------------------------------

db_user() { compose_value POSTGRES_USER; }
db_name() { compose_value POSTGRES_DB; }

db_ready() { compose exec -T postgres pg_isready -U "$(db_user)" -d "$(db_name)" >/dev/null 2>&1; }

db_up() {
  info "Starting Postgres..."
  local services="postgres"; [ "$START_ALL" = 1 ] && services="postgres redis minio"
  compose up -d $services >/dev/null || die "Couldn't start the database containers. Is something else using port 5432?"
  local waited=0
  while ! db_ready; do
    if [ "$waited" -ge "$DB_WAIT" ]; then
      bad "Postgres didn't become ready within ${DB_WAIT}s. Last log lines:"
      compose logs --tail 15 postgres >&2 || true
      exit 1
    fi
    sleep 1; waited=$((waited + 1))
  done
  ok "Postgres is ready"
}

prisma_generate_if_needed() {
  mkdir -p "$STATE_DIR"
  local now; now="$(checksum < apps/api/prisma/schema.prisma | awk '{print $1}')"
  if [ -f "$SCHEMA_STAMP" ] && [ "$(cat "$SCHEMA_STAMP")" = "$now" ]; then return 0; fi
  info "Generating the Prisma client (schema changed)..."
  pnpm --filter @sonora/api exec prisma generate >/dev/null || die "prisma generate failed."
  printf '%s' "$now" > "$SCHEMA_STAMP"
  ok "Prisma client generated"
}

db_migrate() {
  info "Applying SQL migrations..."
  if ! pnpm --filter @sonora/api exec prisma migrate deploy; then
    bad "Migrations failed. Common causes:"
    bad "  - the database already has tables that weren't created by migrations -> ./sonora.sh reset-db"
    bad "  - DATABASE_URL in apps/api/.env doesn't match docker-compose.yml"
    exit 1
  fi
  ok "Database schema is up to date"
}

db_seed() {
  info "Making sure the demo user exists..."
  pnpm --filter @sonora/api db:seed >/dev/null || die "Seeding failed. Run: pnpm --filter @sonora/api db:seed   to see why."
  ok "Demo user ready"
}

# ---------------------------------------------------------------------------------------------------------------
# running
# ---------------------------------------------------------------------------------------------------------------

CHILD_PIDS=""
kill_tree() { # kill a process and everything it started
  local pid="$1" child
  for child in $(pgrep -P "$pid" 2>/dev/null); do kill_tree "$child"; done
  kill "$pid" 2>/dev/null || true
}
cleanup() {
  trap - INT TERM EXIT
  local pid
  for pid in $CHILD_PIDS; do kill_tree "$pid"; done
  rm -f "$PIDFILE"
  printf '\n%s\n' "${DIM}Stopped. The database keeps running; ./sonora.sh stop shuts it down.${RESET}"
}

# Prefix each log line with [api] / [web] and keep a copy on disk. A plain `read` loop on purpose: awk/sed on Linux
# (mawk) read pipes in blocks, which would hold your server logs back until the buffer fills.
prefixed() { # prefixed LABEL  (reads stdin)
  local label="$1" line
  while IFS= read -r line || [ -n "$line" ]; do
    printf '[%s] %s\n' "$label" "$line"
  done | tee -a "$STATE_DIR/logs/$label.log"
}

wait_for_http() { # wait_for_http URL SECONDS
  local url="$1" limit="$2" waited=0
  while ! curl -fsS -o /dev/null "$url" 2>/dev/null; do
    [ "$waited" -ge "$limit" ] && return 1
    sleep 1; waited=$((waited + 1))
  done
}

start_servers() {
  mkdir -p "$STATE_DIR/logs"
  if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
    die "Sonora seems to be running already (pid $(cat "$PIDFILE")). Stop it with Ctrl+C in that terminal first."
  fi
  port_busy "$API_PORT" && die "Port $API_PORT is already in use (is another API running?). Free it or set PORT=<other>."
  port_busy "$WEB_PORT" && die "Port $WEB_PORT is already in use (another Next.js dev server?). Free it or set WEB_PORT=<other>."

  echo $$ > "$PIDFILE"
  trap cleanup INT TERM EXIT

  info "Starting the API on :$API_PORT and the web app on :$WEB_PORT (Ctrl+C stops both)..."
  : > "$STATE_DIR/logs/api.log"; : > "$STATE_DIR/logs/web.log"
  ( PORT="$API_PORT" pnpm --filter @sonora/api dev 2>&1 | prefixed api ) &
  CHILD_PIDS="$CHILD_PIDS $!"
  ( pnpm --filter @sonora/web dev 2>&1 | prefixed web ) &
  CHILD_PIDS="$CHILD_PIDS $!"

  if wait_for_http "http://localhost:$API_PORT/health" 60; then ok "API is up:      http://localhost:$API_PORT"
  else warn "The API hasn't answered after 60s. Check the [api] lines above."; fi
  if wait_for_http "http://localhost:$WEB_PORT" 90; then ok "Web app is up:  ${BOLD}http://localhost:$WEB_PORT${RESET}"
  else warn "The web app hasn't answered after 90s. Check the [web] lines above."; fi
  [ "$OPEN_BROWSER" = 1 ] && { have open && open "http://localhost:$WEB_PORT" || { have xdg-open && xdg-open "http://localhost:$WEB_PORT"; }; } >/dev/null 2>&1

  wait
}

# ---------------------------------------------------------------------------------------------------------------
# commands
# ---------------------------------------------------------------------------------------------------------------

cmd_setup() {
  check_tools 1 || exit 1
  ensure_install
  ensure_env_files
  db_up
  prisma_generate_if_needed
  db_migrate
  db_seed
}

cmd_start() { cmd_setup; start_servers; }

cmd_db() {
  check_tools 1 || exit 1
  ensure_install
  ensure_env_files
  db_up
  prisma_generate_if_needed
  db_migrate
  db_seed
}

cmd_stop() {
  check_tools 1 >/dev/null 2>&1 || true
  detect_compose
  [ -n "$COMPOSE_CMD" ] || die "Docker Compose isn't available."
  compose stop >/dev/null && ok "Database containers stopped (data kept)."
}

confirm() { # confirm "message" -> returns 0 if the user typed RESET (or --yes)
  [ "$ASSUME_YES" = 1 ] && return 0
  printf '%s\n' "${YELLOW}$1${RESET}"
  printf 'Type RESET to continue: '
  local answer=""; read -r answer
  [ "$answer" = "RESET" ]
}

cmd_reset_db() {
  check_tools 1 || exit 1
  ensure_env_files
  confirm "This DELETES every project, version and user in the '$(db_name)' database, and the saved song data in apps/api/.data." || { warn "Cancelled; nothing was changed."; exit 1; }
  ensure_install
  db_up
  info "Recreating the database..."
  compose exec -T postgres psql -U "$(db_user)" -d postgres -v ON_ERROR_STOP=1 \
    -c "DROP DATABASE IF EXISTS \"$(db_name)\" WITH (FORCE)" -c "CREATE DATABASE \"$(db_name)\"" >/dev/null \
    || die "Couldn't recreate the database."
  rm -rf "$ROOT/apps/api/.data"
  prisma_generate_if_needed
  db_migrate
  db_seed
  ok "Database reset."
}

cmd_status() {
  detect_compose
  if [ -n "$COMPOSE_CMD" ] && docker info >/dev/null 2>&1; then
    if db_ready; then ok "Postgres: running and accepting connections"; else warn "Postgres: not running (./sonora.sh db)"; fi
  else warn "Docker isn't available/running"; fi
  port_busy "$API_PORT" && ok "API port $API_PORT: in use (probably Sonora)" || warn "API port $API_PORT: nothing listening"
  port_busy "$WEB_PORT" && ok "Web port $WEB_PORT: in use (probably Sonora)" || warn "Web port $WEB_PORT: nothing listening"
  [ -d node_modules ] && ok "Dependencies installed" || warn "Dependencies not installed yet"
  [ -f "$API_ENV" ] && ok "apps/api/.env present" || warn "apps/api/.env missing (created on first run)"
}

cmd_doctor() {
  info "Checking what Sonora needs..."
  local bad_count=0
  check_tools 1 || bad_count=1
  if [ -f "$COMPOSE_FILE" ]; then ok "docker-compose.yml found"; else bad "docker-compose.yml is missing"; bad_count=1; fi
  port_busy 5432 && warn "Port 5432 is in use (fine if it's Sonora's Postgres, a conflict if it's another one)"
  port_busy "$API_PORT" && warn "Port $API_PORT is in use"
  port_busy "$WEB_PORT" && warn "Port $WEB_PORT is in use"
  [ "$bad_count" = 0 ] && ok "All good. Run ./sonora.sh to start." || exit 1
}

usage() { sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'; }

# ---------------------------------------------------------------------------------------------------------------

COMMAND="start"
for arg in "$@"; do
  case "$arg" in
    --open) OPEN_BROWSER=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    --all) START_ALL=1 ;;
    --no-install) SKIP_INSTALL=1 ;;
    -h|--help|help) COMMAND="help" ;;
    start|setup|db|stop|reset-db|status|doctor) COMMAND="$arg" ;;
    *) bad "Unknown option or command: $arg"; usage >&2; exit 2 ;;
  esac
done

case "$COMMAND" in
  start) cmd_start ;;
  setup) cmd_setup ;;
  db) cmd_db ;;
  stop) cmd_stop ;;
  reset-db) cmd_reset_db ;;
  status) cmd_status ;;
  doctor) cmd_doctor ;;
  help) usage ;;
esac
