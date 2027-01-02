# ADR-0024 — A second node joins as a worker, and the entry point and the storage stay on freyja

- Status: proposed
- Pipeline: draft
- Date: 2027-01-02
- Deciders: Nikolay (decision), Ada (recording)
- Supersedes: ADR-0002 (the supersede takes effect at delivery, when ADR-0002 reads `Status: superseded by ADR-0024`)
- Task: docs/features/second-node-heimdall.md
- Network: no new hostname, certificate or DNS name. `heimdall` keeps the UniFi DHCP reservation `10.50.10.163` for MAC `c8:5b:76:fa:ed:a1`; the L2 announcement of `10.50.10.60` and the `envoy-internal` proxy stay pinned to `freyja`; cert `wildcard-nikolov-fyi-tls` unchanged; no public DNS. Subnet Sheriff confirms the reservation and owns the two `nodeSelector`s.

## Context

`kubectl get nodes` returns one node, `freyja`, and it carries both roles: it is the API server, the
scheduler, the only etcd member, the only Longhorn storage node and the host of the `envoy-internal`
proxy. ADR-0002 decided that on purpose — replicas would not survive the failure they protect against,
so availability is bought with backups. Its allocatable is 7950m CPU, 32 GiB and 110 pods, and every
workload in the estate is single-replica on it.

The second machine has been idle since the k3s cluster was retired. `heimdall` is a ThinkPad P51,
i7-7700HQ (4 cores / 8 threads), 38 GiB of RAM, two NVMe drives: `SAMSUNG MZVKV512HAJH-000L1`
(476.9 GB) with **nothing on it** — `lsblk` reports no partitions, `df` nothing mounted, no md, no LVM,
no swap — and `SAMSUNG MZVLW256HEHP-000L7` (238.5 GB) carrying a NixOS 26.05 install that uses 8.3 GB.
Secure Boot is off (`SecureBoot` efivar byte is `0`), the lid switch is already ignored in
`logind.conf`, it is on AC, and it has one 1 GbE NIC (`enp0s31f6`, driver `e1000e`, MAC
`c8:5b:76:fa:ed:a1`) holding the DHCP lease `10.50.10.163`.

Nikolay wants more nodes, and he wants the second one to be the thing that proves the node-addition
path — the design → Bugsy → Quinn pipeline included — before a third and fourth arrive. What forces the
decision is therefore not capacity alone: it is that the estate has no written way to add a machine,
and the first node to go through it will be wrong in interesting ways. The constraints are the ones the
machine brings: a laptop with a known-unreliable Intel I219-family NIC, no IPMI and no console access
except physically, and a battery at 39% health that must not be mistaken for a UPS.

## Decision

Add `heimdall` as a **second worker** of the existing cluster: same Talos release, same Image Factory
schematic, installed to the **empty 476.9 GB NVMe** (`disk.model == "SAMSUNG MZVKV512HAJH-000L1"`,
`wipe: true`), leaving the NixOS disk alone. `freyja` keeps every role that carries a blast radius: it
stays the only control-plane node and the only etcd member, the only Longhorn storage node, the L2
announcer for `10.50.10.60` and the node that runs the `envoy-internal` proxy deployment.

`heimdall` is **compute only**. It gets no `UserVolumeConfig`, no Longhorn disk and no replica, so a
single-replica volume can never live on the least reliable machine in the house.

Two guard rails land with it, because a second node otherwise silently moves the LAN's single entry
point: a `nodeSelector` on `CiliumL2AnnouncementPolicy home-ops` in
`kubernetes/apps/kube-system/cilium/lb.yaml` restricting announcement to `freyja`, and
`envoyDeployment.pod.nodeSelector` on the `EnvoyProxy` in
`kubernetes/infrastructure/network/envoyproxy.yaml` keeping the proxy on `freyja`, matching the
`externalTrafficPolicy: Local` service that fronts it.

Every node after this one follows the same shape and the same artefacts: a non-secret
`talos/patches/<hostname>.yaml` in this repository (hostname, install disk selector, link alias, DHCP,
kube network, kube-proxy off, flannel off), applied with `talosctl apply-config --config-patch` on top
of the cluster's stored worker config, with the procedure written down in `docs/talos.md`. Machine
configs themselves carry the cluster CA and tokens and stay with the admin credentials, never in Git.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Second control plane, for etcd redundancy | Two nodes have no majority. A laptop that drops off would take the API down with it, and hand-removing an etcd member is a worse failure mode than a single member that is honestly single. |
| A Longhorn disk on `heimdall`, replica count 2 | The second replica would sit on the flaky machine, so a NIC hang would degrade or read-only volumes exactly when the family is using them; it also doubles write amplification on a consumer NVMe. Revisit only with a third always-on node. |
| Wipe the NixOS disk and give Talos the whole machine | Destroys a working install and its 8.3 GB of state for capacity the cluster does not need; the spare disk is already empty. |
| Alias `heimdall`'s NIC to `bond0` to satisfy the existing L2 policy regex | A one-NIC machine cannot bond. Naming it `bond0` would be a fiction that keeps the VIP's fate invisible instead of written down. |
| Keep ADR-0002 and add no node | Leaves the estate with no path to more capacity and no tested node-addition procedure, which is exactly what Nikolay is asking for. |

## Consequences

- Good: 4 cores / 8 threads and 38 GiB of schedulable capacity; stateless workloads can be rescheduled
  off a drained `freyja`; and the node-addition procedure exists and has been run once, for nodes three
  and four.
- Bad / cost: a second machine to power, patch and occasionally re-image; a laptop whose I219 NIC is
  known to vanish after sleep, with no IPMI, so a hung node needs a human in the room; and Kubernetes
  will happily schedule a stateless pod there that dies with the laptop.
- Unchanged, and this ADR must not be read as changing it: still one etcd member and still one storage
  node. Losing `freyja` is still a restore-from-backup event (ADR-0002, ADR-0010).
- Reversible? Yes, in minutes: `talosctl -n 10.50.10.163 reset --graceful=false`, delete
  `talos/patches/heimdall.yaml` and the two `nodeSelector`s, and the NixOS install is still on its disk.
  The only real cost is re-imaging if the node comes back.
- Blast radius: a wrong disk selector, hostname or MAC fails visibly on one node that never joins. A
  wrong L2 or Envoy guard takes `10.50.10.60` down, which is every LAN hostname at once — which is why
  both guards are applied and verified before the node is joined.

## Delivery

Filled in by Bugsy and Quinn, not by the author:

- PRs:
- Verdict:
- Follow-ups:
