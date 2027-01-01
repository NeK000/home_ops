# ADR-0010 — Daily Longhorn backups to pCloud through an in-cluster rclone S3 gateway

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-20)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/infrastructure/backup/`, `talos/scripts/restore-longhorn.sh`, `docs/storage-and-backups.md`

## Context

ADR-0002 accepts that losing the node is a restore event, so the backup is not a nice-to-have — it is the
availability mechanism. Longhorn can push volume backups to an S3-compatible target natively. pCloud is what
exists (consumer storage, already paid for, no S3 API); Backblaze B2 or real S3 would be a new bill. The
repository also needs the *restore* to be a script with a dry run, because at 3 a.m. nobody will reconstruct
Longhorn `Volume` custom resources from memory.

## Decision

**Every volume is backed up nightly to pCloud**, through an **in-cluster `rclone serve s3` gateway** that presents
pCloud as an S3 endpoint with client-side encryption.

How it is wired:

- **`RecurringJob daily-backup`** (`kubernetes/infrastructure/backup/recurringjob.yaml`): cron `30 0 * * *`,
  `task: backup`, `retentionPolicy: age-based`, `retainAge: 720h` (30 days), `concurrency: 2`,
  `full-backup-interval: 7`, label `backup: daily`.
- **It applies to new volumes automatically**: the Longhorn values carry
  `persistence.recurringJobSelector.jobList: [{"name":"daily-backup"}]`, so every future PVC inherits the job
  without a per-PVC annotation.
- **The target is `s3://longhorn@us-east-1/`** (`defaultBackupStore.backupTarget`), credentials from the Secret
  `longhorn-backup-target`, `pollInterval: 180`.
- **The gateway** (`kubernetes/infrastructure/backup/deployment.yaml`) is a `rclone/rclone:1.76.1` pod running
  `serve s3` on `:8080` with `--vfs-cache-mode=off` (no local copy of the estate's data on the data disk), a
  read-only root filesystem, non-root UID 1009, a 512 MiB limit and a NetworkPolicy. Its `rclone.conf` is assembled
  from six Doppler keys (ADR-0008) and defines the `pcloud` remote wrapped as `pcloud-crypt` — filename and
  directory-name encryption on.
- **Restore** is `talos/scripts/restore-longhorn.sh`: it plans by default, needs `--yes` to act, can be limited to
  named volumes, re-seeds each disk's `diskUUID` (without that, a reinstalled node's fresh disk cannot attach
  existing replicas), scales `kustomize-controller` and `helm-controller` to zero so GitOps cannot recreate
  workloads mid-swap, restores each PVC into a `dr-<uid>` volume, and only scales the controllers back if every
  restore succeeded. Volumes with no completed backup are reported and skipped.
- **Alerts**: `LonghornBackupFailed`, `LonghornBackupTargetUnavailable`, `LonghornBackupStale` (no backup in 48h)
  and `RcloneS3GatewayUnavailable` in `kubernetes/infrastructure/monitoring-config/prometheusrule-backup.yaml`.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Backblaze B2 or S3 as the backup target | Genuinely S3-native, so the rclone pod disappears — but it is a new recurring cost for capacity pCloud already provides. This is the obvious upgrade path. |
| restic/K8up/VolSync with application-consistent hooks | Better: it would give real snapshot semantics and separate schedules per volume. It is also a second backup system with its own credentials and restore procedure. |
| Back up to the Unraid NAS | Off-cluster but on-site: one fire, one flood, one theft loses both. Acceptable as an extra copy, not as the only one. |
| Longhorn snapshots only | Snapshots live on the same disk. Not a backup. |
| No backups; treat the estate as disposable | The family's documents and photos are in Paperless and Nextcloud. Not a real option. |

## Consequences

- Good: an encrypted, off-site copy of every volume without a subscription; one RecurringJob and one selector, so
  new apps are covered by default; a restore path that plans before acting and refuses to act halfway; alerts when
  the chain breaks.
- Bad / cost: **the S3 endpoint is inside the cluster**, so a successful backup proves only that pCloud accepted an
  object — not that the object can be read back, and not that it can be read back *without this cluster*. There is
  no restore rehearsal and no checksum verification in the repository. pCloud is consumer SaaS with its own
  availability and retention behaviour, and rclone's crypt format is the only thing protecting the data at rest.
  `retainAge: 720h` means a corruption discovered after 30 days is unrecoverable. Database volumes are restored as
  crash-consistent filesystems, not logical dumps (ADR-0011), so Postgres can come back needing WAL replay or not
  at all.
- Reversible? Yes — change `backupTarget` and the credentials, and old backups remain restorable from the pCloud
  copy.
- Blast radius: this is the only thing standing between a disk failure and permanent data loss. A silent
  break here is worse than any app outage, which is why the staleness alert exists.
