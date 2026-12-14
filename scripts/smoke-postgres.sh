#!/usr/bin/env bash
# smoke-postgres — boot the BUILT IMAGE on app-config.production.yaml against a
# real Postgres, and assert that every plugin migrated inside the one database
# it was given. The committed answer to "has this ever run on Postgres".
#
# Run: `make smoke-postgres` (after `make image`), or pass an image name. CI
# runs it on the image it is about to push.
#
# The role is created the way Mimir vends one: it owns a single database and
# has no CREATEDB. Backstage's default of a database per plugin fails on that
# role, so a pass here is also the proof that pluginDivisionMode: schema is in
# effect (docs/adrs/0015).
#
# Needs docker and curl. Needs network for the catalog's GitHub locations, but
# does not assert on them: this is about the database, and smoke-catalog owns
# ingestion.
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1

IMAGE="${1:-backstage:latest}"
# Not 7007, so a running `make dev` does not collide with the smoke.
PORT="${SMOKE_PORT:-17007}"

for _cmd in docker curl; do
  command -v "$_cmd" >/dev/null 2>&1 || { echo "smoke-postgres: missing prerequisite '$_cmd'" >&2; exit 1; }
done

ID="leidangr-smoke-$$"
NET="$ID"
PG="$ID-pg"
APP="$ID-app"

ok=0
cleanup() {
  if [[ "$ok" != 1 ]]; then
    echo "--- backend log (last 80 lines) ---" >&2
    docker logs --tail 80 "$APP" >&2 2>&1 || true
  fi
  docker rm -f "$APP" "$PG" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

fail() { echo "smoke-postgres FAIL: $*" >&2; exit 1; }

docker network create "$NET" >/dev/null
docker run -d --name "$PG" --network "$NET" -e POSTGRES_PASSWORD=smoke-admin postgres:16 >/dev/null

# Over TCP on purpose: the image's init phase runs a temporary server that
# listens on the socket only, and a check against that passes just before the
# server restarts.
pg_up=0
for _ in $(seq 1 60); do
  if docker exec "$PG" pg_isready -h 127.0.0.1 -U postgres -q 2>/dev/null; then pg_up=1; break; fi
  sleep 1
done
[[ "$pg_up" == 1 ]] || fail "postgres never accepted connections"

admin() { docker exec "$PG" psql -h 127.0.0.1 -U postgres -v ON_ERROR_STOP=1 -At "$@"; }
tenant() { docker exec -e PGPASSWORD=smoke "$PG" psql -h 127.0.0.1 -U leidangr -d leidangr -v ON_ERROR_STOP=1 -At "$@"; }

admin -c "CREATE ROLE leidangr LOGIN PASSWORD 'smoke' NOSUPERUSER NOCREATEDB" \
      -c "CREATE DATABASE leidangr OWNER leidangr" \
      -c "REVOKE CONNECT ON DATABASE leidangr FROM PUBLIC" >/dev/null

# Expanded with the +-guard below: bash before 4.4 (macOS ships 3.2) treats an
# empty array as unbound under `set -u`.
gh_env=()
if [[ -n "${GH_TOKEN:-}" ]]; then gh_env=(-e GH_TOKEN); fi

docker run -d --name "$APP" --network "$NET" -p "127.0.0.1:${PORT}:7007" \
  -e APP_BASE_URL="http://localhost:${PORT}" \
  -e POSTGRES_HOST="$PG" -e POSTGRES_PORT=5432 -e POSTGRES_DB=leidangr \
  -e POSTGRES_USER=leidangr -e POSTGRES_PASSWORD=smoke \
  -e PGSSLMODE=disable \
  ${gh_env[@]+"${gh_env[@]}"} "$IMAGE" >/dev/null

# Readiness answers 200 only once every plugin has initialised, and a plugin
# whose migration fails takes the process down. So this loop distinguishes
# "still booting" from "died", and does not wait out the clock on a dead one.
ready=0
for _ in $(seq 1 120); do
  if [[ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" != "true" ]]; then
    fail "the backend exited during startup"
  fi
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:${PORT}/.backstage/health/v1/readiness" || true)"
  if [[ "$code" == "200" ]]; then ready=1; break; fi
  sleep 2
done
[[ "$ready" == 1 ]] || fail "the backend never reported ready"

pass=1
check() { if [[ "$2" == "$3" ]]; then echo "  PASS $1"; else echo "  FAIL $1 (got: $2)"; pass=0; fi; }

echo "Checks:"
# Every migration file on disk has a row, so a migration added later is covered
# without editing this script.
applied="$(tenant -c "SELECT name FROM gildi.knex_migrations ORDER BY name")"
for f in plugins/gildi-backend/migrations/*.js; do
  name="$(basename "$f")"
  if printf '%s\n' "$applied" | grep -qxF "$name"; then
    echo "  PASS gildi migration applied: $name"
  else
    echo "  FAIL gildi migration missing: $name"; pass=0
  fi
done
check "catalog has its own schema" \
  "$(tenant -c "SELECT count(*) FROM information_schema.schemata WHERE schema_name = 'catalog'")" "1"
check "no per-plugin databases were created" \
  "$(admin -c "SELECT count(*) FROM pg_database WHERE datname LIKE 'backstage_plugin_%'")" "0"
check "the role still has no CREATEDB" \
  "$(admin -c "SELECT rolcreatedb FROM pg_roles WHERE rolname = 'leidangr'")" "f"

if [[ "$pass" == 1 ]]; then
  ok=1
  echo "smoke-postgres PASS: the image booted on the production config and migrated on Postgres"
  exit 0
fi
fail "see the checks above"
