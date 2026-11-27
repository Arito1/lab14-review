#!/usr/bin/env bash
# Automatic failover: 3 failed checks of the primary in a row = promote the replica.
# The primary is whatever config/db_host names (db-primary or db-replica); the other one is
# the standby. Steps (each printed with a UTC timestamp):
#   1. fence the old primary (docker compose stop: our "power switch", so a primary that
#      was only cut off by a network blip can't come back and take writes = no split brain)
#   2. promote the standby (pg_promote, wait until it accepts writes)
#   3. repoint config/db_host -> the web zones, the writer and the backup read it on every connect
#   4. wait for the first db=ok page through the load balancer
# Usage: ./failover.sh            (FENCE=0 ./failover.sh to skip step 1)
cd "$(dirname "$0")"
FENCE=${FENCE:-1}
ts() { date -u +%T.%N | cut -c1-12; }
PRIMARY=$(cat config/db_host)
STANDBY=$([ "$PRIMARY" = db-primary ] && echo db-replica || echo db-primary)
fails=0
echo "$(ts) watching $PRIMARY (standby: $STANDBY)"
while true; do
  # timeout 1: pg_isready -t 1 does not cover the DNS lookup, and the lookup of a dead
  # container's name takes ~5-8 s in Docker (run 1 finding). Now one check <= 1 s + exec.
  if docker compose exec -T "$STANDBY" timeout 1 pg_isready -h "$PRIMARY" -t 1 -q; then
    fails=0
  else
    fails=$((fails + 1))
    echo "$(ts) primary check failed ($fails/3)"
  fi
  if [ "$fails" -ge 3 ]; then
    if [ "$FENCE" = 1 ]; then
      docker compose stop -t 0 "$PRIMARY" >/dev/null 2>&1
      echo "$(ts) fenced: $PRIMARY stopped"
    fi
    docker compose exec -T "$STANDBY" psql -U postgres -Atqc \
      "SELECT pg_promote(wait => true, wait_seconds => 30)" >/dev/null
    echo "$(ts) promoted: $STANDBY in_recovery=$(docker compose exec -T "$STANDBY" \
      psql -U postgres -Atc 'SELECT pg_is_in_recovery()' | tr -d '\r')"
    echo "$STANDBY" > config/db_host
    echo "$(ts) repointed: config/db_host = $(cat config/db_host)"
    until curl -s -m 2 http://localhost:8080/ | grep -q 'db=ok'; do sleep 0.2; done
    echo "$(ts) first db=ok page: $(curl -s -m 2 http://localhost:8080/ | cut -c1-70)"
    break
  fi
  sleep 1
done
