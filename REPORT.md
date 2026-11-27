# Lab 14 — High Availability, Security and Cost Optimization — REPORT

**Author:** Сапашев Артур (Sapashev Artur) · **Variant:** **Local Alternative (no AWS)** · **Date:** 2026-11-27 · all times **UTC**

Repository: `lab14-review` (this folder). Every command output quoted below is saved in full in [`evidence/`](evidence/);
the screenshots in [`screenshots/`](screenshots/) are images of those same outputs.

> **Starter note (honest).** The practice 14 handout (the `lab14ha/` project) was not available, so the starter
> was rebuilt from the lab text: HAProxy (`lb`, with the B4 `retries` / `redispatch` / `retry-on` lines), two app
> zones, a `writer`, a PostgreSQL 17 primary and an async streaming replica, secrets as files, `config/db_host`,
> `watch.sh`. Where my starter differs from the original, the numbers can differ too — that is noted where it matters.

## How to run

```bash
./setup.sh                 # random secrets in secrets/ (git-ignored), config/db_host = db-primary
docker compose up -d --build
./watch.sh http://localhost:8080/          # what a user sees (DURATION=60 ./watch.sh ... to stop by itself)
./audit.sh                 # security audit, exit 1 = something failed
./failover.sh              # automatic DB failover (Task 3)
./restore.sh               # restore the newest dump (Task 4)
./reset.sh                 # fresh region: docker compose down -v, db_host = db-primary, up -d
```

| file | what |
|---|---|
| `compose.yaml`, `haproxy.cfg` | the region: `lb`, `web-a`, `web-b`, `web-c`, `writer`, `db-primary`, `db-replica`, `backup` |
| `app/web.py`, `app/writer.py` | the shop page and the order writer (read `config/db_host` + the password file) |
| `db/db-start.sh`, `db/primary-init.sh`, `db/backup.sh` | one start script for both DBs (role from `config/db_host`), roles + table, backup loop |
| `audit.sh`, `rotate.sh` | Task 1 |
| `failover.sh`, `rpo.sh`, `RUNBOOK.md` | Task 3 |
| `restore.sh` | Task 4 |
| `REVIEW.md` | Task 5 — the document for the head of IT |

---

## Task 1 — The Audit Nobody Passed

### What I applied (the "previous engineer")

`compose.override.yaml` exactly as in the handout (DB port 5432 published, `web-b` as root, `DB_PASSWORD` from
`.env`), then `.env` with the app password and `git init && git add -A && git add -f secrets/ && git commit -m
"working config"`, `docker compose up -d` — [`evidence/t1-00-legacy-applied.txt`](evidence/t1-00-legacy-applied.txt).

Note: `.env` itself was **not** committed — `.gitignore` already listed it and only `secrets/` was forced with `-f`.
The same password still leaked through `secrets/app_db_password.txt` in the commit.

### Every finding, proved with a command — [`evidence/t1-02-findings.txt`](evidence/t1-02-findings.txt)

| # | audit finding | command that proves it | output (short) | removing enough, or rotate? |
|---|---|---|---|---|
| F1 | DB reachable from untrusted networks | `docker compose ps db-primary --format '{{.Ports}}'` and a login from **outside** the compose network: `docker run --rm postgres:17 psql "host=host.docker.internal port=5432 user=postgres password=<from git>"` | `0.0.0.0:5432->5432/tcp` · `connected as postgres (superuser=true) from outside the compose network` | removing the port is enough for the door, **but** the superuser was reachable with a leaked password → rotate `postgres` |
| F2 | credentials in plain text (container env) | `docker inspect $(docker compose ps -q) --format '{{.Name}} {{json .Config.Env}}' \| grep PASSWORD` | `/lab14ha-web-b-1 ["DB_PASSWORD=476e33…` | **rotate** `app` — anyone with `docker inspect`, `/proc/1/environ`, a crash dump or a child process saw it |
| F3 | admin access open (root container) | `docker compose exec web-b id` | `uid=0(root)` (web-a: `uid=10001(app)`) | removing is enough — recreate the container from the image (nothing installed as root survives) |
| F4 | credentials in Git | `git log --all --oneline -- .env secrets/` · `git ls-files secrets .env` · `git show HEAD:secrets/app_db_password.txt` | `914b9c1 working config` · 3 files · `476e33…` | **rotate all three** (`app`, `postgres`, `replicator`); deleting the files or the commit does not un-leak them |
| F5 | credentials in plain text (`.env` on disk) | `ls -l .env; cut -c1-22 .env` | `APP_DB_PASSWORD=476e33…` | **rotate** `app` (same value as F2) and delete the file |
| F6 | a forgotten override merged silently | `docker compose config` with and without the override | with: `db-primary ports=5432, web-b user=root` · `compose.yaml` only: `None, None` | removing is enough (it's the vehicle for F1–F3, F5) |

### `audit.sh` before the fix — [`evidence/t1-01-audit-before.txt`](evidence/t1-01-audit-before.txt)

```
FAIL  db-primary publishes no port (got: {"5432/tcp":[{"HostIp":"","HostPort":"5432"}]})
PASS  db-replica publishes no port
FAIL  no PASSWORD= in any container's environment (got: 1)
PASS  web-a does not run as root (uid=10001)
FAIL  web-b does not run as root (uid=0) (got: root)
PASS  writer does not run as root (uid=10001)
FAIL  no secrets/ or .env tracked by git (got: 3)
FAIL  .env and secrets/ never in git history (got: 1)
PASS  .gitignore covers secrets/ backups/ .env
FAIL  no .env file with a password (got: 1)
FAIL  no compose.override.yaml (got: present)
exit code: 1
```

### The fix

1. `rm compose.override.yaml .env && docker compose up -d` — db-primary and web-b recreated
   ([`t1-04`](evidence/t1-04-fix-override.txt)). Watched with `watch.sh`
   ([`t1-03`](evidence/t1-03-watch-during-recreate.txt)): **3 bad answers out of 41 in ~4 s**
   (1 `db=DOWN`, 2 timeouts while web-b was recreated) — removing the debug access is itself a short outage.
2. Rotate the `app` password **without downtime** (below), then `postgres` and `replicator` with `rotate.sh`
   ([`t1-08`](evidence/t1-08-rotate-all.txt)). The replicator rotation also gives the replica a new
   `primary_conninfo` (`ALTER SYSTEM` + `pg_reload_conf()`): streaming continued (`state=streaming`).
3. `rm -rf .git` (that history holds the old passwords and must never be pushed), `git init -b main` for
   `lab14-review` with `.gitignore` = `secrets/ backups/ .env` ([`t1-09`](evidence/t1-09-new-repo.txt)).
4. Proof the leaked passwords are dead — tested over the compose network (inside the container `localhost` is
   `trust` and would prove nothing):

```
app + password from git    : password authentication failed for user "app"
app + current secret file  : login OK
postgres + password from git    : password authentication failed for user "postgres"
postgres + current secret file  : login OK
```

### Rotation of the app password — measured ([`t1-05`](evidence/t1-05-watch-during-rotation.txt), [`t1-06`](evidence/t1-06-rotation.txt))

```
09:12:05.426 $ docker compose exec -T db-primary psql -U postgres -c "ALTER ROLE app PASSWORD '<new>'"
ALTER ROLE
09:12:06.502 $ printf '%s\n' <new> > secrets/app_db_password.txt   # same file, same inode
09:12:06.676 rotation done (no container restarted)
---- watch.sh summary: requests=30 ok=30 http_fail=0 db_down=0
```

- **Expected:** 0 failed requests. **Measured:** **0 of 30**, no restart.
- **Does the app need a restart?** No. `web.py` reads the password file on every request, and `>` rewrites the same
  file (same inode — checked with `stat -c %i` before/after), so the bind mount shows the new value at once.
- **The window.** Between `ALTER ROLE` and the file rewrite there are ~0.3–1 s (the `docker compose exec` overhead)
  in which a page that opens a **new** connection would show `db=DOWN`. PostgreSQL has one password per role, so the
  window can only be made small, not zero. Zero needs two roles (`app_blue`/`app_green`) or Secrets Manager-style
  "alternating users" rotation.
- **The writer** — the real finding ([`t1-07`](evidence/t1-07-writer-old-password.txt)): it read the password
  **once at start-up** and kept its connection, so after the rotation it kept writing… until the connection dropped:

```
09:12:37.049 write FAILED: terminating connection due to administrator command
09:12:38.068 write FAILED: ... FATAL:  password authentication failed for user "app"
09:12:39.093 write FAILED: ... FATAL:  password authentication failed for user "app"   (forever)
```

  A rotation that looks fine can be a delayed outage: the next failover or network blip kills the writer.
  **Fix:** the writer re-reads the file on every reconnect (`REREAD_SECRET=1`). Re-test after the next rotation:
  `09:13:30.943 write FAILED: terminating connection` → `09:13:31.971 connected to db-primary` (**1.0 s**).

### `audit.sh` after the fix — [`evidence/t1-10-audit-after.txt`](evidence/t1-10-audit-after.txt)

```
PASS  db-primary publishes no port
PASS  db-replica publishes no port
PASS  no PASSWORD= in any container's environment
PASS  web-a does not run as root (uid=10001)
PASS  web-b does not run as root (uid=10001)
PASS  writer does not run as root (uid=10001)
PASS  no secrets/ or .env tracked by git
PASS  .env and secrets/ never in git history
PASS  .gitignore covers secrets/ backups/ .env
PASS  no .env file with a password
PASS  no compose.override.yaml
exit code: 0
```

(One false alarm on the way: my own variable `REREAD_PASSWORD=1` matched the `PASSWORD=` check. Renamed to
`REREAD_SECRET` — the check is right to be strict.)

| drill | expected | measured |
|---|---|---|
| remove debug access (recreate 2 containers) | a few seconds of errors | 3 of 41 bad, ~4 s |
| rotate `app` password | 0 failed | 0 of 30 failed, 0 restarts |
| writer after rotation + dropped connection | reconnects | failed forever → fixed → reconnects in 1.0 s |

### Explain

**Was the `0.0.0.0/0` rule on 5432 exploitable from the internet (AWS: private subnet, `publicly_accessible =
false`)?** Not directly — there is no route from the internet to that subnet and the instance has no public address.
We remove it anyway because it is one change away from being open (someone flips `publicly_accessible`, adds a
peering, a VPN, a public subnet), because it lets **any** host inside the VPC — e.g. a compromised web server or
another team's instance — talk to the database, and because the auditor cannot verify "it's fine because of the
routing" in one place. Least privilege: only the web security group as the source. Locally it **was** exploitable:
the port was published on all interfaces of the laptop, and I logged in as the superuser from outside the compose
network with a password from git.

**Least privilege instead of the master user.** The application gets its own role (here `app`: owner of database
`app` only, `NOSUPERUSER`, no `CREATEROLE`/`CREATEDB`); ideally even narrower — `CONNECT` on one database, `USAGE` on
one schema, `SELECT/INSERT/UPDATE/DELETE` on its tables, a separate read-only role for the reporting script, and the
master password kept in Secrets Manager for migrations / break-glass only (or IAM database authentication). With the
master password an attacker can read and change **every** database, create roles and backdoor logins, change other
users' passwords, drop databases, revoke our access and (on self-managed PostgreSQL) run `COPY ... PROGRAM` = a shell
on the DB host. With the app role they can only touch the shop's tables.

**Why is deleting `.env` from the latest commit not enough?** Git keeps every version: `git log -p`, `git show
<old-commit>:.env` still print it, and every clone, fork, CI cache and backup of the repository already has it. Once
pushed, even rewriting history (`git filter-repo`) doesn't reach those copies. The only fix is to make the secret
worthless — **rotate** it — and then remove it from the files.

---

## Task 2 — The Zone Outage at Registration

### SPOF table

| component | copies | what happens when it fails | fixed in this lab? |
|---|---|---|---|
| load balancer `lb` (HAProxy) | **1** | **everything fails** — measured: 3 of 11 requests failed, 100 % for the ~6 s it was down ([`t2-04`](evidence/t2-04-watch-lb-killed.txt)) | **accepted** locally (one laptop); on AWS the ALB has a node in every AZ |
| web servers | 3 (zones a, b, c) | HAProxy marks it DOWN in ~2 s, retries/redispatches → **0** failed requests | **yes** (web-c added) |
| database | primary + async replica | writes fail until promotion | **yes** (Task 3: `failover.sh`, RTO 11 s) |
| DB address `config/db_host` | 1 file, but read on every connect | wrong value = everyone `db=DOWN`; a missing file = same | accepted: it is a file on the host; `failover.sh` is the only writer |
| `failover.sh` | 1 process | no automatic failover → RUNBOOK by hand | accepted (RUNBOOK); real fix = Patroni with a quorum / RDS |
| backups | 5 dumps on the same disk | lose the disk = lose data **and** backups | accepted for the lab; real: off-host copies |
| the laptop / Docker host | **1** | the whole "region" is gone | accepted — it's a lab (AWS: a real multi-AZ region) |
| the region | 1 | everything | accepted (cost of a second region) |

### Third zone

`web-c` (`ZONE: c`) in `compose.yaml` and `server web-c web-c:8000 check` in `haproxy.cfg`;
`docker compose up -d && docker compose restart lb` → round robin a → b → c ([`t2-01`](evidence/t2-01-web-c-added.txt)).

### The zone drill ([`t2-02`](evidence/t2-02-watch-zone-drill.txt), [`t2-03`](evidence/t2-03-zone-drill-actions.txt))

**Expected:** 0 failed requests (health check `inter 1s fall 2` + `retries 3` + `redispatch`), maybe a slow request.

```
09:15:55.488 $ docker compose kill web-a
09:16:06.756 $ docker compose kill web-b
web-a exited Exited (137)   web-b exited Exited (137)   web-c running
Server web/web-a is DOWN, reason: Layer4 timeout ... 2 active and 0 backup servers left.
Server web/web-b is DOWN, reason: Layer4 timeout ... 1 active and 0 backup servers left.
...
09:16:07.334 HTTP 200 Narxoz Shop zone=c db=ok rows=1828 db_host=db-primary
09:16:09.208 HTTP 200 Narxoz Shop zone=c db=ok rows=1837 db_host=db-primary
---- watch.sh summary: requests=43 ok=43 http_fail=0 db_down=0
```

**Measured:** **0 of 43** failed; the shop answered from zone c alone. Two requests (right after each kill) took
~1 s longer — the first try to the dead zone waits `timeout connect 1s`, then HAProxy retries on a live zone.
That is the cost of not knowing yet that the zone is dead (2 failed checks × 1 s).

| drill | expected failed | measured failed | seconds affected |
|---|---|---|---|
| kill zone a, then zone b | 0 | **0 / 43** | 0 (2 requests +1 s) |
| kill `lb` | all while down | **3 / 11** | ~6 s (100 %) |

**The one component with no copy:** `lb`, the HAProxy container (and, really, the laptop under all of it). On AWS
its place is taken by the **Application Load Balancer** — a managed service with nodes in every enabled AZ behind
one DNS name, replaced by AWS when a node fails.

### Explain

- **Capacity after losing a zone.** 2 AZs × 1: one server left = **50 %** of the fleet, but the peak needs 2 → the
  registration-week story (one server at 120 %). 3 AZs × 1: two left = **67 %** of the fleet = **exactly the
  peak**. 3 × 1 meets the rule with 3 servers; 2 × 2 needs 4. That's why 3 AZs are **cheaper** for the same rule
  (−1 instance ≈ −$11.88/month: t3.micro $7.59 + public IPv4 $3.65 + gp3 8 GB $0.64).
- **What "statically stable" buys during a real AZ outage.** Nothing has to be **launched** to survive. In a real
  outage every customer's auto scaling launches in the same remaining zones at the same time: capacity errors
  (`InsufficientInstanceCapacity`), throttled APIs, minutes of boot + warm-up. A statically stable fleet already
  has the capacity running; the control plane can be slow or broken and the shop is still fine.
- **Why might the AWS ASG still launch an instance, and is it a problem?** With `desired_capacity = 3` and one AZ
  removed, the ASG tries to get back to 3 in the remaining AZs (and later *rebalances* when the AZ returns,
  terminating one). It's not a problem — it's extra headroom we don't depend on; the problem would be to **need** it.
- **Extra cost of my change:** vs the practice (2 AZs × 1): one more t3.micro + its IPv4 + gp3 disk ≈ **+$11.88/
  month**, and the ALB gets a node (and an IPv4, $3.65) in the third AZ — **≈ +$15.5/month** in total.

---

## Task 3 — The Failover Only Aidar Knows

### `failover.sh`

Checks the primary every second from inside the replica; after **3 failed checks in a row**:
**fence** the old primary (`docker compose stop -t 0 db-primary` — our "power switch"), **promote** the replica
(`pg_promote(wait => true)`), **repoint** `config/db_host`, then wait for the **first `db=ok` page** — a UTC
timestamp after each step. `rpo.sh` compares the ids the writer **reported** as written with the ids present in the
new primary. Reset between runs: `./reset.sh` (= `docker compose down -v`, `echo db-primary > config/db_host`, `up -d`).

### Run 1 ([`t3-run1-*`](evidence/))

**Expected:** RTO 6–8 s (3 × 1 s checks + promote + repoint), RPO 0 rows, 0 HTTP errors, a few `db=DOWN` pages.

```
09:18:37.730 $ docker compose kill db-primary
09:18:43.224 primary check failed (1/3)
09:18:49.261 primary check failed (2/3)
09:18:55.363 primary check failed (3/3)
09:18:56.300 fenced: db-primary stopped
09:18:57.924 promoted: db-replica in_recovery=f
09:18:59.171 repointed: config/db_host = db-replica
09:18:59.512 first db=ok page: Narxoz Shop zone=a db=ok rows=194 db_host=db-replica
watch.sh: requests=21 ok=13 http_fail=8 db_down=0
rpo.sh:   reported but missing (RPO, rows): 0
```

**Finding — different from expected:** RTO **21.8 s**, and users got **8 timeouts** instead of `db=DOWN` pages.
Each "1-second" check took ~6 s: when a container is killed, its name disappears from Docker's DNS and the lookup
of a non-existent name hangs ([`t3-run1-writer-errors.txt`](evidence/t3-run1-writer-errors.txt): `Name or service
not known` after 5 s; `getent hosts db-primary` measured **7.8 s**). `pg_isready -t 1` and psycopg's `connect_timeout`
do not cover the DNS lookup, so both the check and the shop page hung.

**Changes:** `timeout 1 pg_isready ...` in `failover.sh`; a hard 1.5 s limit on the whole DB check in `web.py`
(the page says `db=DOWN err='timeout 1.5s'` instead of hanging).

### Run 2 ([`t3-run2-*`](evidence/)) — after the fix

**Expected:** RTO ~9–10 s, 0 HTTP errors, RPO 0.

```
09:20:55.878 $ docker compose kill db-primary
09:20:58.026 primary check failed (1/3)
09:21:00.909 primary check failed (2/3)
09:21:03.629 primary check failed (3/3)
09:21:04.497 fenced: db-primary stopped
09:21:05.962 promoted: db-replica in_recovery=f
09:21:06.874 repointed: config/db_host = db-replica
09:21:07.115 first db=ok page: Narxoz Shop zone=b db=ok rows=162 db_host=db-replica
watch.sh: requests=27 ok=22 http_fail=0 db_down=5
writer:   09:20:56.680 write FAILED ... 09:21:07.586 connected to db-replica
rpo.sh:   writer reported written: 253, rows in new primary: 258, reported but missing (RPO, rows): 0
```

| run | failure | first `db=ok` | **RTO** | **RPO** (reported but missing) | what users saw (watch.sh) |
|---|---|---|---|---|---|
| 1 | 09:18:37.730 | 09:18:59.512 | **21.8 s** | **0 rows** | 8 of 21 requests **timed out** (HTTP 000), 0 `db=DOWN` |
| 2 | 09:20:55.878 | 09:21:07.115 | **11.2 s** | **0 rows** | **0** HTTP errors, 5 of 27 pages `db=DOWN` |
| 3 | 09:40:03.765 | 09:40:20.335 | **16.6 s** | **0 rows** | **0** HTTP errors, 7 of 23 pages `db=DOWN` |
| 4 (fail **back**) | 09:41:14.946 | 09:41:31.528 | **16.6 s** | **0 rows** | **0** HTTP errors, 7 of 20 pages `db=DOWN` |

**Runs 3 and 4 — the RUNBOOK tested end to end.** To make "what a human must still do" a tested procedure, both
databases now run the same `db/db-start.sh` (an empty data dir that is not the primary in `config/db_host` clones
the primary and starts as its replica), and `failover.sh` watches whatever `config/db_host` names. Run 3: fail over
to `db-replica`, then rebuild the old primary with `docker compose rm -sf db-primary && docker volume rm
lab14ha_primary-data && docker compose up -d db-primary` → `db-primary: ... db-replica is the primary -> becoming its
replica`, `streaming | async`, `pg_is_in_recovery = t` in ~15 s ([`t3-run3-rebuild.txt`](evidence/t3-run3-rebuild.txt)).
Run 4: kill `db-replica` (now the primary) → `failover.sh` promoted `db-primary` back. RTO was ~5 s longer than run 2
because `pg_promote` itself took 4.5–5 s this time (1.5 s in run 2).
(`rpo.sh` had a bug found in run 4 — `comm` needs lexical, not numeric, sort; fixed and recomputed over runs 3+4:
741 rows reported, 0 missing — [`t3-run34-rpo-fixed.txt`](evidence/t3-run34-rpo-fixed.txt). In runs 1–3 `comm`
printed no order warning, which means every row paired up, so their 0 stands.)

Measurement resolution: `watch.sh` makes ~1 request/s (curl + 0.5 s sleep on Windows); each `failover.sh` check is
~1–3 s because every `docker compose exec` costs ~0.5–1 s. The writer could not write for ~11 s (run 2), but those
writes were **rejected** (the writer saw the error), not lost — RPO counts only rows that were confirmed.

`RUNBOOK.md`: what happens automatically, how to check it worked, what a human must still do (the old primary stays
fenced and must be rebuilt as a replica of the new one — never just started), and when not to fail over.

### Explain

- **Which one can lose committed data?** Multi-AZ (AWS) is **synchronous**: a commit returns only after the standby
  has it → no committed transaction is lost (RPO 0). Our replica is **asynchronous**: the primary confirms the commit
  first and streams it a few ms later; if it dies in between, those transactions are gone. How much = the
  replication lag at that moment — ~0 at 5 rows/s (measured 0 rows twice), seconds of writes under heavy load or a
  slow network (`now() - pg_last_xact_replay_timestamp()` on the replica shows it).
- **Network blip + old primary still alive = split brain.** `failover.sh` promotes the replica and repoints the
  app, but any client still connected to (or caching) the old primary keeps writing there. Two primaries accept
  different writes with overlapping ids; when the network heals there is no automatic way to merge them.
- **Fencing.** Make sure the old primary **cannot** take writes before promoting: I stop it (`docker compose stop`,
  the equivalent of STONITH / cutting the power). Other ways: revoke its network or security group, set it read-only,
  and decide by **quorum** (checks from several places, e.g. from every web zone, or Patroni with etcd) instead of
  from one observer.
- **Why does the AWS endpoint name stay the same?** The RDS endpoint is a DNS name (CNAME); on failover RDS points it
  at the standby's IP. The app still must **reconnect**: open connections are cut, in-flight transactions fail and
  must be retried, and the app must not cache the old IP (short DNS TTL, connection-pool validation).

---

## Task 4 — The Backup Nobody Has Restored

### The backup service

`backup` (in `compose.yaml`, script `db/backup.sh`): `pg_dump -Fc` of database `app` every **120 s** into `backups/`
(git-ignored), keeps the newest **5** (`ls -1t | tail -n +6 | rm`), dumps whatever `config/db_host` points at (so it
follows a failover). First finding: the first dump **failed** — the loop started before PostgreSQL accepted
connections and then slept 2 minutes. Fix: a failed dump is retried after 10 s.

```
09:23:34 backup app-20261127T092334Z.dump from db-primary: 7486 bytes, 1 table(s)
09:25:34 backup app-20261127T092534Z.dump from db-primary: 14269 bytes, 1 table(s)
...
09:31:35 backup app-20261127T093135Z.dump from db-primary: 34667 bytes, 1 table(s)
09:33:36 backup app-20261127T093335Z.dump from db-primary: 36598 bytes, 1 table(s)
09:33:36 pruned app-20261127T092334Z.dump
```

### Choice: rename, not DROP

To "repoint" the app to the restored data I **restore into a new database `app_restored` and swap the names**
(`app` → `app_broken_HHMMSS`, `app_restored` → `app`) instead of `DROP DATABASE app` + restore into `app`:
- the app sees either the old or the restored database, never an empty or half-restored one (the rename is only a
  catalog change, < 1 s; the restore runs while users still see the broken data);
- the broken database is **kept** — evidence for the post-mortem, and the rows written **after** the `DELETE` (they
  exist only there) can be copied back (`MERGE=1` in `restore.sh`). With `DROP` they're gone.
- the price: the old connections must be cut (`ALLOW_CONNECTIONS false` + `pg_terminate_backend`) — 1 `db=DOWN` page —
  and twice the disk for a while. The restored sequence is moved past the broken one, so no id is ever handed out twice.

### The drill (run 1) — [`t4-01`](evidence/t4-01-delete.txt) … [`t4-05`](evidence/t4-05-writer-during-restore.txt)

The writer wrote from **09:22:10** (5 rows/s, > 10 minutes). **Expected:** lose the rows since the last dump (≤ 2 min),
users see the data again within 1–2 minutes after the restore starts.

```
rows before: 3030, max id: 3030
DELETE 3030
DELETE committed at 09:32:40.247 UTC
--- restore starts 09:32:52            (12 s "to notice")
09:32:53.255 restore backups/app-20261127T093135Z.dump into app_restored on db-primary
09:32:56.072 app_restored: 2720 rows, max id 2720
09:32:59.575 app_restored: notes_id_seq -> 4115 (broken db was at 3115)
09:33:02.129 swapped: app -> app_broken_093259, app_restored -> app (users see the data again)
psql: error: ... database "app_broken_093259" is not currently accepting connections
```

What the users saw (`watch.sh`, [`t4-02`](evidence/t4-02-watch.txt)): `rows=3027` → **`rows=11`** at 09:32:42 (the
shop looks empty, only the writer's new orders) → **`rows=2731` at 09:33:03.845** — 1 `db=DOWN` page during the swap.

Second finding: the merge step failed — a renamed database **keeps** `ALLOW_CONNECTIONS false`. Finished by hand
([`t4-04`](evidence/t4-04-merge.txt)), then fixed in `restore.sh` (re-allow connections after the rename):

```
rows in app_broken_093259 (written after the DELETE): 98, ids 3031..3128, 09:32:40..09:33:00
$ psql -d app_broken_093259 -c 'COPY notes TO STDOUT' | psql -d app -c 'COPY notes FROM STDIN'
missing ids: 2721..3030 = 310 rows
```

### The drill (run 2) — with the fixed `restore.sh`, fully automatic — [`t4-11`](evidence/t4-11-delete-run2.txt) … [`t4-13`](evidence/t4-13-restore-run2.txt)

```
rows before: 3466, max id: 4763
DELETE committed at 09:36:28.940 UTC
09:36:29.612 restore backups/app-20261127T093335Z.dump into app_restored on db-primary
09:36:32.209 app_restored: 2884 rows, max id 4279
09:36:35.439 app_restored: notes_id_seq -> 5787 (broken db was at 4787)
09:36:38.845 swapped: app -> app_broken_093635, app_restored -> app (users see the data again)
09:36:41.117 merged back 35 row(s) written after the DELETE (from app_broken_093635)
09:36:41.235 app now: 2937 rows, max id 5805
duplicate ids: 0
```

Third finding ([`t4-14`](evidence/t4-14-backup-delay.txt)): the dump due at 09:35:35 came at **09:36:49**. The writer log
has a **73 s gap** (09:34:56 → 09:36:09) — the whole Docker VM was frozen (the laptop paused it). So the newest dump at
09:36:28 was 2 min 53 s old, not ≤ 2 min: the backup interval is a **minimum** RPO, not a promise.

### Results

| | run 1 | run 2 |
|---|---|---|
| restore point (newest dump) | 09:31:35 (`app-20261127T093135Z.dump`) | 09:33:35 (`app-20261127T093335Z.dump`) |
| `DELETE` committed | 09:32:40.247 | 09:36:28.940 |
| rows before the `DELETE` | **3030** | **3466** |
| rows after the restore (from the dump) | **2720** | **2884** |
| rows written after the `DELETE`, merged back | 98 (by hand, +1.7 min) | 35 (automatic) |
| **rows lost** (between the dump and the `DELETE`) | **310** (ids 2721–3030, 65 s of orders) | **582** (2 min 53 s incl. the 73 s freeze) |
| `DELETE` → users see the data again | **23.6 s = 0.4 min** (12 s noticing + 8.9 s `restore.sh` + swap) | **8.9 s = 0.15 min** (restore started at once) |
| what users saw | empty shop for 23 s, 1 `db=DOWN` page | empty shop for 9 s, 1 `db=DOWN` page |

Clean-up ([`t4-20`](evidence/t4-20-cleanup.txt)): after checking the merged rows, `DROP DATABASE app_broken_093259`,
`app_broken_093635`; the replica followed (physical replication). (AWS: deleting `<prefix>-db-restored` and
`terraform apply` shows a change because `/<prefix>/db/host` was changed **outside** Terraform — drift; the apply
puts the original endpoint back.)

### Explain

- **Why didn't Multi-AZ (or our replica) protect us?** They copy every **committed** change in milliseconds — the
  `DELETE` too. Replication protects against losing a machine, not against a wrong statement. Only a copy **from the
  past** (backup / PITR) helps.
- **What decides the RPO?** With **PITR** (AWS): the restore can go to any second inside the retention window, so the
  RPO is how well we know *when* the mistake happened (restore to 1 minute before it → we lose that minute, plus what
  was written after the mistake unless we merge it back like here); the restorable time is a few minutes behind "now"
  (transaction logs are uploaded about every 5 minutes). With **dumps every 2 minutes**: the age of the newest
  **successful** dump at the moment of the mistake — up to 2 minutes, more if a dump failed or was late (measured:
  65 s and 173 s).
- **Which step took the longest, and how to make it shorter?** In `restore.sh` every step took ~2.5–3.5 s (the
  `pg_restore` itself 2.8 s; most of the rest is `docker compose exec` overhead) — 9–12 s in total. The longest real
  step is **noticing** (12 s here only because I knew; in life minutes to hours) and deciding. Shorter: an alert on a
  sudden drop of the row count / of orders per minute, a tested script instead of commands in someone's history
  (done), and on AWS a PITR restore that takes 10–20 minutes to create the instance → restore only the damaged table
  from it instead of repointing the whole fleet.
- **`backup_retention_days` (7 / 14 / 30).** How far back you can go. A mistake found after 10 days can't be fixed
  with 7 days. Here `KEEP=5` × 2 min = **10 minutes of history** — a mistake noticed after 10 minutes is permanent.
  Cost on RDS: backup storage up to the size of the database (20 GB) is free, beyond it $0.095/GB-month; for a small,
  slowly changing shop DB 7–14 days usually stays (nearly) free, 30 days ≈ a few dollars a month.

---

## Task 5 — The Bill and the Review

The full answer for the head of IT is [`REVIEW.md`](REVIEW.md): the architecture diagram as it is now, the game-day
table (every drill of Tasks 1–4, expected vs measured), `audit.sh` before/after, the cost, five ADRs and the accepted
risks. Here: the bill analysis and the explain answers.

### The bill, line by line (us-east-1 list prices; they reproduce every line of the $212.97 bill)

| # | line | cost | decision | new cost | reason |
|---|---|---:|---|---:|---|
| 1 | EC2 t3.micro "shop-web" 730 h | 7.59 | **replace** by an ASG of 3 × t3.micro, one per AZ | 22.78 | Task 2: any 2 carry the peak |
| 2 | EBS gp2 8 GB | 0.80 | **replace** by gp3 8 GB × 3 | 1.92 | gp3 $0.08 vs gp2 $0.10 per GB |
| 3 | EBS gp2 100 GB "old-db-disk", **unattached** | 10.00 | **delete** (if unsure: snapshot → archive tier, $1.25) | 0.00 | billed although attached to nothing |
| 4 | public IPv4: shop-web + **unattached** EIP, 1,460 h | 7.30 | **delete** the EIP; 3 web IPs + 3 ALB IPs | 21.90 | $0.005/h for every IPv4, attached or not |
| 5 | NAT gateway "nat-test" (empty subnet) 730 h + 20 GB | 33.75 | **delete** | 0.00 | nothing uses it |
| 6 | RDS db.m5.large "loadtest-db" 730 h | 129.94 | **delete** (final snapshot) | 0.00 | the load test is over |
| 7 | RDS db.t3.micro "shop-db" + 20 GB | 15.44 | **resize** to Multi-AZ | 30.88 | Task 3: instance $26.28 + storage $4.60 |
| 8 | RDS backup storage 30 GB beyond free | 2.85 | **drops** to 0 after line 6 | 0.00 | free up to the DB size (20 GB) |
| 9 | CloudWatch Logs 10 GB in, 10 GB stored | 5.30 | **keep**, retention 30 days | 5.15 | ingestion $5.00 stays; storage stops growing |
| + | ALB 730 h + ~0.5 LCU | — | **add** (replaces `lb`) | 19.35 | $16.43 + ~$2.92 |
| + | 3 CloudWatch alarms; SSM SecureString parameters | — | **add** | 0.30 | standard parameters are free |
| | **total** | **212.97** | | **≈ 102.28** | **−$110.69 (−52 %)** |

**Hidden costs from the lecture:** line 3 (an unattached volume), line 4 (an idle Elastic IP — and, since 2024, every
public IPv4), line 5 (a NAT gateway billed per hour even with no traffic), line 6 (a forgotten load-test database),
line 8 (backups of that database). Together (counting only the idle half of line 4) **$180.19 = 85 %** of the bill was things nobody used.

**"This Compose region, built on AWS"** — which service replaces each container: `lb` → ALB; `web-a/b/c` → ASG of EC2
t3.micro, one per AZ; `writer` → part of the app on the same instances; `db-primary` + `db-replica` → RDS PostgreSQL
Multi-AZ (the standby is included in the price; an async read replica would cost the same and behave like ours);
`failover.sh` → RDS's managed failover; `backup` → RDS automated backups + PITR; `secrets/*.txt` → SSM Parameter Store
SecureString; `config/db_host` → the RDS endpoint (a DNS name that follows the failover); `watch.sh` → a Route 53
health check (~$0.50/month); container logs → CloudWatch Logs.

(AWS-only requirements — `resourcegroupstaggingapi`, `schedule.tf`, a Pricing Calculator link — don't apply to the
Local variant. For the record: the night/weekend schedule saves 108 of 168 h = 64 % of instance-hours of a **dev**
fleet; the shop itself must run 24/7.)

### Explain

- **More available and more expensive at the same time:** the third zone (+1 instance, +IPv4: ≈ +$11.88/month vs
  2 × 1, plus the ALB's IPv4 in the third AZ), Multi-AZ (+$15.44/month), the ALB instead of one instance answering
  directly. Locally: `web-c`, the replica, the backup service — each one more thing that runs all the time.
- **Cheaper and safer at the same time:** deleting what nobody used — `loadtest-db` (a second database full of data
  nobody watches), the NAT gateway, the old disk (an unencrypted copy of old data?), the idle Elastic IP: less money
  **and** less attack surface. Removing the debug access, rotating the passwords, non-root containers and IMDSv2 cost
  **$0**.
- **Budget cut to $40/month — what goes first:** the ALB + 3-zone fleet (≈ $66 with all their IPv4 and disks) → one t3.micro in an ASG of
  1 (self-healing in minutes, not seconds: $7.59 + $3.65 IPv4 + $0.64), and Multi-AZ → single-AZ (failover becomes a
  PITR restore, RTO tens of minutes: $15.44). With logs at retention 7 days ≈ $2: **≈ $29/month**. What I would
  **never** give up: automated backups with PITR **and** a tested restore (Task 4 — the only thing that saves us from
  a bad `DELETE`), the security fixes of Task 1 (they're free), and cost alarms/tags so the next `loadtest-db` is
  noticed in a day, not a month.

---

## Problems I ran into

| problem | cause | solution |
|---|---|---|
| `password authentication failed` on the very first start | `openssl` in Git Bash on Windows ends the output with `\r\n`; the init script put the `\r` into the password | `setup.sh` strips `\r`, scripts read secrets with `tr -d '\r\n'` |
| a password check "passed" with the leaked password | inside the DB container `localhost` is `trust` | test over the compose network from another container |
| `audit.sh` FAIL on my own fix | the variable `REREAD_PASSWORD=1` matched `PASSWORD=` | renamed to `REREAD_SECRET` |
| failover run 1: RTO 21.8 s, pages hung | DNS lookup of a killed container takes 5–8 s; timeouts didn't cover it | `timeout 1` on the check, a hard limit on the page's DB check |
| the first backup failed | the backup loop started before PostgreSQL accepted connections and then slept 2 min | retry a failed backup after 10 s |
| the writer broke after a rotation (delayed) | it read the password once at start-up | re-read the file on every reconnect |
| restore: the merge step failed | a renamed database keeps `ALLOW_CONNECTIONS false` | `restore.sh` re-allows connections after the rename |
| a 2-minute dump came 73 s late | the Docker VM was frozen for 73 s (gap in the writer log) | documented: the interval is a minimum RPO; alert on the age of the last backup |
| `rpo.sh` printed wrong "missing ids" in run 4 | `comm` needs lexical order, I sorted with `sort -n` | `sort` for `comm`, recomputed: 0 missing |
| "rebuild the old primary" was an untested command in the RUNBOOK | two different start scripts for primary and replica | one `db/db-start.sh` for both (role from `config/db_host`); tested in runs 3–4 |

## Secrets check before pushing

- `git status --short --ignored` → `!! secrets/` (and `backups/`) — ignored; `git ls-files secrets .env` → nothing.
- The throwaway repository with the committed passwords was deleted (`rm -rf .git`) and never pushed; all three
  passwords it contained were rotated, and the old values are rejected by the database (Task 1).
- The `evidence/` files contain only the first 6 characters of the **old, rotated** app password, nothing current.

---

## Screenshots (one-line caption each)

Images of the captured command outputs in `evidence/`; the caption is the bold line on top of each image, the source file is in the window title.

![Task 1 — the "previous engineer's" changes applied: .env, secrets committed to git, override started](screenshots/t1-00-legacy-applied.png)

![Task 1 — audit.sh BEFORE the fix: 7 FAIL, exit code 1](screenshots/t1-01-audit-before.png)

![Task 1 — every audit finding proved with a command (F1–F6)](screenshots/t1-02-findings.png)

![Task 1 — what users saw while the debug access was removed: 3 bad of 41 in ~4 s](screenshots/t1-03-watch-recreate.png)

![Task 1 — app password rotation: ALTER ROLE + rewrite the same file, no restart](screenshots/t1-04-rotation.png)

![Task 1 — watch.sh during the rotation: 0 of 30 requests failed](screenshots/t1-05-watch-rotation.png)

![Task 1 — finding: the writer cached the old password and fails after a reconnect](screenshots/t1-06-writer-old-password.png)

![Task 1 — writer fixed; postgres + replicator rotated; leaked passwords rejected](screenshots/t1-07-rotate-all.png)

![Task 1 — audit.sh AFTER the fix: all PASS, exit code 0](screenshots/t1-08-audit-after.png)

![Task 2 — web-c added: round robin over zones a, b, c](screenshots/t2-01-web-c.png)

![Task 2 — zone drill: kill web-a, then web-b; HAProxy marks them DOWN](screenshots/t2-02-zone-drill-actions.png)

![Task 2 — watch.sh during the zone drill: 0 of 43 failed, zone c serves alone](screenshots/t2-03-zone-drill-watch.png)

![Task 2 — the load balancer has no copy: 100 % errors while it is down](screenshots/t2-04-lb-killed.png)

![Task 3 — failover run 1: RTO 21.8 s, RPO 0, 8 timeouts (DNS finding)](screenshots/t3-01-run1.png)

![Task 3 — failover run 2 (after the fix): RTO 11.2 s, RPO 0, 0 HTTP errors](screenshots/t3-02-run2.png)

![Task 3 — failover run 3: RTO 16.6 s, RPO 0](screenshots/t3-03-run3.png)

![Task 3 — RUNBOOK tested: the old primary rebuilt as a replica of the new one](screenshots/t3-04-rebuild.png)

![Task 3 — failover run 4 (fail back): RTO 16.6 s, RPO 0](screenshots/t3-05-run4.png)

![Task 4 — backup service: a dump every 2 min, keep 5; the 73 s freeze](screenshots/t4-01-backups.png)

![Task 4 — run 1: DELETE, restore newest dump, rename-swap, merge; 310 rows lost](screenshots/t4-02-run1-restore.png)

![Task 4 — run 1, what users saw: rows 3027 → 11 → 2731 (data back after 23.6 s)](screenshots/t4-03-run1-users.png)

![Task 4 — run 2, fully automatic restore.sh: data back in 8.9 s, 0 duplicates](screenshots/t4-04-run2-restore.png)

![Task 4 — clean-up of the broken databases; the replica follows](screenshots/t4-05-cleanup.png)

![Final state — audit.sh all PASS, no published DB port, secrets ignored by git](screenshots/t5-01-audit-final.png)

