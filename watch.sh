#!/usr/bin/env bash
# What a user sees: one request every 0.5 s. Prints each answer and, at the end,
# how many requests failed (HTTP) and how many pages showed db=DOWN.
# Usage: ./watch.sh http://localhost:8080/            (Ctrl-C to stop)
#        DURATION=60 ./watch.sh http://localhost:8080/ (stop after 60 s)
URL=${1:-http://localhost:8080/}
DURATION=${DURATION:-0}
ok=0; http_fail=0; db_down=0; first_bad=""; last_bad=""
summary() {
  echo "---- watch.sh summary: requests=$((ok + http_fail + db_down)) ok=$ok http_fail=$http_fail db_down=$db_down first_bad=${first_bad:--} last_bad=${last_bad:--}"
  exit 0
}
trap summary INT TERM
start=$(date +%s)
while true; do
  t=$(date -u +%T.%N | cut -c1-12)
  out=$(curl -s -m 2 -w '|%{http_code}' "$URL")
  code=${out##*|}; body=${out%|*}; body=${body%$'\n'}
  if [ "$code" != "200" ]; then
    http_fail=$((http_fail + 1)); last_bad=$t; first_bad=${first_bad:-$t}
    echo "$t HTTP $code FAIL"
  elif [[ "$body" == *"db=DOWN"* ]]; then
    db_down=$((db_down + 1)); last_bad=$t; first_bad=${first_bad:-$t}
    echo "$t HTTP 200 $body"
  else
    ok=$((ok + 1))
    echo "$t HTTP 200 $body"
  fi
  if [ "$DURATION" -gt 0 ] && [ $(( $(date +%s) - start )) -ge "$DURATION" ]; then summary; fi
  sleep 0.5
done
