# ADR-0018 — Every reconciler failure reaches ntfy, through Alertmanager

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Nikolay (request), Ada (proposal)
- Task: (to be written when the ADR is agreed)
- Network: none — no hostname; in-cluster `http://monitoring-kube-prometheus-alertmanager.monitoring.svc.cluster.local:9093`, existing egress to ntfy.sh
- Evidence: `kubernetes/infrastructure/monitoring/externalsecret-alertmanager.yaml`, `kubernetes/apps/gatus/configmap.yaml`, `kubernetes/infrastructure/monitoring-config/podmonitor-flux.yaml`

## Context

Alerts do reach ntfy today — two of the three paths do:

- **Prometheus → Alertmanager → ntfy.** `router-config` in the `alertmanager-config` ExternalSecret
  routes everything to the `ntfy` webhook receiver, `send_resolved: true`, `repeat_interval: 4h`,
  with a `null` receiver for `Watchdog|InfoInhibitor`. The URL is built from Doppler
  `ALERTMANAGER_NTFY_URL` (a topic name becomes `https://ntfy.sh/<topic>`).
- **Gatus → ntfy direct.** `alerting.ntfy` in `kubernetes/apps/gatus/configmap.yaml`, topic from
  `${GATUS_NTFY_TOPIC}`, `failure-threshold: 3`, per-endpoint alerts, ~30 endpoints.
- **Flux → nothing.** `kubectl get alerts,providers -A` returns *No resources found*.
  `notification-controller` is running and `podmonitor-flux` scrapes every Flux pod's `/metrics`,
  but no `PrometheusRule` consumes `gotk_*`. So a `Kustomization` that goes `False` — a YAML error,
  a missing Doppler key, an image that will not pull — is invisible until someone runs
  `kubectl get ks`. The cluster can sit half-reconciled for days without a notification.

That is the gap: the notification plumbing exists and is proven; the one producer that knows about
every object in the estate is not plugged into it.

## Decision

Route **Flux notifications into Alertmanager**, not into ntfy directly, and add a **backstop rule on
Flux's own metrics** so the alert still fires if the notification objects are wrong.

How it is wired:

- **One `Provider`** in `flux-system`, `type: alertmanager`, address
  `http://monitoring-kube-prometheus-alertmanager.monitoring.svc.cluster.local:9093` — Flux appends
  `/api/v2/alerts`. This keeps a single delivery path (Alertmanager's `ntfy` receiver) so dedupe,
  inhibition, `send_resolved`, grouping and silences work the same for Flux events as for Prometheus
  alerts. Flux has no `ntfy` provider type; `generic` would post JSON bodies straight to ntfy and
  bypass all of that.
- **Two `Alert` objects** in `flux-system`, `eventSeverity: error`:
  `flux-reconcile` covering `Kustomization`, `HelmRelease` and `GitRepository` in all namespaces
  (`eventSources` with `matchLabels: {}` and no `name`), and that is it — one object, not one per
  app, so a new app needs no alert entry.
- **A `PrometheusRule` backstop** in `monitoring-config/prometheusrule-platform.yaml`:
  `FluxReconcileNotReady` = `gotk_reconcile_condition{type="Ready",status="False"} == 1` for 30m, and
  `FluxNotificationBroken` = `absent(alertmanager_notifications_total{integration="webhook"})` —
  the second one is the alert that says "the path you are relying on is not delivering".
- **A heartbeat from the other direction**: a Gatus endpoint on
  `http://monitoring-kube-prometheus-alertmanager.monitoring.svc.cluster.local:9093/-/ready`, because
  Gatus posts to ntfy itself and therefore survives an Alertmanager outage.
- **Files**: `kubernetes/infrastructure/notification/` (new: `provider.yaml`, `alert.yaml`,
  `kustomization.yaml`) applied by the `infrastructure` Kustomization, plus the rule file above.

## Alternatives considered

| Option | Why not |
| --- | --- |
| `Provider` type `generic` straight to `https://ntfy.sh/<topic>` | Fewest moving parts, but ntfy renders the raw Flux event JSON, there is no resolve message, no dedupe across four controllers, and no silence — the channel becomes noise and gets ignored. |
| Prometheus rules only, no Flux `Alert`/`Provider` | Cheaper (no new objects) and it is kept as the backstop, but it inherits a 30 s scrape and a 30 m `for:` delay, and it cannot see events that never reach a metric (a source fetch failure before reconcile). |
| Watch each Kustomization with Gatus HTTP checks | Gatus checks URLs, not Kubernetes objects; it would catch a dead app but not a `False` HelmRelease whose pod is still serving. |
| Email instead of ntfy | A second channel to maintain, and the phone already has ntfy for the two paths that work. |
| Nothing — "I check `kubectl get ks` daily" | That is the current state, and it relies on a person noticing; the review found the whole estate one silent `False` away from drift. |

## Consequences

- Good: one notification path for platform alerts, app events and reconciler errors; group/silence
  behaviour is shared; the backstop rule catches a broken `Provider` rather than trusting it; a new
  app is covered without touching the alert.
- Bad / cost: Flux events become Alertmanager alerts, so their `alertname`/labels are generated and
  less obvious in ntfy than a purpose-built message; Alertmanager becomes a single point of failure
  for *all* notifications (mitigated only by the Gatus heartbeat); the `FluxNotificationBroken` rule
  needs `alertmanager_notifications_total` to be scraped, which it is today but is now a dependency.
- Reversible? Yes — delete two objects and the rule; nothing depends on them.
- Blast radius: alerting only. The failure mode of getting this wrong is silence, which is why the
  backstop and the heartbeat are part of the decision rather than a follow-up.
