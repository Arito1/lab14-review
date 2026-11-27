# RUNBOOK — the database primary is down

**Applies to:** lab14ha (Docker Compose "region"): `db-primary` → async streaming replica `db-replica`.
**Nobody needs to "call Aidar".** Everything below is in this repository.

## 1. What happens automatically (`failover.sh` running)

`failover.sh` checks the primary named in `config/db_host` once per ~1–3 s from inside the standby
(`pg_isready`, hard-limited by `timeout 1`).
After **3 failed checks in a row** it does, printing a UTC timestamp after each step:

| step | command | measured time (run 2) |
|---|---|---|
| fence the old primary | `docker compose stop -t 0 <primary>` | +0.9 s |
| promote the standby | `SELECT pg_promote(wait => true)` | +1.5 s (up to 5 s in runs 3–4) |
| repoint the app | `echo <standby> > config/db_host` | +0.9 s |
| verify | first `db=ok` page through the load balancer | +0.2 s |

The web zones, the writer and the backup read `config/db_host` on every connection, so **nothing is restarted**.
Measured: RTO **11–17 s**, RPO **0 rows**, **0** HTTP errors, 5–7 `db=DOWN` pages (REPORT.md, Task 3, runs 2–4).

Start it (keep it running in a terminal or as a service):

```bash
./failover.sh            # FENCE=0 ./failover.sh only if you have another way to fence
```

## 2. How to check that the failover worked

```bash
cat config/db_host                                                   # -> the new primary, e.g. db-replica
docker compose exec "$(cat config/db_host)" psql -U postgres -Atc "select pg_is_in_recovery()"   # -> f
DURATION=10 ./watch.sh http://localhost:8080/                       # db=ok ... db_host=db-replica
docker compose logs --since 2m writer | grep -E 'FAILED|connected'   # "connected to db-replica"
./rpo.sh 10m                                                         # "reported but missing (RPO, rows): 0"
```

If `failover.sh` is **not** running: do the same four steps by hand, in this order — fence, promote, repoint, verify.

## 3. What a human must still do (after the incident, not during it)

The region now runs **without a replica**: one more failure = data loss. Within the working day:

1. **Do not start the old primary as it is.** Its data may contain writes the new primary never got, and on start it
   believes it is a primary (split brain). It stays stopped (fenced).
2. Rebuild it as a replica of the new primary: throw its data away and start it again. Both database containers run
   `db/db-start.sh`: an **empty** data directory whose name is **not** in `config/db_host` clones the primary with
   `pg_basebackup -R` and starts as its hot standby. (Example: the old primary was `db-primary`.)

   ```bash
   docker compose rm -sf db-primary
   docker volume rm lab14ha_primary-data
   docker compose up -d db-primary
   docker compose logs db-primary | grep db-primary:      # "... db-replica is the primary -> becoming its replica"
   docker compose exec db-replica psql -U postgres -c "select application_name,state,sync_state from pg_stat_replication"
   docker compose exec db-primary psql -U postgres -Atc "select pg_is_in_recovery()"     # t
   ```

   Tested on 2026-11-27 (runs 3 and 4 in REPORT.md): rebuilt in ~15 s, `streaming | async`.
3. Nothing to change in `failover.sh`: it watches whatever `config/db_host` names and promotes the other one, so the
   region is protected again as soon as step 2 shows `streaming`. Restart `./failover.sh`.
4. Write the incident row: failure time, first `db=ok`, rows reported vs present (`./rpo.sh`).

## 4. When **not** to fail over

- The primary is up but slow → that's a performance incident, not a failover.
- Only one web zone shows `db=DOWN` → network problem of that zone; failover would not help.
- `docker compose ps db-primary` shows it running and `pg_isready` from **another** container succeeds → network blip.
  Fencing is what makes a false positive safe: the old primary is stopped, so it can't keep accepting writes.

## 5. Known limits

- Replication is **asynchronous**: under heavy write load, the last transactions committed on the primary but not yet
  streamed are lost on promotion (RPO > 0). Check lag: `select now() - pg_last_xact_replay_timestamp()` on the replica.
- `failover.sh` itself and HAProxy (`lb`) have **no copy** in this region (see the SPOF table in REVIEW.md).
