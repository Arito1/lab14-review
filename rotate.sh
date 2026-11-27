#!/usr/bin/env bash
# Rotate one database password without restarting anything.
# Usage: ./rotate.sh app | postgres | replicator
#   1. ALTER ROLE on the current primary   2. rewrite the secret file IN PLACE (same inode:
#   the bind mount keeps working)   3. replicator only: give the replica the new conninfo.
set -euo pipefail
cd "$(dirname "$0")"
role=${1:?usage: ./rotate.sh app|postgres|replicator}
case $role in
  app)        file=secrets/app_db_password.txt ;;
  postgres)   file=secrets/postgres_password.txt ;;
  replicator) file=secrets/replicator_password.txt ;;
  *) echo "unknown role $role" >&2; exit 2 ;;
esac
primary=$(cat config/db_host)
ts() { date -u +%T.%N | cut -c1-12; }
new=$(openssl rand -hex 16 | tr -d '\r')

echo "$(ts) ALTER ROLE $role on $primary"
docker compose exec -T "$primary" psql -U postgres -q -c "ALTER ROLE $role PASSWORD '$new'"
echo "$(ts) rewrite $file in place"
printf '%s\n' "$new" > "$file"

if [ "$role" = replicator ]; then
  standby=$([ "$primary" = db-primary ] && echo db-replica || echo db-primary)
  if [ "$(docker compose exec -T "$standby" psql -U postgres -Atc 'select pg_is_in_recovery()' 2>/dev/null | tr -d '\r')" = t ]; then
    echo "$(ts) new primary_conninfo on $standby + reload"
    docker compose exec -T "$standby" psql -U postgres -q -c \
      "ALTER SYSTEM SET primary_conninfo = 'host=$primary user=replicator password=$new application_name=walreceiver'" \
      -c "SELECT pg_reload_conf()"
  fi
fi
echo "$(ts) $role rotated"
