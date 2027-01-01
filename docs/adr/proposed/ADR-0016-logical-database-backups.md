# ADR-0016 — Logical, restorable backups for every Postgres cluster

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Nikolay (request), Ada (proposal)
- Task: (to be written when the ADR is agreed)
- Network: none — no hostname, no certificate, no DNS change; in-cluster only, `http://rclone-s3.backup.svc.cluster.local:8080`
- Evidence: `kubernetes/apps/*/cluster-postgres.yaml`, `kubernetes/infrastructure/cloudnative-pg/`, `kubectl get clusters.postgresql.cnpg.io -A`

## Context

Five CloudNativePG clusters are running — `nextcloud-postgres`, `paperless-postgres`,
`teslamate-postgres`, `buzz-postgres`, `mealie-postgres` — and none of them has a backup:

```
kubectl get backups.postgresql.cnpg.io -A          # No resources found
kubectl get scheduledbackups.postgresql.cnpg.io -A # No resources found
```

The only copy of each database is the Longhorn volume it lives on, and the only copy of that is the
filesystem-level image in ADR-0010's nightly backup. Restoring that gives a crash-consistent
Postgres data directory: it may need WAL replay it does not have, and it cannot answer "put the
database back to 09:00 yesterday". Nextcloud file metadata, Paperless document metadata and
TeslaMate's drive history are all in that shape — the estate's largest irreversible-loss surface.

The operator we run still accepts the in-tree `Cluster.spec.backup.barmanObjectStore`, one minor
release after upstream removed it (`kubectl -n cnpg-system get deploy -o jsonpath='{…image}'` prints
which one), so doing this the old way buys exactly one upgrade before it has to be redone.

## Decision

Take Postgres backups with the **Barman Cloud Plugin** (CNPG-I), one `ObjectStore` per cluster,
nightly `ScheduledBackup` plus continuous WAL archiving, and one restore rehearsal per quarter.
Backups land in the **existing rclone S3 gateway** (`backup` namespace, `s3://cnpg/<cluster>`), the
same transport that already carries the Longhorn backups.

How it is wired, once built:

- **Plugin**: a `HelmRelease` for `plugin-barman-cloud` (chart `cnpg/plugin-barman-cloud`) in
  `cnpg-system`, next to the operator — the plugin must share the operator's namespace. It needs
  cert-manager (already running for ADR-0007's DNS-01 issuer) and CNPG ≥ 1.30 (we run 1.31.0).
- **WAL archiving**: each `Cluster` gains
  `spec.plugins: [{name: barman-cloud.cloudnative-pg.io, isWALArchiver: true, barmanObjectName: <cluster>-store}]`.
- **Destination**: an `ObjectStore` (`barmancloud.cnpg.io/v1`) per app namespace, in
  `kubernetes/apps/<app>/objectstore.yaml`, with
  `spec.configuration.destinationPath: s3://cnpg/<cluster>`,
  `endpointURL: http://rclone-s3.backup.svc.cluster.local:8080`, `compression: gzip`, and its own
  `retentionPolicy` (14 days).
- **Credentials**: the gateway's S3 keys live in Doppler as `RCLONE_S3_ACCESS_KEY` /
  `RCLONE_S3_SECRET_KEY`. A Secret cannot cross namespaces, so each app gets a two-line
  `ExternalSecret` (`<app>-backup-s3`) in its own directory; the keys are the same values.
- **Schedule**: `ScheduledBackup` `backupOwnerReference: self`,
  `method: plugin`, `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`, cron
  `0 30 2 * * *` (02:30 local — after the 00:30 Longhorn run, before the working day), `immediate: false`.
- **Alerting**: two rules in `kubernetes/infrastructure/monitoring-config/prometheusrule-backup.yaml` —
  `barman_cloud_cloudnative_pg_io_last_failed_backup_timestamp > 0` and
  "no `barman_cloud_cloudnative_pg_io_last_available_backup_timestamp` in 26 h".
- **Proof**: a quarterly rehearsal that restores the newest Paperless backup into a throwaway
  `Cluster` in a scratch namespace, runs `SELECT count(*)` on two tables, and deletes it. A backup
  nobody restores is a hypothesis (ADR-0017 does the same thing for volumes).

## Alternatives considered

| Option | Why not |
| --- | --- |
| In-tree `barmanObjectStore` | Still works on 1.31 and needs no plugin, but it is removed in 1.32: the manifests would be rewritten within one operator bump, and the migration path is the plugin anyway. |
| `pg_dump` CronJob per cluster into a Longhorn PVC | Simplest possible logical copy and the dump is readable anywhere, but no PITR, restore time grows with the database, and it adds a hand-written job per app that nothing validates. |
| `method: volumeSnapshot` (Longhorn snapshot per cluster) | Not a logical backup at all — it is the same filesystem image ADR-0010 already takes, with the same WAL problem. |
| MinIO or SeaweedFS on the NAS as the S3 endpoint | Gives a second failure domain and local restore speed, but it is a new stateful service to run, patch and back up — and ADR-0017 puts the NAS into the backup path already. |
| Keep the current state and document it | Five healthy clusters with no logical backup is the largest data risk in the estate; it is not a cost worth accepting. |

## Consequences

- Good: point-in-time recovery per cluster, 14 days deep; a base backup plus continuous WAL that no
  longer depends on the volume surviving; per-cluster blast radius; the transport (rclone → pCloud
  crypt) is already monitored and already carries data.
- Bad / cost: a second operator to keep patched, and CNPG upgrades now have a plugin-compatibility
  step. WAL traffic crosses an rclone S3 emulation that was only ever asked to hold Longhorn
  backupstore objects — if barman's multipart/listing behaviour trips it, the failure shows up as a
  failed backup, not lost data. Restoring needs the gateway, the network and the crypt password;
  losing `RCLONE_CRYPT_PASSWORD` loses both backup sets at once (it is in Doppler `home-ops/prd`).
  Five more ExternalSecrets and five more object stores is more YAML per app.
- Reversible? Yes, cheaply: remove `spec.plugins` and the `ScheduledBackup`, and the cluster goes
  back to what it is today. Objects already written stay readable by any barman-cloud client.
- Blast radius: one cluster if its `ObjectStore` or credentials are wrong; the whole backup path if
  the rclone gateway or the pCloud token breaks — that failure is shared with ADR-0010 and already
  has an alert.
