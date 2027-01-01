# ADR-0009 — Longhorn on a dedicated NVMe as the only storage class

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/infrastructure/longhorn/helmrelease.yaml`, `talos/patches/freyja.yaml`, `docs/storage-and-backups.md`

## Context

Thirty-one persistent volumes back the estate: Nextcloud's files, Paperless's archive, five Postgres data
directories, Prometheus's time series. They need to survive a pod restart, be snapshottable and — because the
machine can die — be *backable up* to somewhere off the box. The node has a 500 GB NVMe that exists for exactly
this and a 256 GB NVMe that must keep room for images. Whatever is chosen must also work on one node with no
second failure domain to replicate to.

## Decision

**Longhorn 1.13.1, one replica, on the dedicated 500 GB NVMe, as the default StorageClass** for every PVC in the
cluster.

How it is wired:

- **The disk is provisioned by Talos, not by Longhorn**: `UserVolumeConfig longhorn` in
  `talos/patches/freyja.yaml` carves a volume on the Kingston NVMe (matched by model), `grow: true`, and mounts
  it at `/var/mnt/longhorn` — which is Longhorn's `defaultDataPath`. Longhorn never formats the disk itself.
- **HelmRelease defaults** (`kubernetes/infrastructure/longhorn/helmrelease.yaml`): `defaultReplicaCount: 1`,
  `persistence.defaultClass: true` with `defaultClassReplicaCount: 1`, `allowRecurringJobWhileVolumeDetached:
  true` (so a stopped workload still gets backed up), and volume expansion allowed.
- **Host prerequisites** come from two system extensions (ADR-0001): `iscsi-tools` provides the iSCSI target that
  every volume's frontend needs, `util-linux-tools` provides `nsenter`/`mount` for Longhorn's own tooling. Without
  them Longhorn installs and then cannot attach anything.
- **Volumes are `ReadWriteOnce`**, which combined with single-node scheduling and `strategy: Recreate` is what
  keeps a rolling update from deadlocking on a mounted volume.
- **No UI route**: `longhorn-frontend` is a ClusterIP; you reach it with a port-forward when you need it, which is
  deliberate for a management surface that can delete volumes.
- **Backups are a separate decision** (ADR-0010); this ADR only buys snapshots, expansion and a consistent
  place for volumes to live.

## Alternatives considered

| Option | Why not |
| --- | --- |
| `local-path` provisioner (Talos's default) | Zero dependencies and fast, but no snapshots, no backup target and no UI — every copy would be a manual `tar` from a host path. |
| Rook/Ceph | Needs three nodes for meaningful replication, and an operator far heavier than this estate. |
| NFS to the Unraid NAS | Single network dependency for every volume, no snapshots, and the NAS becomes a hard requirement for the cluster to boot. |
| `hostPath` volumes | Every consumer becomes node-pinned and unrecoverable on reinstall. |
| Longhorn with 2–3 replicas on one node | Copies on one disk are not copies; only wasted space. |

## Consequences

- Good: snapshots, expansion, a real backup integration and a UI, from one HelmRelease; PVCs are portable objects
  that outlive the app; the data disk is separate from the OS disk, so a Talos reinstall does not touch data.
- Bad / cost: Longhorn is the most fragile component in the cluster — it runs in pods, needs iSCSI and host
  `nsenter`, and a Longhorn upgrade or a stuck volume takes every stateful workload with it. One replica means the
  volume is exactly as durable as the disk; the daily backup is the only real copy. Detach/attach on every
  `Recreate` restart adds a visible window to each deploy. Expansion is allowed but shrinking is not, so an
  over-large PVC is forever.
- Reversible? In principle the volumes could be migrated to another CSI driver, but in practice this is a
  reinstall-and-restore — the data path is `restore-longhorn.sh` (ADR-0010).
- Blast radius: every stateful workload, and Prometheus's history.
