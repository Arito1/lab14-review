#!/usr/bin/env bash
# RPO after a failover = rows the writer REPORTED as written (after COMMIT)
# that are NOT in the new primary.
# Usage: ./rpo.sh <since, e.g. 5m>   (run after the failover, db_host = new primary)
cd "$(dirname "$0")"
since=${1:-10m}
primary=$(cat config/db_host)
tmp=$(mktemp -d)
# comm needs LEXICAL order (sort, not sort -n)
docker compose logs --no-log-prefix --since "$since" writer | grep -oE 'wrote id=[0-9]+' \
  | cut -d= -f2 | sort > "$tmp/written"
docker compose exec -T "$primary" psql -U postgres -d app -Atc "SELECT id FROM notes" \
  | tr -d '\r' | sort > "$tmp/present"
lost=$(comm -23 "$tmp/written" "$tmp/present" | sort -n)
echo "new primary: $primary"
echo "writer reported written (last $since): $(wc -l < "$tmp/written")  (ids $(sort -n "$tmp/written" | head -1)..$(sort -n "$tmp/written" | tail -1))"
echo "rows in new primary: $(wc -l < "$tmp/present")"
echo "reported but missing (RPO, rows): $(printf '%s' "$lost" | grep -c . )"
[ -n "$lost" ] && echo "missing ids: $(echo $lost | tr '\n' ' ')"
rm -rf "$tmp"
