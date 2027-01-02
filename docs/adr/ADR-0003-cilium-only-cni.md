# ADR-0003 — Cilium is the only CNI, and it replaces kube-proxy

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/apps/kube-system/cilium/`, `talos/patches/freyja.yaml`, `clusters/home-ops/flux-system/cilium.yaml`

## Context

Talos boots a Kubernetes with Flannel and kube-proxy unless told otherwise, and neither of them can answer
the question this cluster actually asks: *how does a LAN address 10.50.10.60 reach a pod, when the LAN is
routed by UniFi and there is no cloud load balancer and no MetalLB?* The alternative answers — NodePorts
scattered across 30000–32767, or a host port on the one node — are ugly and unstable across restarts.
Pods live in `10.69.0.0/16` and services in `10.96.0.0/16`; both are fixed in the machine patch, so whatever
is chosen has to fit that.

## Decision

**Cilium does the whole network layer**: it is the CNI, it replaces kube-proxy, and it hands out the
gateway's LAN VIP through LB IPAM with L2 announcements. Flannel is deleted and kube-proxy is disabled in
the machine patch — there is no fallback path.

How it is wired:

- **Managed like an app, ordered like infrastructure.** `kubernetes/apps/kube-system/cilium/` holds an
  `OCIRepository` (tag pinned in `kubernetes/apps/kube-system/cilium/ocirepository.yaml`), a `HelmRelease`, the values in a `ConfigMap` consumed via `valuesFrom`, and
  the LB objects. Its Flux `Kustomization` (`clusters/home-ops/flux-system/cilium.yaml`) carries no
  `dependsOn`, and `infrastructure` depends on it, so the CNI exists before anything that needs pod
  networking.
- **kube-proxy replacement**: `kubeProxyReplacement: true`, `k8sServiceHost: localhost`, `k8sServicePort:
  7445` (Talos's API proxy), `routingMode: native` with `ipv4NativeRoutingCIDR: 10.69.0.0/16`,
  `autoDirectNodeRoutes: true`, `socketLB.hostNamespaceOnly: true`, `cni.exclusive: true`,
  `ipam.mode: kubernetes`. Service routing is eBPF, not iptables.
- **The VIP**: `CiliumLoadBalancerIPPool home-ops` reserves `10.50.10.60/30`, `.64/27` and `.96/30`;
  `CiliumL2AnnouncementPolicy home-ops` ARP-announces those addresses on `^bond0$`. The Gateway asks for
  `10.50.10.60` with the annotation `lbipam.cilium.io/ips`, so the address is asserted in Git, not negotiated.
- **Devices** are declared as `bond+,eth0` because `net.ifnames=0` in the schematic means the node comes up
  with kernel names, and the bond is created by the machine patch.
- **CRDs** are applied with `crds: CreateReplace` on install and upgrade, because a Cilium bump that changes
  a CRD would otherwise leave stale schemas behind.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Flannel + kube-proxy + MetalLB | Three components instead of one, iptables service routing, and MetalLB's speaker exists only to do what `CiliumL2AnnouncementPolicy` already does. |
| Calico | A fine CNI, but IP advertisement needs BGP on a UniFi switch that does not speak it, or another LB implementation. |
| Cilium with `routingMode: tunnel` | Simpler to reason about, but the LAN would not be able to reach pod IPs directly and every packet pays an encapsulation cost on a single node. |
| Keep kube-proxy and use a hostPort on Envoy | Breaks the moment Envoy moves off the node — and on a single node it means port 80/443 is owned by a pod, with no failover if it is rescheduled. |
| No CNI-managed LB; NodePort only | Hostnames would carry `:31672`, which no certificate and no family member will tolerate. |

## Consequences

- Good: one component to upgrade, no iptables chains to reason about, a real LAN VIP, and NetworkPolicy
  available (even if only used in four places today). Pod IPs being routable from the LAN is a debugging
  luxury.
- Bad / cost: Cilium sits in the critical path of everything, including its own upgrade — on a single node a
  bad Cilium release means the API server, the gateway and every service are unreachable at once, and the
  only way back in is the Talos API (`talosctl`), not Kubernetes. There is no second CNI to fall back to,
  which is deliberate and unforgiving. The `10.50.10.60/30` pool also hands the LAN three extra addresses
  (`.61`–`.63`) that the DHCP server does not know are reserved.
- Reversible? Only by re-bootstrapping the CNI: `talosctl` back to Flannel/kube-proxy and a re-implementation
  of the load balancer. Practically a rebuild, not a rollback.
- Blast radius: the whole cluster. This is the second most dangerous component after the OS itself.
