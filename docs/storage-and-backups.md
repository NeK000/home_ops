# Storage and backups

## Longhorn

| Setting | Value |
| --- | --- |
| Chart | `longhorn`, `kubernetes/infrastructure/longhorn/helmrelease.yaml` |
| Data path | `/var/mnt/longhorn` (dedicated 500 GB Kingston NVMe, provisioned by Talos `UserVolumeConfig`) |
| Default class | yes — every PVC without an explicit class lands here |
| Replica count | 1 (single node; replicas would only waste space) |
| Allow volume expansion | yes |
| Recurring jobs while detached | enabled, so a stopped workload still gets backed up |
| UI | not routed; reachable through a port-forward to `longhorn-frontend` if needed |

PVCs are `ReadWriteOnce`. Count them with `kubectl get pvc -A`; the largest by far is Prometheus,
which is what makes it the only consumer worth watching for disk growth.

## Backup chain

```
Longhorn RecurringJob "daily-backup"  →  backup target s3://longhorn@us-east-1/
      → rclone "serve s3" pod (namespace backup)
      → rclone remote [pcloud] wrapped as [pcloud-crypt]
      → pCloud, encrypted with filename and directory name encryption
```

| Piece | Detail |
| --- | --- |
| `RecurringJob daily-backup` | `kubernetes/infrastructure/backup/recurringjob.yaml`, cron `30 0 * * *`, task `backup`, `full-backup-interval: 7`, `concurrency: 2`, age-based retention `720h` (30 days), label `backup: daily` |
| Default job selector | Longhorn values `persistence.recurringJobSelector.jobList: [{"name":"daily-backup","isGroup":false}]` — new volumes inherit the job automatically |
| rclone S3 gateway | `kubernetes/infrastructure/backup/deployment.yaml`, `rclone serve s3` on `:8080`, `--vfs-cache-mode=off`, service `rclone-s3` |
| Credentials | `rclone-config` ExternalSecret built from six Doppler keys; the crypt password and salt never leave Doppler |
| Backup target | Longhorn `defaultBackupStore` in the HelmRelease |

Because the S3 endpoint is in-cluster, a backup only proves that pCloud accepted the object — it
does not prove readability. Periodically list backups from outside the cluster before trusting
them:

```sh
kubectl -n longhorn-system get backups.longhorn.io --no-headers | wc -l
kubectl -n longhorn-system get backups.longhorn.io \
  -o custom-columns=VOL:.status.volumeName,STATE:.status.state,SIZE:.status.size \
  | grep -v Completed | grep -v STATE      # should print nothing
```

## Restoring volumes

`talos/scripts/restore-longhorn.sh` rebuilds Longhorn `Volume` CRs from the most recent completed
backup of each PVC. It never touches data without `--yes`.

```sh
# 1. See the plan (changes nothing)
PATH=... bash talos/scripts/restore-longhorn.sh

# 2. Restore everything
bash talos/scripts/restore-longhorn.sh --yes

# 3. Restore only specific volumes
bash talos/scripts/restore-longhorn.sh --yes pvc-525961da-c14d-4430-bb76-9ead0d4f98c1
```

Behaviour worth knowing:

- It requires `kubectl` and `jq` on `PATH`.
- With `--yes` it first scales `kustomize-controller` and `helm-controller` to zero, so GitOps
  cannot recreate workloads and PVCs while volumes are being swapped, and scales them back to 1
  only if every restore succeeded.
- It re-seeds the Longhorn disk config from the recorded `diskUUID` of each node disk before
  restoring — without that, a reinstalled node comes up with a fresh disk and Longhorn refuses to
  attach the existing replicas.
- For each PVC it restores into a new volume named `dr-<pvc-uid>`, then deletes the old Volume,
  PV and PVC, recreates PV+PVC pinned to the new volume, and waits for `Bound`. Pods using the old
  PVC are deleted first.
- Volumes with no completed backup are reported as `SKIP …no completed backup found` and left
  alone. A freshly created volume stays in that state until the next 00:30 run.
- The last dry run against the live cluster planned 21 restores and skipped 5 — the five volumes
  created that day by the Nextcloud and TeslaMate migrations, none of which had reached a daily
  backup yet.

## Databases

CloudNativePG runs one single-instance cluster per app that needs SQL:

| Cluster | Namespace | Storage |
| --- | --- | --- |
| `nextcloud-postgres` | `nextcloud` | 10 GiB |
| `paperless-postgres` | `paperless` | 10 GiB |
| `teslamate-postgres` | `teslamate` | 10 GiB |
| `buzz-postgres` | `buzz` | 10 GiB |
| `mealie-postgres` | `mealie` | 10 GiB |

There is **no Barman object store and no scheduled `pg_dump`** on any of them. Database durability is
therefore "the Longhorn volume backup contains a crash-consistent filesystem". Restoring a Postgres
PVC can require WAL replay or end in an inconsistent cluster.

[ADR-0016](adr/proposed/ADR-0016-logical-database-backups.md) proposes the fix: the Barman Cloud plugin,
one `ObjectStore` per cluster writing to the existing rclone S3 gateway, a nightly `ScheduledBackup`,
continuous WAL archiving, two alert rules and a quarterly restore rehearsal.

## Disk pressure

There is one data disk. Longhorn keeps snapshots and the rclone pod streams objects out without a
local cache, so the only growable consumer is Prometheus (25 GiB cap, `retentionSize: 20GB`).
Watch `longhorn_volume_actual_size_bytes` in Grafana before adding more apps.
