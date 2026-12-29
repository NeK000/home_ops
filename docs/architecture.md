# Architecture

One physical machine runs everything. Talos boots it, Cilium gives it a network, Longhorn gives it
disks, and Flux walks the Git repository into it.

```mermaid
flowchart TB
    subgraph freyja["freyja — 10.50.10.162 · 8 cores · 32 GiB"]
        subgraph talos["Talos Linux v1.14.8"]
            API["kube-apiserver v1.37.4
single control-plane"]
            subgraph net["kube-system"]
                CIL["Cilium v1.20.5
eBPF · kube-proxy replacement · LB IPAM"]
            end
            subgraph plat["platform namespaces"]
                ESO["external-secrets v3.0.0
← Doppler"]
                CM["cert-manager v1.22.0
← Let's Encrypt via Cloudflare"]
                EG["envoy-gateway v1.10.1
VIP 10.50.10.60"]
                LH["longhorn v1.13.1
500 GB NVMe"]
                CNPG["cloudnative-pg
PostgreSQL 18"]
                MON["kube-prometheus-stack 96.8.1"]
            end
            subgraph apps["application namespaces"]
                A1["actual · karakeep · nextcloud"]
                A2["openwebui · paperless · searxng"]
                A3["teslamate · vikunja · homepage"]
                A4["gatus · ha-mcp · training · docs · tools"]
            end
        end
    end
    GIT[("GitHub
NeK000/home_ops")] -->|poll 1m| FLUX["Flux controllers"]
    FLUX --> API
    LH -->|S3 via rclone| PCLOUD[("pCloud
encrypted remote")]
    EG --> LAN["LAN 10.50.10.0/24"]
    apps --> EG
```

## Component inventory

| Component | Version | Namespace | Managed as |
| --- | --- | --- | --- |
| Talos Linux | v1.14.8 | — | `talos/` (manual) |
| Kubernetes | v1.37.4, containerd 2.3.8 | — | Talos upgrade (manual) |
| Cilium | 1.20.5 | `kube-system` | HelmRelease + OCIRepository, `kubernetes/apps/kube-system/cilium` |
| Flux | source/kustomize 1.10.3, helm 1.7.3, notification 1.10.2 | `flux-system` | `gotk-components.yaml` generated at bootstrap |
| Envoy Gateway | 1.10.1 | `envoy-gateway-system`, `network` | HelmRelease + OCIRepository |
| cert-manager | 1.22.0 | `cert-manager` | HelmRelease |
| External Secrets | 3.0.0 | `external-secrets` | HelmRelease |
| Longhorn | 1.13.1 | `longhorn-system` | HelmRelease |
| CloudNativePG | operator 0.30.0, PostgreSQL 18.7 images | `cnpg-system` | HelmRelease + OCIRepository |
| kube-prometheus-stack | 96.8.1 | `monitoring` | HelmRelease (HelmRepository) |
| bjw-s app-template | 5.4.0 | chart pulled into `flux-system` | OCIRepository in `kubernetes/infrastructure/app-template` |

## Reconciliation flow

1. `GitRepository flux-system` polls `main` every minute.
2. `Kustomization flux-system` applies `clusters/home-ops/flux-system` — the file that lists every
   other Kustomization.
3. `Kustomization cilium` runs first; `infrastructure` `dependsOn` it; every application
   Kustomization `dependsOn` `infrastructure`.
4. `infrastructure` applies `kubernetes/infrastructure` in one pass: namespaces, CRDs, operators,
   storage class, gateway, certs, monitoring.
5. Each application Kustomization applies `kubernetes/apps/<app>`: an `ExternalSecret` (if needed),
   a HelmRelease on app-template, and for a few apps plain `Deployment`/`Service`/`Pvc` manifests.
6. `prune: true` everywhere — deleting a file deletes the object. `wait: true` means a failing
   dependency blocks its dependants instead of racing.

Nothing in this flow validates manifests before they land. A malformed object simply makes its
Kustomization go `False`.

## Namespaces

`cilium-secrets`, `kube-system`, `flux-system`, `cert-manager`, `external-secrets`, `cnpg-system`,
`envoy-gateway-system`, `longhorn-system`, `monitoring`, `network`, `backup`, `default`, plus one
per application: `actual`, `docs`, `gatus`, `ha-mcp`, `homepage`, `karakeep`, `nextcloud`,
`openwebui`, `paperless`, `searxng`, `teslamate`, `tools`, `training`, `vikunja`.

All application namespaces are declared in `kubernetes/infrastructure/namespaces/namespaces.yaml`;
`cilium-secrets` and `cnpg-system` are created by their own operators at runtime.

## Resource shape

- 80 pods, 26 persistent volumes, one node. Everything is single-replica by design.
- Memory limits are set on every container; CPU limits are not (requests only).
- Stateful workloads use `strategy: Recreate` so a new pod never fights the old one for its PVC.
- Prometheus keeps 30 days of metrics (25 GiB PVC); Alertmanager 120h (2 GiB); Grafana 5 GiB.

## What is deliberately absent

| Missing | Why |
| --- | --- |
| High availability | one machine — replicas would not survive the failure they protect against |
| A mesh or network policies everywhere | NetworkPolicies cover only `flux-system` and `longhorn-system` (shipped by their charts), the rclone gateway, and scraping of Longhorn metrics; application namespaces have none |
| CI | reviewed-by-hand manifests; Flux is the first thing that ever parses them |
| Multi-cluster tooling | one cluster, one Flux, no fleet layer |
