#!/usr/bin/env bash
# Security audit of the lab14ha stack. Exit 1 = at least one check failed.
# Run from the project directory: ./audit.sh
set -uo pipefail
cd "$(dirname "$0")"
fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1"; else echo "FAIL  $1 (got: $2)"; fail=1; fi; }

# 1. DB reachable from untrusted networks: no published port on either database
for db in db-primary db-replica; do
  check "$db publishes no port" "$(docker inspect $(docker compose ps -q $db) \
    --format '{{json .HostConfig.PortBindings}}')" "{}"
done

# 2. Credentials in plain text: no PASSWORD= in any container's environment
#    (POSTGRES_PASSWORD_FILE is a path, not a password, so it does not match)
check "no PASSWORD= in any container's environment" "$(docker inspect $(docker compose ps -q) \
  --format '{{json .Config.Env}}' | grep -o '[A-Z_]*PASSWORD=' | wc -l | tr -d ' ')" 0

# 3. Admin access open: the web zones and the writer do not run as root
for svc in $(docker compose ps --services | grep -E '^(web-|writer)'); do
  uid=$(docker compose exec -T "$svc" id -u | tr -d '\r')
  check "$svc does not run as root (uid=$uid)" "$([ "$uid" != 0 ] && echo non-root || echo root)" non-root
done

# 4. Secrets in Git: nothing under secrets/ or .env is tracked, and never was
if git rev-parse --git-dir >/dev/null 2>&1; then
  check "no secrets/ or .env tracked by git" "$(git ls-files -- secrets .env | wc -l | tr -d ' ')" 0
  check ".env and secrets/ never in git history" "$(git log --all --oneline -- .env secrets | wc -l | tr -d ' ')" 0
  check ".gitignore covers secrets/ backups/ .env" \
    "$(git check-ignore -q secrets/x && git check-ignore -q backups/x && git check-ignore -q .env && echo yes || echo no)" yes
else
  echo "INFO  no git repository here (history check skipped)"
fi

# 5. No plain-text password file lying around for compose to interpolate
check "no .env file with a password" "$( [ -f .env ] && grep -c PASSWORD .env || echo 0)" 0

# 6. No forgotten override merged into the running configuration
check "no compose.override.yaml" "$( [ -f compose.override.yaml ] && echo present || echo absent)" absent

exit $fail
