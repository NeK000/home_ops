# Architecture decision records

One file per decision, `ADR-<4-digit>-<kebab-slug>.md`, numbered in the order the decision was made —
platform decisions first, because everything after them depends on them. An ADR is not edited after
acceptance except for its `Status` line; a changed decision is a new ADR that supersedes it.

An ADR names a version only as evidence (the upstream release that removes a feature, two values that
disagreed on the day of review). It never records what the estate is running today — those numbers
went stale within days and are now removed from the pages and the ADRs alike
([ADR-0019](ADR-0019-docs-record-shape-not-versions.md)); ask the manifests or the cluster instead.

| ADR | Title | Status |
| --- | --- | --- |
| [0001](ADR-0001-talos-linux-node-os.md) | Talos Linux as the operating system of the node | accepted |
| [0002](ADR-0002-single-node-cluster.md) | One machine, one node: availability comes from backups, not replicas | accepted |
| [0003](ADR-0003-cilium-only-cni.md) | Cilium as the only CNI, replacing kube-proxy and MetalLB | accepted |
| [0004](ADR-0004-flux-only-delivery.md) | Flux as the only path from Git to the cluster | accepted |
| [0005](ADR-0005-one-app-one-namespace-one-kustomization.md) | One namespace, one Kustomization and one directory per app, on bjw-s app-template | accepted |
| [0006](ADR-0006-internal-envoy-gateway.md) | Internal-only ingress on one Envoy Gateway and a LAN address | accepted |
| [0007](ADR-0007-wildcard-tls-and-hostnames.md) | One wildcard certificate and two hostnames per application | accepted |
| [0008](ADR-0008-doppler-external-secrets.md) | Secrets in Doppler, delivered as ExternalSecrets | accepted |
| [0009](ADR-0009-longhorn-single-replica.md) | Longhorn on a dedicated NVMe as the only StorageClass | accepted |
| [0010](ADR-0010-longhorn-backups-to-pcloud.md) | Nightly Longhorn backups to pCloud through an in-cluster rclone S3 gateway | accepted |
| [0011](ADR-0011-cloudnativepg-per-app.md) | CloudNativePG, one cluster per application | accepted |
| [0012](ADR-0012-observability-two-layers.md) | Metrics with kube-prometheus-stack, uptime with Gatus, both to ntfy | accepted |
| [0013](ADR-0013-renovate-reviewed-updates.md) | Dependency updates arrive as reviewed Renovate pull requests | accepted |
| [0014](ADR-0014-apps-in-cluster-not-docker-host.md) | Applications live in the cluster, not on the Fenrir Docker host | accepted |
| [0015](ADR-0015-mealie-recipe-store.md) | Mealie as the household recipe store, consumed by Ratatouille over its REST API | proposed |
| [0016](ADR-0016-logical-database-backups.md) | Logical, restorable backups for every Postgres cluster | proposed |
| [0017](ADR-0017-longhorn-backups-to-the-nas.md) | Longhorn backups go to the NAS over NFS; pCloud stays the offsite copy | proposed |
| [0018](ADR-0018-flux-failures-reach-ntfy.md) | Reconciler failures reach ntfy through Alertmanager, with a metrics backstop | proposed |
| [0019](ADR-0019-docs-record-shape-not-versions.md) | Documentation records shape, not versions | proposed |
| [0020](ADR-0020-talos-hardening-back-on.md) | Talos hardening back on, SELinux later, gvisor dropped (amends ADR-0001) | proposed |
| [0021](ADR-0021-one-public-door.md) | One public door: `pub-llm` through a Cloudflare Tunnel behind Access | proposed |
| [0022](ADR-0022-network-policies-per-namespace.md) | Ingress default-deny and an allow list in every application namespace | proposed |
| [0023](ADR-0023-homebox-inventory.md) | Homebox as the household ingredient inventory | proposed |
