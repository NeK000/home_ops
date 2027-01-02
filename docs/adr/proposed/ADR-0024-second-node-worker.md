# ADR-0024 — A second node joins as a worker and becomes the second Longhorn replica host

- Status: proposed
- Pipeline: in build
- Date: 2027-01-02
- Deciders: Nikolay (decision), Ada (recording)
- Supersedes: ADR-0002 (one machine, one node). The supersede takes effect at delivery, when ADR-0002 reads `Status: superseded by ADR-0024`.
- Amends: ADR-0009 — replica count goes from 1 to 2; the dedicated-disk-per-node part stands.
- Task: docs/features/second-node-heimdall.md
- Network: no new hand-made hostname, certificate or DNS row, no public DNS. `10.50.10.163` is a fixed UniFi DHCP reservation for MAC `c8:5b:76:fa:ed:a1` (verified 2027-01-02, see *Network* below), and the gateway derives a LAN-only `heimdall.nikolov.fyi` record from it. The L2 announcement of `10.50.10.60` and the `envoy-internal` proxy sit behind `nodeSelector`s pinning `freyja`, landed in #49 (`35b2446`) and live from `main@73c3ce2`. Cert `wildcard-nikolov-fyi-tls` unchanged.

## Context

`kubectl get nodes` returns one node, `freyja`, holding every role: API server, scheduler, the only etcd
member, the only Longhorn storage node and the host of the `envoy-internal` proxy. ADR-0002 chose that
deliberately and ADR-0009 kept storage single-replica, so today the loss of one machine is a
restore-from-backup event for everything at once.

The second machine has been idle since the k3s cluster was retired. `heimdall` is a ThinkPad P51,
i7-7700HQ (4 cores / 8 threads), 38 GiB RAM, two NVMe drives of nearly equal size — `SAMSUNG
MZVLW256HEHP-000L7` (238.5 GB, currently a NixOS 26.05 install using 8.3 GB) and `SAMSUNG
MZVKV512HAJH-000L1` (476.9 GB, empty: no partitions, no mounts, no md, no LVM, no swap). Secure Boot is
off, the lid switch is already ignored in `logind.conf`, it is on AC, and it has one 1 GbE NIC
(`enp0s31f6`, driver `e1000e`, MAC `c8:5b:76:fa:ed:a1`) holding DHCP lease `10.50.10.163`.

Two things decide the shape. The machine carries a disk the cluster actually wants: 476.9 GB of Longhorn
capacity is worth more here than a spare NixOS nobody has booted for months, and a second disk is what
makes a replica count of 2 schedulable at all. But the machine is a laptop with a known-unreliable
I219-family NIC, no IPMI and no console except physically — it can hold a replica, it cannot be the
reliable half of anything.

Nikolay decided on 2027-01-02: install Talos alone, wipe the NixOS install, use the 476.9 GB drive for
Longhorn, and raise the replica count. He also wants this node to be the one that proves the
node-addition path — the design → Bugsy → Quinn pipeline included — before nodes three and four arrive.

## Decision

Add `heimdall` as a **second worker** of the existing cluster — same Talos release, same Image Factory
schematic — with **Talos as the only OS**: `UnattendedInstallConfig` targets `disk.model ==
"SAMSUNG MZVLW256HEHP-000L7"` with `wipe: true`, which destroys the NixOS install irreversibly, and a
`UserVolumeConfig` named `longhorn` claims the whole 476.9 GB drive (`disk.model ==
"SAMSUNG MZVKV512HAJH-000L1"`, `grow: true`) at `/var/mnt/longhorn` — the same volume name and path as
`freyja`, which is what `defaultDataPath` in the Longhorn HelmRelease points at.

Storage then goes to **two replicas**: `defaultSettings.defaultReplicaCount: 2` and
`persistence.defaultClassReplicaCount: 2` in `kubernetes/infrastructure/longhorn/helmrelease.yaml`, and
every volume that already exists is raised to `spec.numberOfReplicas: 2`, one volume at a time, waiting
for `healthy` between each. That is the whole point of the disk: one node's loss stops meaning a restore
from backup.

`freyja` keeps every role that carries its own blast radius: the only control-plane node, the only etcd
member, the L2 announcer for `10.50.10.60` and the host of the `envoy-internal` proxy. Two guard rails
landed before the node (#49, step 1 of the feature doc), because a second node otherwise silently moves
the LAN's only entry point: a `nodeSelector` on `CiliumL2AnnouncementPolicy home-ops`
(`kubernetes/apps/kube-system/cilium/lb.yaml`) and `envoyDeployment.pod.nodeSelector` on the `EnvoyProxy`
(`kubernetes/infrastructure/network/envoyproxy.yaml`), both pinning `freyja`, matching the
`externalTrafficPolicy: Local` service in front of it.

Every node after this one follows the same artefact shape: a non-secret `talos/patches/<hostname>.yaml`
in this repository, applied with `talosctl apply-config --config-patch` on top of the cluster's stored
worker config, with the procedure written into `docs/talos.md`. Machine configs carry the cluster CA and
tokens and stay with the admin credentials, never in Git.

## Network — verified 2027-01-02

Subnet Sheriff read UniFi and the live cluster, not this document. His words:

> "`10.50.10.163` is a fixed DHCP reservation in UniFi, id `0a4c6110-fb64-4aff-9ad5-50d158222c7b`, pinned
> to MAC `c8:5b:76:fa:ed:a1`, client name `heimdall`, `use_fixedip: true`. It sits *below* the MGMT-NET
> DHCP pool (`10.50.10.180`–`10.50.10.254` on VLAN 10), so no dynamic lease can be handed the same
> address; nothing else in the reservation table claims `.163`. The node will come back on `.163` after
> the wipe."
>
> "`kubectl get ciliuml2announcementpolicy home-ops -o yaml` → `spec` has `serviceSelector`, `interfaces:
> [^bond0$]`, `externalIPs: true`, `loadBalancerIPs: true` and **no `nodeSelector`**. `kubectl -n network
> get envoyproxy envoy -o yaml` → **no `nodeSelector`**, only `externalTrafficPolicy: Local` … Today the
> VIP stays on `freyja` only because `kubectl get nodes` lists `freyja` alone."

What that changes in this record:

- **Two namespaces, one object each.** `EnvoyProxy envoy` is `network/envoy`; the proxy it renders is the
  Deployment `envoy-gateway-system/envoy-network-envoy-internal-1102ed95`. The `nodeSelector` has to
  appear on that Deployment, so the Deployment is the evidence and the CR is only the intent — a policy
  whose `spec.nodeSelector` reads `freyja` proves nothing about which node answers ARP.

- **"No new DNS name" was the wrong wording.** A LAN-only A record `heimdall.nikolov.fyi → 10.50.10.163`
  already exists, synthesised by the gateway from the reservation's hostname; it is not one of the 111
  hand-made local-DNS rows and `cloudflare-dns-query` returns no answer, so nothing public appears. No
  work, and no owner step — but the record must not claim no name exists.
- **The guards were the task; they are now the state.** Neither `nodeSelector` was in Git or in the live
  objects when the Sheriff read them on 2027-01-02, so the LAN's only entry point sat on `freyja` by
  placement rather than by pin. Both landed in #49 (`35b2446`) and are live from `main@73c3ce2`; the
  quoted output above is dated and is left as it was read. What still has to hold is the read-back, in the
  feature doc's criterion 9, **before** `heimdall` joins — and it now reads five objects, not one, because
  a policy selector that renders correctly onto a `Pending` pod or onto a proxy whose ARP is answered by
  another node is the failure this guard exists to prevent.
- **`bond0` is the trigger, and the base worker config is where it comes from.** The policy selects any
  node with a `bond0` interface. `heimdall`'s patch aliases the NIC to `eth0` on purpose; the stored
  base `worker.yaml` under `~/.config/talos/freyja/trial-config/` still builds `bond0` for `freyja`'s MAC
  and `hostname: freyja`. It must not be retargeted at heimdall — the patch carries the alias, the base
  file stays `freyja`'s — or a `bond0` materialises on the new node, the policy selects it, and with
  `externalTrafficPolicy: Local` and one proxy replica a `.60` announced by `heimdall` dead-ends.
- **Nothing else moves.** `list_port_forwards`, `dynamic DNS` and `vpn tunnels` all return `[]`, there is
  no `cloudflared` workload, `wildcard-nikolov-fyi-tls` covers any future name, and `10.50.10.163`
  already sits in the `Allow nixos laptop to k3s nodes` IP list, so rejoining adds no rule.
- **A stale duplicate exists and is left alone.** A second reservation also named `heimdall` pins MAC
  `e4:5f:01:29:2a:cb` (Raspberry Pi OUI) to `10.10.1.45`. No address conflict, nothing in this task
  depends on it; deleting the row is the owner's call.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Install to the empty 476.9 GB drive and keep NixOS on the 238.5 GB one | The first draft of this ADR; Nikolay rejected it on 2027-01-02. A second OS nobody boots is worth less than 476 GB of replica capacity, and with the disks the other way round replica count 2 could not be scheduled at all. |
| Take the node but keep replica count 1, using the extra disk only for snapshots | Snapshots on the same machine are not redundancy, and the backups already leave the building (ADR-0010). The disk buys a replica or it buys nothing. |
| Second control plane, for etcd redundancy | Two nodes have no majority. A laptop that drops off would take the API down with it, and hand-removing an etcd member is a worse failure mode than a single member that is honestly single. |
| Pin the second replica to `freyja`, never to the laptop | Then the laptop's disk is decoration and the estate keeps its single point of failure with extra steps. Either the second replica is real or the disk is unused. |
| Keep ADR-0002 and add no node | Leaves the estate with no path to more capacity and no tested node-addition procedure, which is exactly what was asked for. |

## Consequences

- Good: a node loss now leaves every volume **degraded but attached and serving**, not unavailable — a
  qualitative change to the failure model rather than extra hardware. Plus 4 cores / 8 threads and 38 GiB
  of schedulable capacity, and a node-addition procedure that has actually been run once.
- Bad / cost, stated so it is not rediscovered in production: **every volume now has a replica on the
  least reliable machine in the house.** When the laptop's NIC hangs or the battery dies, all volumes go
  degraded at once; when it returns, Longhorn rebuilds every volume over 1 GbE — hours of IO, and the
  rebuild is itself a load spike on the surviving disk. With two nodes, `healthy` now requires both
  machines. The estate has traded "one machine down = everything gone" for "one machine down =
  everything degraded, then a long repair".
- Bad: the two disks are consumer NVMe with no redundancy of their own, so a disk failure and a node
  failure are the same event to this design.
- Irreversible: `wipe: true` destroys the NixOS install on `heimdall`. Nothing there is coming back
  without a fresh install, and there is no backup of it anywhere. That includes the things NixOS was doing
  for the hardware — the TLP charge window (60/80 today) is applied by a userspace daemon, and Talos has
  none: the value survives only if the embedded controller keeps it, and nothing re-applies it if it does
  not. The laptop then sits at 100% on AC with a pack that is already the least healthy part of the node.
- Reversible? The node is: `talosctl -n 10.50.10.163 reset --graceful=false`, delete the patch and the two
  `nodeSelector`s. The replicas are: `spec.numberOfReplicas: 1` per volume, and Longhorn drops the second
  copy. The wiped OS is not.
- Blast radius: a wrong disk selector or hostname fails visibly on a node that never joins. A wrong L2 or
  Envoy guard takes `10.50.10.60` down — every LAN hostname at once. A replica sweep run during the
  nightly backup window fights the backup for both disks.

## Delivery

Filled in by Bugsy and Quinn, not by the author:

- PRs:
- Verdict:
- Follow-ups:
