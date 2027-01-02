# ADR-0022 — A NetworkPolicy in every application namespace

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Nikolay (request), Ada (proposal)
- Task: (to be written when the ADR is agreed)
- Network: none — no hostname, no certificate, no DNS change; the LB pool narrows to the existing VIP `10.50.10.60/32`, no address moves
- Evidence: `kubectl get networkpolicy -A`, `kubernetes/infrastructure/backup/networkpolicy.yaml`, `kubernetes/infrastructure/monitoring-config/networkpolicy-longhorn-metrics.yaml`, `kubernetes/apps/kube-system/cilium/lb.yaml`

## Context

Cilium can enforce policy, and almost nothing uses it. `kubectl get networkpolicy -A` returns objects
in four places only: `flux-system` (four, shipped by `gotk-components.yaml`), `longhorn-system` (six),
`backup` (the rclone gateway) and `monitoring` (scraping Longhorn). Every application namespace —
`nextcloud`, `paperless`, `mealie`, `buzz`, `vikunja`, `karakeep`, `actual`, `openwebui`, the `tools`
apps — has **none**. Pod-to-pod traffic inside the cluster is therefore unrestricted: any pod that
can resolve a service name can reach any other service, including a database, a MinIO bucket and the
Talos API path through the CNI's host routing.

The "one node, one network" argument is real but it argues for *fewer* policies to maintain, not zero:
the useful control here is not segmentation between machines (there are none) but **deny by default
inside each namespace and name the two or three flows that are legitimate**, so that a compromised or
misconfigured app cannot talk to a database it has no business with.

Related and smaller: `kubernetes/apps/kube-system/cilium/lb.yaml` hands Cilium LB IPAM three blocks —
`10.50.10.60/30`, `10.50.10.64/27`, `10.50.10.96/30` — which is `10.50.10.60–.63`, `.64–.94` and
`.96–.99`. Only `10.50.10.60` is in use, and UniFi's DHCP server does not know those ranges are
reserved, so a lease and a VIP can collide. The pool is 28× larger than the estate.

## Decision

**Every application namespace gets ingress default-deny plus an explicit allow list**, authored in the
app's own directory and applied by that app's Flux Kustomization; and **the LB IP pool shrinks to the
addresses actually used**.

`kubernetes/apps/<app>/networkpolicy.yaml`, listed in the app's `kustomization.yaml`, in this shape:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: <app>
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-gateway
  namespace: <app>
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: envoy-gateway-system}
      ports:
        - {protocol: TCP, port: <app port>}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: <app>
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {}
```

Rules that go with it:

- **Same-namespace is allowed wholesale** — an app, its CNPG cluster, its Redis and its sidecars already
  share a namespace and a trust boundary; splitting them is per-pod policy that nobody maintains.
- **Add `allow-cnpg-operator`** (`from: namespaceSelector cnpg-system`, ports 8000 and 5432) in the five
  namespaces that own a `Cluster`; the operator and its instance manager need it.
- **Add `allow-prometheus`** (`from: namespaceSelector monitoring`, the metrics port) wherever a
  `PodMonitor`/`ServiceMonitor` exists — Paperless, CNPG, the Flux controllers.
- **Egress stays unrestricted in phase 1.** Half the estate legitimately talks to the internet
  (SearXNG scraping, Nextcloud app store, TeslaMate/ABRP, Open WebUI to a remote model endpoint), and
  doing ingress first keeps the blast radius of a mistake at one app.
- **Cilium keeps `policyEnforcementMode: default`** — enforce where a policy selects a pod, allow where
  none does — so a namespace added without policies behaves as it does today until its own ADR-shaped
  change lands.
- **The LB pool becomes `10.50.10.60/32`** (the gateway VIP) with the addresses above it reserved in
  UniFi, and `allowFirstLastIPs` dropped since a single-address pool does not need it. A second VIP is a
  new pool entry plus a DHCP reservation, not a `/27`.
- **The recipe carries it**: `docs/adding-an-application.md` gains the policy as a numbered step and a
  checklist item, so a new app cannot land without one.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Nothing — one node, one trust boundary | What we have. It leaves every database, bucket and metrics endpoint reachable from any pod, and it is the cheapest class of control to add while the estate is small. |
| One `CiliumClusterwideNetworkPolicy` with default-deny everywhere plus a shared allow list | One object instead of twenty, but it is Cilium-specific (no portability if the CNI is ever replaced, ADR-0003 is not forever), and a mistake there is cluster-wide rather than one app. |
| Polices in a central `kubernetes/infrastructure/networkpolicies/` directory | Keeps the app directories clean, but splits an app's shape across two trees and makes deleting an app leave a policy behind (`prune` only removes what the Kustomization applied). |
| Full ingress *and* egress deny now, FQDN-based egress later | Correct end state, but egress FQDN policies need a DNS proxy in the path and touch every app at once; a wrong egress rule looks like a slow app, not a blocked one. |
| Keep the wide LB pool | The pool's overlap with DHCP is a latent IP conflict on the one address everything depends on; narrowing it costs one line. |

## Consequences

- Good: a pod can no longer reach another app's database or S3 gateway just by resolving a name; the
  legitimate flows are written down next to the app that needs them; the blast radius of a compromise
  moves from "the cluster" to "the namespace"; the address plan stops overlapping DHCP.
- Bad / cost: one more file per app and a new failure mode — a missing allow looks exactly like a broken
  app (`502` from the gateway, `connection refused` between two services). It is diagnosed in one
  command (`kubectl -n <app> get networkpolicy` and the Cilium policy trace) but it is invisible to
  anyone who has not read this ADR. Egress is still open, so this is not a data-exfiltration control.
- Reversible? Yes: deleting the `default-deny-ingress` object restores today's behaviour for one
  namespace; the pool change is one line and no addresses move.
- Blast radius: one application namespace per mistake, plus the gateway VIP for the pool edit — which is
  why both changes land app-by-app, starting with `vikunja` (single container, one route) as the proven
  template rather than as a big-bang commit.
