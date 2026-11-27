#!/usr/bin/env bash
# Backup service: pg_dump -Fc of the "app" database every INTERVAL seconds (default 120)
# into /backups, keeping only the newest KEEP dumps (default 5). It dumps whatever
# config/db_host points at, so it follows a failover.
set -uo pipefail
INTERVAL=${INTERVAL:-120}
KEEP=${KEEP:-5}
export PGPASSWORD
while true; do
  PGPASSWORD=$(tr -d '\r\n' < /run/secrets/postgres_password)
  host=$(tr -d '\r\n' < /config/db_host)
  f=/backups/app-$(date -u +%Y%m%dT%H%M%SZ).dump
  if pg_dump -h "$host" -U postgres -Fc -f "$f.part" app; then
    mv "$f.part" "$f"
    echo "$(date -u +%T) backup $(basename "$f") from $host: $(stat -c %s "$f") bytes, $(pg_restore -l "$f" | grep -c 'TABLE DATA') table(s)"
  else
    rm -f "$f.part"
    echo "$(date -u +%T) backup FAILED from $host, retry in 10 s"
    sleep 10
    continue          # a failed backup is retried soon, not in INTERVAL seconds
  fi
  ls -1t /backups/app-*.dump 2>/dev/null | tail -n +$((KEEP + 1)) | while read -r old; do
    rm -f "$old" && echo "$(date -u +%T) pruned $(basename "$old")"
  done
  sleep "$INTERVAL"
done
