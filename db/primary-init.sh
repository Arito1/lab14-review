#!/usr/bin/env bash
# Runs once, on an empty data directory (docker-entrypoint-initdb.d).
# Roles: app (the application), replicator (streaming replication). Passwords come from files.
set -euo pipefail
APP_PW=$(tr -d '\r\n' < /run/secrets/app_db_password)
REPL_PW=$(tr -d '\r\n' < /run/secrets/replicator_password)

psql -v ON_ERROR_STOP=1 -U postgres <<SQL
CREATE ROLE app LOGIN PASSWORD '${APP_PW}';
CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD '${REPL_PW}';
CREATE DATABASE app OWNER app;
\c app
CREATE TABLE notes (
  id         bigserial PRIMARY KEY,
  zone       text,
  msg        text,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE notes OWNER TO app;
SQL

echo "host replication replicator all scram-sha-256" >> "$PGDATA/pg_hba.conf"
