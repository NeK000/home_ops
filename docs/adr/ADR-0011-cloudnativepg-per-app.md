# ADR-0011 — CloudNativePG, one cluster per application

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-20)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/infrastructure/cloudnative-pg/`, `kubernetes/apps/*/cluster-postgres.yaml`, `docs/storage-and-backups.md`

## Context

Five apps want SQL: Nextcloud, Paperless, TeslaMate, Mealie and Buzz. The alternatives were an in-cluster
Postgres `Deployment` with a PVC (no operator, no failover, no managed upgrades, hand-rolled credentials) or a
shared database server (one credential compromise reaches every app). The apps are all small — one instance each
is plenty of throughput — but their data is the part of the estate that cannot be re-downloaded.

## Decision

**CloudNativePG operator 0.30.0, one single-instance `Cluster` per application, in the application's own
namespace**, on Longhorn storage, bootstrapped from a Doppler-sourced secret.

How it is wired:

- The operator is installed once (`kubernetes/infrastructure/cloudnative-pg/`, `OCIRepository` + `HelmRelease`,
  namespace `cnpg-system`) and creates its own `-rw`, `-ro` and `-r` services per cluster, which is what the apps
  actually connect to (`<app>-postgres-rw`).
- **Each app owns `cluster-postgres.yaml`** with the same shape: `instances: 1`, `imageName:
  ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie` (pinned per cluster, bumped by Renovate),
  `enableSuperuserAccess: false`, `storage.size: 10Gi` on `longhorn`, requests 100m/256Mi with a 1 GiB memory
  limit, and `affinity.enablePodAntiAffinity: false` because a single node has nothing to be anti-affine to.
- **Credentials are declared, not generated**: `bootstrap.initdb.secret` points at the app's `<app>-postgres-app`
  Secret, which is produced by an ExternalSecret (`kubernetes.io/basic-auth`) from Doppler. The same Secret feeds
  the app's connection settings, so CNPG can bootstrap an existing password rather than inventing one the app
  cannot read.
- **No Barman object store and no `pg_dump`.** Database durability today is "a crash-consistent filesystem inside a
  Longhorn volume backup" (ADR-0010). A logical-backup shape is sketched in `docs/storage-and-backups.md`:
  a `ScheduledBackup` per cluster against the same rclone gateway plus a `PrometheusRule` on
  `cnpg_collector_last_failed_backup_timestamp`.
- **SQLite is used where the app has no Postgres driver left** — Actual, Karakeep, Vikunja, Open WebUI, Gatus,
  LibreSpeed — each on a Longhorn PVC with `strategy: Recreate` and no database operator at all.

## Alternatives considered

| Option | Why not |
| --- | --- |
| One shared Postgres cluster for every app | Cheapest in memory and one place to patch, but one credential and one `DROP DATABASE` reach everything; a restore of one app's database becomes a restore of all. |
| A hand-written Postgres `Deployment` + PVC per app | What CNPG replaces: no automated bootstrap, no credential handling, no failover path, no managed minor-version upgrades, and nobody remembers how it was set up in a year. |
| Postgres on the NAS or Unraid, outside the cluster | The database becomes a dependency of the cluster rather than part of it: no GitOps, no backup integration, and a network hop for every query. |
| Managed Postgres (Neon, Supabase) | WAN dependency for the family's documents; violates the LAN-only rule in spirit. |
| SQLite everywhere | Simplest possible durability story and one fewer operator — but Nextcloud and Paperless are Postgres-first, and migrating them to SQLite would be fighting upstream. |

## Consequences

- Good: a standard, documented database shape with credentials that never appear in Git; each app's database can
  be dropped, restored or reset without touching another; the operator handles initdb, failover scaffolding and
  Postgres minor upgrades; `-rw`/`-ro` services come for free.
- Bad / cost: `instances: 1` is a `Deployment` with extra steps, availability-wise — no failover, and on one node
  no second instance to fail over to (ADR-0002). Five clusters cost 50 GiB of the 500 GB data disk and five
  Postgres pods. **There is no logical backup**: a restored PVC may need WAL replay and can come back
  inconsistent, and there is no per-table recovery or point-in-time recovery. The operator and its CRDs are one
  more platform component to upgrade carefully, and a CRD-changing bump can strand running clusters.
- Reversible? Yes: `pg_dump`/`pg_restore` into anything, since these are ordinary Postgres clusters.
- Blast radius: one app's data per mistake, plus the shared operator — a bad CNPG upgrade can affect every cluster
  at once, which is why it is on Renovate's slow track (ADR-0013).
