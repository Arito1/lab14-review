#!/usr/bin/env bash
# Back to a fresh region: empty databases, db-primary is the primary again.
cd "$(dirname "$0")"
docker compose down -v
echo db-primary > config/db_host
docker compose up -d
echo "waiting for the replica to stream..."
until [ "$(docker compose exec -T db-primary psql -U postgres -Atc \
  "select count(*) from pg_stat_replication where state='streaming'" 2>/dev/null | tr -d '\r')" = 1 ]; do sleep 1; done
until curl -s -m 2 http://localhost:8080/ | grep -q 'db=ok'; do sleep 0.5; done
echo "ready: $(curl -s http://localhost:8080/)"
