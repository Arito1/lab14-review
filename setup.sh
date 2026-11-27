#!/usr/bin/env bash
# Creates the secrets (random, never committed) and points the app at the primary.
# tr -d '\r': openssl on Windows (Git Bash) ends its output with CRLF.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p secrets backups config
for s in postgres_password app_db_password replicator_password; do
  [ -s "secrets/$s.txt" ] || openssl rand -hex 16 | tr -d '\r' > "secrets/$s.txt"
done
echo db-primary > config/db_host
echo "secrets/ ready, config/db_host = $(cat config/db_host)"
