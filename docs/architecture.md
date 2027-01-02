# Architecture

One physical machine runs everything. Talos boots it, Cilium gives it a network, Longhorn gives it
disks, and Flux walks the Git repository into it.

![Architecture of the freyja cluster](img/architecture.svg)

The diagram is a committed SVG; its Mermaid source is
[`diagrams/architecture.mmd`](diagrams/architecture.mmd). Regenerate it after changing the source:

```sh
npx @mermaid-js/mermaid-cli@11 -i docs/diagrams/architecture.mmd \
  -o docs/img/architecture.svg -c <(echo '{"flowchart":{"htmlLabels":false}}') -b "#ffffff"
```

## Component inventory

| Component | Namespace | Managed as |
| --- | --- | --- |
| Talos Linux | — | `talos/` (manual) |
| Kubernetes | — | Talos upgrade (manual) |
| Cilium | `kube-system` | HelmRelease + OCIRepository, `kubernetes/apps/kube-system/cilium` |
| Flux | `flux-system` | `gotk-components.yaml` generated at bootstrap |
| Envoy Gateway | `envoy-gateway-system`, `network` | HelmRelease + OCIRepository |
| cert-manager | `cert-manager` | HelmRelease |
| External Secrets | `external-secrets` | HelmRelease |
| Longhorn | `longhorn-system` | HelmRelease |
| CloudNativePG | `cnpg-system` | HelmRelease + OCIRepository |
| kube-prometheus-stack | `monitoring` | HelmRelease (HelmRepository) |
| bjw-s app-template | chart pulled into `flux-system` | OCIRepository in `kubernetes/infrastructure/app-template` |

Versions are not listed here on purpose (ADR-0019); the pins live in the manifests above, and

```sh
kubectl get helmrelease -A && kubectl -n flux-system get ocirepository && kubectl get node freyja
```

prints what is actually running.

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
per application: `actual`, `buzz`, `docs`, `gatus`, `ha-mcp`, `homepage`, `karakeep`, `mealie`,
`nextcloud`, `openwebui`, `paperless`, `searxng`, `teslamate`, `tools`, `training`, `vikunja`.

All application and platform namespaces are declared in
`kubernetes/infrastructure/namespaces/namespaces.yaml`, including `cnpg-system`; `cilium-secrets`,
`flux-system`, `default` and the `kube-*` namespaces are created by their own installers or by
Kubernetes, not by this file.

## Resource shape

- One node holds every pod and volume in the estate; count them with `kubectl get pods -A` and
  `kubectl get pvc -A` rather than from a number in this page. Everything is single-replica by design.
- Memory limits are set on every container; CPU limits are not (requests only).
- Stateful workloads use `strategy: Recreate` so a new pod never fights the old one for its PVC.
- Prometheus keeps 30 days of metrics (25 GiB PVC); Alertmanager 120h (2 GiB); Grafana 5 GiB.

## What is deliberately absent

| Missing | Why |
| --- | --- |
| High availability | one machine — replicas would not survive the failure they protect against |
| A mesh or network policies everywhere | Today NetworkPolicies cover only `flux-system`, `longhorn-system`, the rclone gateway and scraping of Longhorn metrics; application namespaces have none (ADR-0022 proposes to close that) |
| CI | reviewed-by-hand manifests; Flux is the first thing that ever parses them |
| Multi-cluster tooling | one cluster, one Flux, no fleet layer |
