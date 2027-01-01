# ADR-0012 — kube-prometheus-stack for metrics, Gatus and ntfy for uptime

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18, Gatus since 2026-12-24)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/infrastructure/monitoring/`, `kubernetes/infrastructure/monitoring-config/`, `kubernetes/apps/gatus/`

## Context

A single node with no HA (ADR-0002) means monitoring is how you find out that a backup stopped, a certificate is
about to expire or a volume is filling up before it becomes data loss. Two different questions are being asked:
*is the platform healthy* (metrics, trends, "which volume is growing") and *is the service answering right now*
(synthetic checks from outside the pod). They have different failure modes and different tolerances for a
missing datapoint.

## Decision

**Two layers, each doing one job**: `kube-prometheus-stack` (metrics, rules, dashboards, Alertmanager) in the
`monitoring` namespace, and **Gatus** (synthetic HTTP/TCP checks) in its own namespace. Both alert through
**ntfy**.

How it is wired:

- **kube-prometheus-stack 96.9.5** with Prometheus (30 days retention, `retentionSize: 20GB` inside a 25 GiB PVC,
  30s scrape and evaluation), Alertmanager (120h retention, 2 GiB), Grafana (5 GiB, `existingSecret` for admin).
  All three on Longhorn, single replica, memory limits set.
- **Control-plane scrapers are switched off** — `kubeProxy` (kube-proxy does not exist, ADR-0003),
  `kubeControllerManager`, `kubeScheduler`, `kubeEtcd` — because Talos does not expose those endpoints. Kubelet,
  node-exporter, kube-state-metrics and coredns are scraped.
- **`monitoring-config` is a separate Kustomization** (`dependsOn: monitoring`) so the CRDs it uses exist first:
  `PodMonitor` for Paperless, Flux and cert-manager, a `ServiceMonitor` for Longhorn, a NetworkPolicy allowing
  Longhorn's metric port, and two `PrometheusRule` sets — platform (certificate not ready/expiring, Longhorn disk
  health and 80% usage) and backup (target unavailable, backup failed, no backup in 48h, rclone gateway down).
- **Gatus** holds its configuration in a `ConfigMap` (`kubernetes/apps/gatus/configmap.yaml`), stores results in
  SQLite on a 1 GiB PVC, and alerts to ntfy with `failure-threshold: 3` and `success-threshold: 2` so a single
  blip does not page anyone. It is the only thing that checks the *user-visible* path (hostname, TLS certificate
  expiry, HTTP status) rather than an internal metric.
- **Alertmanager → ntfy** is configured in a Doppler-templated `alertmanager.yaml` (ADR-0008); the `Watchdog` and
  `InfoInhibitor` alerts are routed to a null receiver, and critical alerts inhibit warnings.
- **Grafana** is reachable at `monitoring.nikolov.fyi` on the internal gateway; the Longhorn UI is not routed at
  all.

## Alternatives considered

| Option | Why not |
| --- | --- |
| VictoriaMetrics + vmagent, or Mimir | Leaner and faster than Prometheus on a small node, but the whole ecosystem of dashboards, rules and `PrometheusRule` CRDs assumes Prometheus's scraping model; kube-prometheus-stack is one chart that already wires it. |
| Loki for logs | Would close a real gap (there is no log aggregation; debugging is `kubectl logs`), but doubles the storage and memory bill on a 32 GiB node with 25 GiB already promised to Prometheus. |
| Uptime Kuma instead of Gatus | A UI-first tool with a configuration database; Gatus's checks live in a ConfigMap, which means they are in Git. |
| Gatus only, no metrics | Cannot answer "how full is the disk" or "is the backup stale" — the two questions that actually precede data loss. |
| Alertmanager only, no Gatus | Alertmanager cannot tell you a hostname stopped answering; nothing in Prometheus probes `https://paperless.nikolov.fyi` end to end. |
| Grafana Cloud / hosted monitoring | Sends internal metadata off-site and adds a WAN dependency, for a cluster that is deliberately LAN-only. |

## Consequences

- Good: two clear questions, two clear answers, both alerting into the same phone notification; the platform rules
  that matter here (certificate expiry, Longhorn disk, backup staleness) are committed rather than clicked; adding
  an app to monitoring is a `PodMonitor` or a Gatus endpoint.
- Bad / cost: Prometheus is the largest single consumer on the node (25 GiB of volume, a 1 GiB memory limit) and the
  first thing to evict when the data disk fills. No logs, so a crash loop is diagnosed from `kubectl describe`
  only. Two alerting paths with two different notions of severity, both terminating in the **public** ntfy.sh
  service — the topic name is the only secret, and alert text carries internal hostnames and volumes. Control-plane
  metrics (etcd, scheduler, controller-manager) are absent, so a control-plane problem shows up only as
  `Kustomization` failures or a missing node.
- Reversible? Yes, per layer; removing either leaves the other working.
- Blast radius: read-only. Monitoring cannot break an app, but its *absence* removes the early warning that this
  single-node estate depends on.
