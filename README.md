<div align="center">

# Home Operations Repository

![License](https://img.shields.io/github/license/NeK000/home_ops?color=blue&style=flat-square&v=1)
![GitHub last commit](https://img.shields.io/github/last-commit/NeK000/home_ops?style=flat-square&v=1)

</div>

## 🤔 What is this?

A single-node Talos Linux Kubernetes cluster (`freyja`) running the services my family and I
actually use, managed entirely from this repository with Flux. The CNI, ingress, storage, TLS,
secrets, databases and every application are defined here and reconciled continuously.

Two things live outside Git on purpose:

- **secret values** — stored in Doppler and pulled in by External Secrets Operator;
- **machine configuration** — the Talos patch and installer schematic in `talos/`, applied by hand
  during bootstrap or reinstall.

Everything else in the running cluster can be traced back to a file in this repo.

## ⛵ Cluster at a glance

| Area | What's running |
| --- | --- |
| **OS** | Talos Linux, one control-plane node, Kubernetes on the same image |
| **Networking** | Cilium (eBPF, kube-proxy replacement, LB IPAM) · Envoy Gateway on Gateway API |
| **TLS / DNS** | cert-manager, Let's Encrypt via Cloudflare DNS-01, wildcard `*.nikolov.fyi` |
| **Storage** | Longhorn, single replica, dedicated NVMe, daily volume backups |
| **Databases** | CloudNativePG, one single-instance Postgres cluster per app |
| **Secrets** | External Secrets Operator + Doppler `ClusterSecretStore` |
| **GitOps** | Flux v2 — source, kustomize and helm controllers, bootstrapped once by hand |
| **Observability** | kube-prometheus-stack (Prometheus, Grafana, Alertmanager) · Gatus health checks → ntfy |

Versions are deliberately absent here — see [ADR-0019](docs/adr/proposed/ADR-0019-docs-record-shape-not-versions.md).
Ask the cluster:

```sh
kubectl get node freyja                               # Talos and Kubernetes on the machine
kubectl get helmrelease -A                            # every chart and its version
kubectl -n flux-system get ocirepository              # Cilium, CNPG, Envoy Gateway, app-template
```

### 💾 Hardware

| Device | Role | CPU / RAM | Disks | Network |
| --- | --- | --- | --- | --- |
| **freyja** | Talos control-plane + worker (all workloads) | 8 cores / 32 GiB | 256 GB NVMe (Toshiba THNSN5256GPU7) for Talos and container images, 500 GB NVMe (Kingston SNVS500G) for Longhorn | Intel `e1000e`, `bond0` active-backup, DHCP → `10.50.10.162` |

One machine means no HA: a node failure takes every service down with it. That is an accepted
trade-off, and it is why the backup section below exists.

## 🕸 Networking

- LAN is `10.50.10.0/24` (UniFi). Pods `10.69.0.0/16`, Services `10.96.0.0/16`.
- `kube-proxy` is disabled; Cilium handles service load-balancing and advertises the gateway IP.
- A single internal Gateway `envoy-internal` (`network` namespace) holds the VIP **`10.50.10.60`**;
  Envoy runs with `externalTrafficPolicy: Local`.
- Each app publishes an `HttpRoute` on that gateway with two hostnames — `<app>.nikolov.fyi` and
  `<app>-lan.nikolov.fyi` — plus a companion route that 301-redirects HTTP to HTTPS.
- TLS is one wildcard certificate (`wildcard-nikolov-fyi`) issued over DNS-01 through Cloudflare.
- Ingress for the cluster is the internal VIP. Exactly one name in the estate is reachable from the
  internet — `pub-llm.nikolov.fyi`, through a Cloudflare Tunnel with an Access identity gate
  ([ADR-0021](docs/adr/proposed/ADR-0021-one-public-door.md)); every other name resolves only on the LAN.

## 📂 Repo layout

```sh
📁 clusters/home-ops/flux-system   # Flux entrypoint: GitRepository + one Kustomization per app
📁 kubernetes
├─📁 infrastructure               # platform layer (see below)
└─📁 apps                         # one directory per application
   ├─📁 <app>                     #   HelmRelease on bjw-s/app-template
   ├─📁 kube-system/cilium        #   the CNI itself is managed the same way
   └─📁 tools/<tool>              #   small in-house utilities
📁 talos                          # installer schematic, machine patch, restore helper
   ├─📄 schematic.yaml            #   system extensions + kernel arguments
   ├─📄 patches/freyja.yaml       #   hostname, disks, bonding, subnets
   └─📁 scripts/                  #   restore-longhorn.sh
```

`kubernetes/infrastructure` holds, in dependency order: `namespaces`, `app-template` (the
`OCIRepository` every app references), `cert-manager`, `external-secrets`, `longhorn`,
`cloudnative-pg`, `envoy-gateway`, `network` (GatewayClass, Gateway, wildcard Certificate),
`backup` (rclone S3 gateway), `monitoring`, and `monitoring-config` (PodMonitors, PrometheusRules,
NetworkPolicies).

## 🔄 How a change reaches the cluster

![Flux reconciliation flow](docs/img/reconcile.svg)

_Committed SVG; source in [`docs/diagrams/reconcile.mmd`](docs/diagrams/reconcile.mmd)._

- Every app directory is its own Flux `Kustomization` (10m interval, `prune: true`, `wait: true`),
  wired up in `clusters/home-ops/flux-system/kustomization.yaml`.
- `infrastructure` `dependsOn` `cilium`; the app Kustomizations `dependsOn` `infrastructure`, so
  namespaces, CRDs, storage classes and the gateway exist before an app is applied.
- Charts come from `HelmRepository` or `OCIRepository`; app-template is pulled as an OCI artifact
  and pinned by tag. HelmReleases install with unlimited retries and roll back after 3 failed
  upgrades.
- There is **no CI**: image tags and chart versions are pinned in Git, and Renovate opens a PR when
  a pinned version has a newer release. Nothing is automerged — every bump is reviewed and merged by
  hand.

## 📱 Applications

| App | Namespace | What it does | Hostnames |
| --- | --- | --- | --- |
| Actual Budget | `actual` | Personal finance / envelope budgeting server | `actual.nikolov.fyi`, `actual-lan.nikolov.fyi` |
| Karakeep | `karakeep` | Bookmarks and read-later, with Meilisearch and headless Chrome | `karakeep.nikolov.fyi`, `karakeep-lan.nikolov.fyi` |
| Nextcloud | `nextcloud` | Files, sync and collaboration (Apache image, Redis, Postgres) | `nextcloud.nikolov.fyi`, `nextcloud-lan.nikolov.fyi` |
| Open WebUI + Ollama | `openwebui` | Local LLM chat UI and inference backend | `llm.nikolov.fyi`, `pub-llm.nikolov.fyi`, `ollama.nikolov.fyi` |
| Paperless-ngx | `paperless` | Document archive with OCR (Tika + Gotenberg, Redis, Postgres) | `paperless.nikolov.fyi`, `paperless-lan.nikolov.fyi` |
| SearXNG | `searxng` | Self-hosted meta search | `searxng-lan.nikolov.fyi` |
| TeslaMate | `teslamate` | Tesla telemetry, Grafana dashboards, ABRP bridge, Postgres | `teslamate.nikolov.fyi`, `teslamate-grafana.nikolov.fyi` (+ `-lan`) |
| Vikunja | `vikunja` | Task and project management | `task.nikolov.fyi`, `vikunja-lan.nikolov.fyi` |
| Homepage | `homepage` | Dashboard for everything above | `homepage.nikolov.fyi`, `homepage-lan.nikolov.fyi` |
| Gatus | `gatus` | Endpoint health checks, alerts via ntfy | `gatus.nikolov.fyi`, `gatus-lan.nikolov.fyi` |
| ha-mcp | `ha-mcp` | MCP server for Home Assistant | `ha-mcp-lan.nikolov.fyi` |
| Training | `training` | Self-built app, image from the local Forgejo registry | `training.nikolov.fyi`, `training-lan.nikolov.fyi` |
| Docs | `docs` | nginx serving the static documentation site from a PVC | `docs.nikolov.fyi`, `docs-lan.nikolov.fyi` |
| it-tools | `tools` | Developer utility collection | `it-tools.nikolov.fyi` |
| LibreSpeed | `tools` | LAN speed test | `speedtest.nikolov.fyi` |
| Stirling PDF | `tools` | PDF manipulation | `pdf.nikolov.fyi` |
| Grafana | `monitoring` | Metrics dashboards | `monitoring.nikolov.fyi` |

## 🔐 Secrets

Nothing secret is committed — no SOPS, no age key, no sealed secret in Git.

```
Doppler (project home-ops / prd)
   └── ClusterSecretStore "doppler" (external-secrets ns, token from Secret "doppler-token")
         └── ExternalSecret per namespace → plain Secret consumed by the workload
```

ExternalSecrets use `creationPolicy: Owner` and the v2 template engine; some assemble compound
config files (the rclone config, for example, is built from six Doppler keys). Refresh interval is
1h unless a resource overrides it.

## 💾 Storage and backups

- `longhorn` is the default StorageClass; volumes are `ReadWriteOnce` on
  `/var/mnt/longhorn` (the dedicated Kingston NVMe), single replica, expansion allowed.
- A `RecurringJob` named `daily-backup` runs at **00:30** with `task: backup`, age-based retention
  of **720h (30 days)**, a full backup every 7th run and concurrency 2. It is attached to every
  volume through Longhorn's default recurring-job selector (`daily-backup`, `isGroup: false`).
- The backup target is `s3://longhorn@us-east-1/`, served by the in-cluster **rclone S3 gateway**
  (`backup` namespace, `rclone serve s3`), which proxies to a pCloud remote wrapped in a `crypt`
  remote (`pcloud-crypt`). Credentials and the crypt password come from Doppler.
- Restores are done with `talos/scripts/restore-longhorn.sh`, which rebuilds missing Longhorn
  `Volume` CRs from their latest completed backup. It prints the plan and changes nothing unless
  `--yes` is passed; you can restrict it to named volumes.
- CloudNativePG clusters are single-instance with Longhorn-backed storage and no Barman object
  store, so database durability today means "the volume backup contains a consistent-enough
  filesystem". Logical dumps are not automated yet — [ADR-0016](docs/adr/proposed/ADR-0016-logical-database-backups.md)
  is the proposed shape (Barman Cloud plugin, nightly base backup, continuous WAL).

## 🧱 Talos machine configuration

`talos/schematic.yaml` (built into a factory installer image) adds the `i915`, `intel-ucode`,
`gvisor`, `iscsi-tools`, `util-linux-tools` and `nvme-cli` extensions and sets kernel arguments
for IOMMU passthrough and a low-latency profile.

`talos/patches/freyja.yaml` pins:

| Patch | Effect |
| --- | --- |
| `HostnameConfig` | fixed hostname `freyja` |
| `UnattendedInstallConfig` | installs to the Toshiba NVMe by disk model, `wipe: false` |
| `LinkAliasConfig` + `BondConfig` | `bond0` in active-backup mode over the `e1000e` NICs |
| `DHCPv4Config` | addressing from the LAN DHCP server |
| `KubeNetworkConfig` | pod `10.69.0.0/16`, service `10.96.0.0/16` |
| `KubeProxyConfig` | disabled (Cilium replaces it) |
| `KubeFlannelCNIConfig` | deleted |
| `UserVolumeConfig` | Longhorn data volume on the Kingston NVMe, auto-growing |

Talos and Kubernetes upgrades are manual and out-of-band; this repo records the desired end state,
not the upgrade process.

## 🚑 Recovering the cluster

1. Reinstall Talos from the factory image for the schematic, applying `talos/patches/freyja.yaml`.
2. Restore the git repository — Flux reconciles everything from `main` within a minute of the
   `GitRepository` existing.
3. Recreate Longhorn volumes with `talos/scripts/restore-longhorn.sh` (dry run first; check the
   printed plan against `kubectl get backups.longhorn.io -n longhorn-system`).
4. PVCs re-bind to the restored volumes and the workloads that were waiting on them start.

## 📚 Documentation

The README is the front door; the detail lives in [`docs/`](docs/index.md):

| Page | Contents |
| --- | --- |
| [Architecture](docs/architecture.md) | component map, reconciliation flow, namespaces |
| [Networking](docs/networking.md) | address plan, gateway, hostname convention, TLS, failure modes |
| [Storage and backups](docs/storage-and-backups.md) | Longhorn, the rclone/pCloud backup chain, restore script |
| [Secrets](docs/secrets.md) | Doppler → ExternalSecret flow, adding and rotating secrets |
| [Applications](docs/applications.md) | every app: images, ports, storage, databases, hostnames |
| [Adding an application](docs/adding-an-application.md) | the eight-step recipe and a HelmRelease skeleton |
| [Operations](docs/operations.md) | routine checks, forced reconciles, restarts, troubleshooting |
| [Talos](docs/talos.md) | schematic, machine patch, upgrades, reinstalls |
| [Maintainability](docs/maintainability.md) | keeping third-party dependencies current: cadence, audit commands, exit paths |

## 🧭 Conventions

- Conventional Commits (`feat(app): ...`, `fix(app): ...`), one logical change per commit.
- `main` is protected: work happens on a branch, lands through a pull request.
- Every application is a bjw-s `app-template` HelmRelease with the same skeleton: `controllers`,
  `service`, `route`, `persistence`, resource requests and memory limits, non-automounted service
  account tokens, `Recreate` for stateful apps.
- One namespace per app, defined centrally in `kubernetes/infrastructure/namespaces/namespaces.yaml`
  — plus `cnpg-system` and `cilium-secrets` created by their operators.
- Secrets only ever arrive as `ExternalSecret`; a literal `stringData` in a manifest is a bug.
- Hand-written manifests only: no generated Helm output, no vendored charts, no kustomize plugins.
  The repository is the source of truth and the README is the front door.

## 🧹 Known gaps

- Single node — no control-plane or storage redundancy; every restart is an outage.
- No CI: manifests are only validated by Flux applying them.
- Renovate runs from a GitHub Action and opens PRs, but nothing gates a PR — a bad bump is only
  caught by reading the diff.
- The `docs` site is served from a PVC filled by hand; nothing in this repo builds or updates it.
- The Gatus config still carries comments describing the pre-Kubernetes host/VM topology.
- Logical database backups (pg_dump/Barman) are missing for all five CloudNativePG clusters —
  proposed in [ADR-0016](docs/adr/proposed/ADR-0016-logical-database-backups.md).
- The Longhorn backup target is offsite-only and nothing reads it back; moving it to the NAS and
  rehearsing a restore is proposed in [ADR-0017](docs/adr/proposed/ADR-0017-longhorn-backups-to-the-nas.md).
- A Flux failure is silent: no `Alert`/`Provider` object exists, so a `Kustomization` that goes
  `False` notifies nobody — [ADR-0018](docs/adr/proposed/ADR-0018-flux-failures-reach-ntfy.md).

## 🔏 License

See [LICENSE](LICENSE).
