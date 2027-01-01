# ADR-0017 — Longhorn backups to the NAS over NFS, with pCloud kept as the offsite copy

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Nikolay (request), Ada (proposal)
- Task: (to be written when the ADR is agreed)
- Network: `nfs://nas.nikolov.fyi:/mnt/user/longhorn-backup` — NFS 2049 on `10.50.10.2`, LAN only, no DNS change; the offsite sync keeps the existing egress to pCloud
- Evidence: `kubernetes/infrastructure/longhorn/helmrelease.yaml` (`defaultBackupStore`), `kubernetes/infrastructure/backup/`, `nas.nikolov.fyi` = `10.50.10.2:2049`

## Context

Every volume backup currently leaves the LAN: Longhorn's single `backupTarget` is
`s3://longhorn@us-east-1/` served by an in-cluster `rclone serve s3` pod, which writes into a pCloud
remote wrapped in a crypt. It works, and it survives the house burning down, but it has two costs
that showed up in review:

- **Nothing proves the backup is readable.** The S3 endpoint is inside the cluster, so a `Completed`
  state only proves that pCloud accepted an object (ADR-0010 says this in its own Consequences).
- **Restores are internet-shaped.** Rebuilding after a lost node means pulling 31 volumes back
  through pCloud and the rclone gateway before the family gets their services back.

There is an Unraid NAS on the LAN — `nas.nikolov.fyi` → `10.50.10.2`, NFS port 2049 open — with
capacity for a second copy. Longhorn supports an NFS backupstore natively
(`nfs://<server>:/<path>`, NFSv4 required, `root_squash` must be off for the volume to be writable,
single `backupTarget` at a time). Local restore would stop depending on the WAN.

## Decision

Make the **NAS the primary Longhorn backup target over NFS**, keep **pCloud as the offsite copy**,
and make a **restore rehearsal a scheduled check** rather than a promise.

How it is wired, once built:

- **Target**: `defaultBackupStore.backupTarget: nfs://nas.nikolov.fyi:/mnt/user/longhorn-backup` in
  `kubernetes/infrastructure/longhorn/helmrelease.yaml`; `backupTargetCredentialSecret` is dropped
  for the NFS path (nothing to authenticate). `pollInterval: 180` and the `daily-backup`
  `RecurringJob` (ADR-0010) are unchanged — same cron `30 0 * * *`, same 30-day age retention.
- **The share** is an Unraid user share on the array (not on the cache), exported read-write to
  `10.50.10.162` only, `root_squash` off — Longhorn writes as root and a squashed write fails with
  `permission denied` on the backupstore path.
- **History is migrated, not abandoned**: before the switch, `rclone copy pcloud-crypt:home-ops-backups`
  into the mounted share so the existing chain stays restorable; only then does the target flip.
- **The offsite copy becomes a sync**: a nightly `CronJob` in the `backup` namespace
  (`rclone sync /nas/longhorn-backup pcloud-crypt:home-ops-backups`, after the Longhorn job,
  `--checksums --transfers 4`) copies the same backupstore layout to pCloud. The existing
  `RcloneS3GatewayUnavailable` rule is replaced by an alert on that CronJob's last successful run
  and on `longhorn_backup_target_status{condition="unavailable"}`.
- **Proof, monthly**: mount the NFS share from a workstation and run
  `talos/scripts/restore-longhorn.sh` as a dry run against a fresh listing, then restore one small
  volume (`docs-data`, 1 GiB) into a scratch namespace and compare a file hash. That is the check
  the current design cannot make.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Keep pCloud as the only target | Status quo: fast to restore only if the WAN is healthy, and unverifiable from inside the cluster. Costs nothing to keep as the second copy, which is what this ADR does. |
| Point the rclone gateway at the NAS instead of NFS | Longhorn's NFS support is native and needs no pod in the data path; adding an S3 emulation in front of a local filesystem buys nothing and adds a component to the restore chain. |
| Run MinIO on the NAS and use S3 | Same storage, one more service to patch, and the credentials/backup-of-the-backup problem does not disappear. |
| NFS only, no offsite copy | The NAS is in the same house: fire, flood or theft takes the cluster and the backup together, which is exactly what ADR-0010 exists to prevent. |
| Backup the NAS itself with Unraid's own tooling and call it done | Unraid's copy is of the same box; it does not know when a Longhorn backup was last successfully read. |

## Consequences

- Good: restores run at LAN speed and stop depending on pCloud availability; the backupstore becomes
  inspectable and hash-checkable from outside Kubernetes; the offsite copy keeps its purpose; the
  gateway pod stays for the Postgres backups in ADR-0016.
- Bad / cost: one more dependency on a box that is not in this repository — the share's export
  rules, the array being spun up (an Unraid disk that is asleep makes the 00:30 job slow or fail),
  and the NAS's own availability. Root squash is off for the node's IP, which is a real (if narrow)
  privilege on that share. Two copies means two retentions to keep in sync, and a pCloud-side
  failure now shows up one night late.
- Reversible? Yes: set `backupTarget` back to the S3 URL and the pCloud chain is still there,
  because the sync is a copy and not a move.
- Blast radius: backups only — a wrong target fails the nightly job and lights the existing
  `LonghornBackupFailed`/`LonghornBackupTargetUnavailable` rules; running volumes are untouched.

## Prerequisites (owner)

- Unraid: create the `longhorn-backup` share on the array, export it to `10.50.10.162` read-write
  with `root_squash` off.
- Confirm the share has room for the current backupstore (~the size of the 31 volumes' used space,
  plus 30 days of retention).
