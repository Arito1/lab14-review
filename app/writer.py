# The writer: inserts one row into notes every INTERVAL seconds and reports every
# row it wrote (after COMMIT). Its log is the ground truth for the RPO:
# "rows the writer reported as written that are not in the new primary".
#
# Starter behaviour (practice 14): the password is read ONCE, at start-up, and the
# connection is kept open. The DB host is re-read on every reconnect.
import os
import sys
import time
from datetime import datetime, timezone

import psycopg

ZONE = os.environ.get("ZONE", "writer")
INTERVAL = float(os.environ.get("INTERVAL", "0.2"))
DB_HOST_FILE = os.environ.get("DB_HOST_FILE", "/config/db_host")
DB_PASSWORD_FILE = os.environ.get("DB_PASSWORD_FILE", "/run/secrets/app_db_password")
REREAD_SECRET = os.environ.get("REREAD_SECRET", "0") == "1"


def ts():
    return datetime.now(timezone.utc).strftime("%H:%M:%S.%f")[:12]


def read(path):
    with open(path) as f:
        return f.read().strip()


def log(msg):
    print(f"{ts()} {msg}", flush=True)


PASSWORD = read(DB_PASSWORD_FILE)
log("writer started, password re-read on every reconnect" if REREAD_SECRET else "writer started, password read ONCE at start-up")

conn = None
while True:
    try:
        if conn is None:
            host = read(DB_HOST_FILE)
            password = read(DB_PASSWORD_FILE) if REREAD_SECRET else PASSWORD
            conn = psycopg.connect(host=host, dbname="app", user="app", password=password,
                                   connect_timeout=2, autocommit=True)
            log(f"connected to {host}")
        row_id = conn.execute("INSERT INTO notes (zone, msg) VALUES (%s, %s) RETURNING id",
                              (ZONE, f"order at {ts()}")).fetchone()[0]
        log(f"wrote id={row_id}")
    except Exception as e:  # noqa: BLE001
        first = str(e).strip().splitlines()[0][:120] if str(e).strip() else type(e).__name__
        log(f"write FAILED: {first}")
        try:
            if conn is not None:
                conn.close()
        except Exception:  # noqa: BLE001
            pass
        conn = None
        time.sleep(1)
        continue
    time.sleep(INTERVAL)
