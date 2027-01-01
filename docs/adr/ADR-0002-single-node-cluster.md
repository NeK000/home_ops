# ADR-0002 — One machine, one node: availability is bought with backups, not replicas

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `docs/architecture.md`, `kubernetes/infrastructure/longhorn/helmrelease.yaml`, `docs/storage-and-backups.md`

## Context

There is one server, `freyja`, and there is no second one to grow into. It is simultaneously the API
server, the scheduler, the CNI, the ingress and the storage controller for 87 pods and 31 volumes that a
family uses daily. A second machine would mean new hardware, a second power draw, a switch port and a UPS
before it bought anything, and a two-node cluster has its own majority problem. The estate therefore has
to decide what redundancy looks like when the answer cannot be "another node".

## Decision

Accept a **single-node Kubernetes cluster** and put the redundancy outside the machine: Longhorn replicas
stay at **1**, every workload is **single-replica**, and the loss of the node is a restore-from-backup event
(ADR-0010) rather than a failover event.

How that decision is expressed, concretely:

- **No HA anywhere, on purpose.** `defaultReplicaCount: 1` and `defaultClassReplicaCount: 1` in the
  Longhorn HelmRelease; `instances: 1` on every CloudNativePG cluster (ADR-0011); `replicas: 1` on
  Prometheus, Alertmanager, Grafana, Cilium operator and every app. There is no `PodDisruptionBudget` in the
  repository, because a PDB on one node can only ever block a drain.
- **`strategy: Recreate` for anything stateful**, so a new pod never races the old one for a
  `ReadWriteOnce` volume — a rolling update of a stateful app on a single node would deadlock on the PVC.
- **`externalTrafficPolicy: Local`** on the Envoy service is safe precisely because there is only one node
  to be local to.
- **No node drain, ever.** Talos and Kubernetes upgrades reboot the node and take everything with them;
  `docs/talos.md` calls that out and tells you to do it when nobody is mid-document in Paperless.
- **The restore path is the redundancy.** `talos/scripts/restore-longhorn.sh` plus the documented recovery
  order (reinstall Talos → Git → volumes) is the substitute for a second node, and the daily backup is what
  makes it real.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Two- or three-node cluster | Needs hardware that does not exist, a 10 GbE link to make Longhorn replication bearable, and at two nodes the control plane has no quorum. |
| Replicas of stateful apps on the same node | Two pods on one node share the node's failure domain; it buys rolling updates and nothing else, and doubles the memory bill. |
| Keep availability-critical services (Nextcloud, Paperless) on the NAS or a VM | Splits the estate in two, and the second place is not GitOps-managed, so it drifts and gets forgotten. |
| Cloud-hosted Kubernetes for the always-on bits | Contradicts the point of a homelab, makes every service depend on the WAN, and spends money monthly. |

## Consequences

- Good: the cheapest, simplest possible topology; every operation has one obvious failure mode ("the node
  is down"); no split-brain, no quorum, no anti-affinity puzzles, no cross-node network tuning.
- Bad / cost: every restart, chart migration and OS upgrade is a full outage; a disk or PSU failure is a
  multi-hour restore; nothing on this cluster survives losing the machine. Two of the daily risks are
  self-inflicted by ADR-0001's kernel arguments, which leave the node without MAC or audit.
- Reversible? Yes, by adding hardware — but that is a hardware decision before it is a repository one, and
  Longhorn replica count, CNPG instance count and the backup cadence would all change with it.
- Blast radius: all of it. Every decision recorded after this one inherits "there is no second node", and any
  future design that assumes a drain, an anti-affinity or a failover is wrong here.
