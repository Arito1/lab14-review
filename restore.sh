#!/usr/bin/env bash
# Restore the newest dump (or the one given) into a NEW database and swap it in by renaming.
#   app            -> app_broken_HHMMSS   (kept for forensics, nothing is dropped)
#   app_restored   -> app                 (the app and the writer reconnect to "app")
# MERGE=1 (default) then copies back the rows written AFTER the bad statement, which only
# exist in the broken database (their ids are above every id in the dump).
# Usage: ./restore.sh [backups/app-....dump]
set -euo pipefail
cd "$(dirname "$0")"
MERGE=${MERGE:-1}
ts() { date -u +%T.%N | cut -c1-12; }
P=$(cat config/db_host)
dump=${1:-$(ls -1t backups/app-*.dump | head -1)}
sql() { docker compose exec -T "$P" psql -U postgres -v ON_ERROR_STOP=1 -Atq "$@" | tr -d '\r'; }

echo "$(ts) restore $dump into app_restored on $P"
sql -c "DROP DATABASE IF EXISTS app_restored" -c "CREATE DATABASE app_restored OWNER app"
docker compose exec -T "$P" pg_restore -U postgres --no-owner --role=app -d app_restored < "$dump"
echo "$(ts) app_restored: $(sql -d app_restored -c "select count(*)||' rows, max id '||max(id) from notes")"

# never hand out an id again that existed in the broken database
seq=$(sql -d app -c "select last_value from notes_id_seq")
sql -d app_restored -c "select setval('notes_id_seq', $seq + 1000)" >/dev/null
echo "$(ts) app_restored: notes_id_seq -> $((seq + 1000)) (broken db was at $seq)"

broken=app_broken_$(date -u +%H%M%S)
sql -c "ALTER DATABASE app ALLOW_CONNECTIONS false" \
    -c "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE datname = 'app'" >/dev/null
sql -c "ALTER DATABASE app RENAME TO $broken" -c "ALTER DATABASE app_restored RENAME TO app"
# the renamed database keeps ALLOW_CONNECTIONS false: open it again (nobody uses that name)
sql -c "ALTER DATABASE $broken ALLOW_CONNECTIONS true"
echo "$(ts) swapped: app -> $broken, app_restored -> app (users see the data again)"

if [ "$MERGE" = 1 ]; then
  n=$(sql -d "$broken" -c "select count(*) from notes")
  docker compose exec -T "$P" bash -c \
    "psql -U postgres -d $broken -Atc 'COPY notes TO STDOUT' | psql -U postgres -d app -qc 'COPY notes FROM STDIN'"
  echo "$(ts) merged back $n row(s) written after the DELETE (from $broken)"
fi
echo "$(ts) app now: $(sql -d app -c "select count(*)||' rows, max id '||max(id) from notes")"
