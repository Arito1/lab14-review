# Narxoz Shop web tier: one page that shows the zone and the database state.
# The DB host (/config/db_host) and the password (/run/secrets/app_db_password)
# are read on EVERY request, so a failover or a password rotation needs no restart.
import os
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import TimeoutError as FuturesTimeout
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg

ZONE = os.environ.get("ZONE", "?")
DB_HOST_FILE = os.environ.get("DB_HOST_FILE", "/config/db_host")
DB_PASSWORD_FILE = os.environ.get("DB_PASSWORD_FILE", "/run/secrets/app_db_password")


def read(path):
    with open(path) as f:
        return f.read().strip()


POOL = ThreadPoolExecutor(max_workers=16)
CHECK_TIMEOUT = float(os.environ.get("CHECK_TIMEOUT", "1.5"))


def check_db():
    # Task 3 fix: a hard limit on the whole check. connect_timeout does not cover the DNS
    # lookup, and a dead container's name takes 5-8 s to fail: the page hung instead of
    # saying db=DOWN.
    future = POOL.submit(_check_db)
    try:
        return future.result(timeout=CHECK_TIMEOUT)
    except FuturesTimeout:
        return f"db=DOWN db_host={read(DB_HOST_FILE)} err='timeout {CHECK_TIMEOUT}s'"


def _check_db():
    host = "?"
    try:
        host = read(DB_HOST_FILE)
        with psycopg.connect(host=host, dbname="app", user="app",
                             password=read(DB_PASSWORD_FILE), connect_timeout=2) as conn:
            rows = conn.execute("SELECT count(*) FROM notes").fetchone()[0]
        return f"db=ok rows={rows} db_host={host}"
    except Exception as e:  # noqa: BLE001 - any failure is "DOWN" for the page
        reason = str(e).strip().splitlines()[0][:80] if str(e).strip() else type(e).__name__
        return f"db=DOWN db_host={host} err={reason!r}"


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/healthz":
            body = f"ok zone={ZONE}\n"
        else:
            now = datetime.now(timezone.utc).strftime("%H:%M:%S.%f")[:12]
            body = f"Narxoz Shop zone={ZONE} {check_db()} checked {now}\n"
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    print(f"web zone={ZONE} listening on :8000", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8000), Page).serve_forever()
