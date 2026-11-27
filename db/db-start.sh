#!/usr/bin/env bash
# One start script for both database containers. config/db_host decides the role:
#   I am the primary named in db_host (or my data dir is already initialised) -> start as is
#     (empty dir + primary = the official entrypoint: initdb + db/primary-init.sh);
#   empty data dir and someone else is the primary -> pg_basebackup -R from it = a replica.
# So rebuilding a failed old primary as a replica is: remove its volume, start it again.
set -euo pipefail
ME=${ME:?set ME to this service name}
PRIMARY=$(tr -d '\r\n' < /config/db_host)

if [ ! -s "$PGDATA/PG_VERSION" ] && [ "$PRIMARY" != "$ME" ]; then
  echo "$ME: empty data dir, $PRIMARY is the primary -> becoming its replica"
  until pg_isready -h "$PRIMARY" -U postgres -q; do sleep 1; done
  sleep 2
  mkdir -p "$PGDATA" && chown postgres:postgres "$PGDATA" && chmod 700 "$PGDATA"
  gosu postgres env PGPASSWORD="$(tr -d '\r\n' < /run/secrets/replicator_password)" \
    pg_basebackup -h "$PRIMARY" -U replicator -D "$PGDATA" -R -X stream -c fast
  echo "$ME: base backup done, starting as a hot standby of $PRIMARY"
  exec gosu postgres postgres -c hot_standby=on
fi
exec docker-entrypoint.sh postgres
