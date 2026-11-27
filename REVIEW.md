# Narxoz Shop — availability, security and cost review

**For:** the head of IT · **Author:** Сапашев Артур (Sapashev Artur) · **Date:** 2026-11-27 (all times UTC)
**Variant:** Local (Docker Compose "region"), with the AWS estimate "on paper" for the same design.

**In one paragraph.** The shop now survives the loss of any one web zone with **zero failed requests** (measured),
a dead database primary is replaced **automatically in 11–17 s with no lost rows** (measured four times, in both
directions), a deleted table comes back from backups in **9–24 s**, losing the orders since the last 2-minute dump
(310 and 582 rows measured), and the security
audit went from **7 FAIL to 11 PASS** with every leaked password rotated. Built on AWS, the same shop would cost
about **$102/month instead of $212.97** — the three biggest savings are forgotten resources, not the shop itself.

---

## 1. The architecture as it is now

```
                         users
                           │  :8080
                    ┌──────▼──────┐
                    │  lb HAProxy │  health check /healthz every 1 s, retries 3 + redispatch
                    └──┬───┬───┬──┘   ◄── NO COPY (accepted risk, see §6)
            ┌──────────┘   │   └──────────┐
      ┌─────▼────┐   ┌─────▼────┐   ┌─────▼────┐
      │ web-a    │   │ web-b    │   │ web-c    │   3 zones × 1; any 2 carry the peak
      │ zone a   │   │ zone b   │   │ zone c   │   non-root (uid 10001), no secrets in env
      └─────┬────┘   └─────┬────┘   └─────┬────┘   read config/db_host + password file per request
            └──────────────┼──────────────┘
         writer ───────────┤  (orders; re-reads the password on reconnect)
                           ▼
   config/db_host ──► ┌────────────┐  async streaming  ┌────────────┐
                      │ db-primary │ ───────────────► │ db-replica │  ◄── failover.sh: 3 failed checks
                      │ PostgreSQL │                  │ hot standby│      → fence, promote, repoint
                      └─────┬──────┘                  └────────────┘
                            │ pg_dump -Fc every 2 min, keep 5
                      ┌─────▼──────┐
                      │ backup     │ → backups/  (restore.sh: new DB, rename-swap, merge)
                      └────────────┘
   secrets/*.txt (files, git-ignored, rotated)  ·  no port of any database is published
```

## 2. Game-day table — every drill, expected vs measured

| # | drill | expected | measured | verdict |
|---|---|---|---|---|
| T1 | recreate db-primary + web-b to remove the debug access | a few seconds of errors | 3 bad answers of 41 (1 `db=DOWN`, 2 timeouts) in **~4 s** | as expected |
| T1 | rotate the `app` password (ALTER ROLE + rewrite the file in place) | 0 failed requests | **0 of 30** failed; no container restarted | as expected |
| T1 | drop the writer's connection after a rotation | writer reconnects | writer **failed forever** (password read once) → fixed, re-test: reconnect in **1.0 s** | **finding, fixed** |
| T2 | kill zone a, then zone b (3 zones) | 0 failed requests | **0 of 43** failed; 2 requests ~1 s slower (connect timeout + retry) | as expected |
| T2 | kill the load balancer | 100 % failed | **3 of 11** failed = everything during the **~6 s** it was down | as expected (SPOF) |
| T3 | kill the primary, run 1 | RTO 6–8 s, RPO 0, 0 HTTP errors | RTO **21.8 s**, RPO **0**, **8 of 21** requests timed out | **finding**: DNS lookup of a dead container = 5–8 s |
| T3 | kill the primary, run 2 (after the fix) | RTO ~9–10 s, 0 HTTP errors | RTO **11.2 s**, RPO **0**, **0** HTTP errors, 5 honest `db=DOWN` pages | as expected |
| T3 | run 3: fail over, then **rebuild** the old primary as a replica (RUNBOOK) | RTO ~11 s; rebuild works | RTO **16.6 s**, RPO **0**, 0 HTTP errors; rebuilt and `streaming` in ~15 s | promote took 4.5 s (1.5 s in run 2) |
| T3 | run 4: fail **back** | same | RTO **16.6 s**, RPO **0**, 0 HTTP errors, 7 `db=DOWN` pages | as expected |
| T4 | `DELETE FROM notes;` → restore newest dump, run 1 | lose ≤ 2 min of rows, back in < 2 min | lost **310** rows (65 s); data back in **23.6 s** (12 s to notice); merge step **failed** → fixed | **finding**, fixed |
| T4 | run 2, fully automatic `restore.sh` | same | lost **582** rows (dump was **73 s late**: Docker VM froze); data back in **8.9 s**, 35 later rows merged, 0 duplicates | **finding**: interval ≠ guaranteed RPO |

## 3. Security audit (`audit.sh`) — before and after

Before (exit 1):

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

After (exit 0): all **11 PASS**. The passwords that had leaked (git, `.env`, container env) were rotated — `app`,
`postgres` and `replicator` — and the old values were tested and **rejected** by the database.

## 4. Cost

Last month: **$212.97**. Next month, the same shop built on AWS with today's design (3 AZs × 1 web, RDS Multi-AZ):
**≈ $102/month** (us-east-1 list prices — the same prices that reproduce the bill line by line).

| # | line | last month | decision | next month | why |
|---|---|---:|---|---:|---|
| 1 | EC2 t3.micro "shop-web" | 7.59 | **replace** → ASG, 3 × t3.micro in 3 AZs | 22.78 | static stability (Task 2) |
| 2 | EBS gp2 8 GB | 0.80 | **replace** → gp3 8 GB × 3 | 1.92 | gp3 is 20 % cheaper per GB |
| 3 | EBS 100 GB "old-db-disk", unattached | 10.00 | **delete** (snapshot to archive first if unsure: $1.25) | 0.00 | attached to nothing |
| 4 | Public IPv4: shop-web + unattached EIP | 7.30 | **delete** the EIP; 3 web IPs + 3 ALB IPs | 21.90 | $3.65 per IPv4, used or not |
| 5 | NAT gateway "nat-test", empty subnet | 33.75 | **delete** | 0.00 | nothing behind it |
| 6 | RDS db.m5.large "loadtest-db" | 129.94 | **delete** (final snapshot) | 0.00 | a load test that ended |
| 7 | RDS db.t3.micro "shop-db" + 20 GB | 15.44 | **resize** → Multi-AZ | 30.88 | automatic failover (Task 3) |
| 8 | RDS backup storage beyond free | 2.85 | **drops to 0** | 0.00 | free = DB size; the extra was loadtest-db |
| 9 | CloudWatch Logs 10 GB in / 10 GB stored | 5.30 | **keep**, retention 30 days | 5.15 | logs are needed; storage stops growing |
| + | **new:** ALB (+ ~0.5 LCU) | — | add | 19.35 | replaces `lb`, has a node in every AZ |
| + | **new:** 3 CloudWatch alarms, SSM SecureString | — | add | 0.30 | standard parameters are free |
| | **Total** | **212.97** | | **≈ 102.28** | **−52 %** |

**Three biggest savings:** loadtest-db **$129.94**, nat-test **$33.75**, old-db-disk **$10.00** — all three were
"hidden costs": resources nobody uses that keep billing every hour (plus the unattached Elastic IP, $3.65).

**What replaces each container on AWS:** `lb` → ALB · `web-a/b/c` → ASG of EC2 (one per AZ) · `writer` → part of
the app on the same instances · `db-primary` + `db-replica` → RDS PostgreSQL Multi-AZ (one price includes the
standby) · `failover.sh` → RDS's own failover · `backup` → RDS automated backups + PITR · `secrets/*.txt` → SSM
Parameter Store SecureString · `config/db_host` → the RDS endpoint (DNS name that follows the failover) or an SSM
parameter · `watch.sh` → a Route 53 health check ($0.50/month) · logs → CloudWatch Logs.

## 5. Architecture decisions (ADRs)

### ADR-1 — 3 zones × 1 web server instead of 2 × 2
- **Decision:** one web server in each of three zones.
- **Alternatives:** 2 zones × 1 (cheapest, 50 % left after a zone loss — the registration-week incident);
  2 zones × 2 (survives, 4 servers); auto scaling "when needed".
- **Trade-off:** 3 × 1 keeps 2 of 3 = the peak after losing any zone, with **one server less** than 2 × 2. It needs
  a third zone and the load balancer must be in it too. Relying on scaling during an outage fails exactly when every
  other customer is launching in the same remaining zones.
- **Cost:** +1 instance vs 2 × 1 ≈ **+$11.88/month** (t3.micro $7.59 + IPv4 $3.65 + gp3 $0.64); **−$11.88** vs 2 × 2.

### ADR-2 — Multi-AZ (synchronous) instead of an async replica + our script
- **Decision:** on AWS, RDS Multi-AZ. Locally we have the async replica + `failover.sh`.
- **Alternatives:** single-AZ + restore from backup (RTO = tens of minutes); async read replica + manual or scripted
  promotion (our local setup).
- **Trade-off:** Multi-AZ commits on both copies → RPO 0 by design, failover in 1–2 minutes, the endpoint name stays
  the same, and fencing is AWS's problem. Our async replica measured RPO 0 too, but only because the load was tiny;
  it can lose the last transactions under load, and the script, the fencing and the rebuild are ours to maintain.
- **Cost:** shop-db $15.44 → **$30.88/month** (+$15.44).

### ADR-3 — Logical dumps every 2 minutes (local) vs PITR (AWS)
- **Decision:** locally `pg_dump -Fc` every 2 min, keep 5 (10 minutes of history); on AWS automated backups with PITR.
- **Alternatives:** dumps once a day (RPO up to 24 h); WAL archiving + base backups (PITR on our own: pgBackRest).
- **Trade-off:** a dump is simple and portable but the RPO is the interval (≤ 2 min) and keeping only 5 means a
  mistake noticed after 10 minutes **can't be undone**. PITR restores to any second inside the retention window,
  but a restore creates a new instance (10–20 min). A replica or Multi-AZ never protects against `DELETE` — it copies it.
- **Cost:** local disk only; RDS backups are free up to the DB size (20 GB), then $0.095/GB-month.

### ADR-4 — No NAT gateway; web servers in public subnets behind locked security groups
- **Decision:** delete "nat-test"; web instances get a public IPv4 for outbound updates, inbound only from the ALB.
- **Alternatives:** private subnets + one NAT per AZ ($32.85 each + $0.045/GB) or VPC endpoints for SSM/S3.
- **Trade-off:** NAT per AZ for 3 AZs ≈ $99/month — more than the whole shop. Public IPv4 is $3.65 each; the risk is
  controlled by the security group (no 22, no 0.0.0.0/0 except the ALB on 80) and IMDSv2.
- **Cost:** −$33.75 now, avoids ~$99 for a "correct" 3-AZ NAT design.

### ADR-5 — Scheduling dev/test environments at night (not production)
- **Decision:** dev/test fleets scale to 0 at 20:00 and on weekends; production (the shop) runs 24/7.
- **Trade-off:** 12 h × 5 days + 48 h = **108 of 168 hours off = 64 %** of instance-hours saved for dev; the price is
  waiting a few minutes in the morning. On production it would contradict everything above.

## 6. Risks we accept (from the SPOF table)

| risk | why we accept it | what would remove it |
|---|---|---|
| `lb` (HAProxy) has no copy — ~6 s of 100 % errors when it restarted | locally it's one container on one laptop; on AWS the ALB is already multi-AZ | 2 HAProxy + keepalived VIP, or a managed LB |
| the laptop / Docker host is the whole "region" | it's a lab | a cloud region |
| `failover.sh` is a single script on one host; if it dies, failover is manual (RUNBOOK) | small team, RUNBOOK + drill | Patroni / pg_auto_failover with a quorum, or RDS Multi-AZ |
| async replication can lose the last transactions | measured RPO 0 at our load | synchronous replication or Multi-AZ |
| backups live on the same disk, only 10 minutes of history | lab; size | copy dumps off-host (S3 + versioning), keep days, test restores monthly |
| the region itself | a region outage is rare; a second region doubles the cost | cross-region read replica + DNS failover |
