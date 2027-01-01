# ADR-0014 — Applications live in the cluster, not on the Fenrir Docker host

- Status: accepted (migration incomplete — see consequences)
- Date: 2027-01-01 (recorded retrospectively; stated in the repository since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/apps/`, `docs/applications.md`, `kubernetes/apps/gatus/configmap.yaml`, `kubernetes/apps/homepage/externalsecret.yaml`

## Context

The estate grew up on a Docker host (`fenrir`, `10.50.10.160`) with Compose stacks, and the Kubernetes cluster
(`freyja`) was built to replace it. Two ways of running a service means two backup stories, two ways to expose a
hostname, two places to look when something is down, and a service that can only be fixed by SSH. Every decision
recorded before this one — Flux (ADR-0004), the app structure (ADR-0005), the gateway (ADR-0006), backups (ADR-0010) —
only pays off for workloads that actually live in the cluster.

## Decision

**A service belongs in `kubernetes/apps/<app>/` and nowhere else.** `fenrir`'s Compose stacks are being retired; new
services are not added to it, and existing ones move into the cluster as they are touched.

How this is expressed:

- The cluster is the only runtime with a GitOps path, a namespace, a route on the internal gateway, a Longhorn volume,
  a backup job, a Gatus endpoint and a Grafana presence — the complete set of things the estate now expects of a
  service.
- The repository's own ADRs take this as a constraint: both app-level ADRs reject "deploy it as another Fenrir Docker
  stack" explicitly (ADR-0015 and the proposed Homebox ADR), and `docs/adding-an-application.md` has no Docker path
  at all.
- **The migration is not finished.** Five applications still run on `fenrir` behind its Traefik — `beszel`, `dozzle`,
  `immich`, `forgejo` and `defectdojo` — plus the host's own SSH check; they are exactly the `FENRIR` group in
  `kubernetes/apps/gatus/configmap.yaml`, monitored there on purpose so a live app is never unmonitored. A Gatus
  endpoint retires in the same change that migrates its service, never before. Homepage's ExternalSecret now
  references only keys a widget actually reads — it went from eight to five — and `HOMEPAGE_VAR_PROXMOX_API_TOKEN_*`
  stays only while the Proxmox `odin` widget is still in the dashboard config on its PVC: that host is gone, so the
  widget and the two keys have to be removed together.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Keep Fenrir as a Docker host for "simple" services | Two runtimes means the simple services are the ones without backups, without GitOps and without monitoring — and they rot silently, which is how this ADR came to exist. |
| Run the same Compose stacks as Pods via `kompose` | Generated manifests in Git, which the repository's conventions forbid, and Compose semantics (ordering, volumes) do not survive the translation. |
| Move everything to a single Docker host and drop Kubernetes | Cheaper in memory, but gives up declarative desired state, rollout safety, per-app isolation and the CNI/gateway/backup integration the estate now depends on. |
| Leave it undecided; migrate opportunistically | That is how it drifted for a month: a Gatus config still checking an SSH port and a dashboard holding API keys for services that no longer exist. |

## Consequences

- Good: one runtime, one backup chain, one gateway, one place to read what is deployed; a service cannot quietly exist
  without monitoring or persistence, because the shape forces both.
- Bad / cost: the cluster now carries every workload on one node (ADR-0002), so consolidation concentrates risk rather
  than diversifying it. Host-level services that were trivially a `docker run` (a dashboard widget, a Beszel agent)
  need a namespace, a manifest and a route before they can exist. The half-migrated state is a live liability: Gatus
  alarms on a host that is being retired, and Homepage asks Doppler for credentials nobody uses — a broken key in
  Doppler would fail the whole `homepage` ExternalSecret and take the dashboard's pod with it.
- Reversible? Yes, per service — but reversing the *architecture* would undo ADRs 0004–0010.
- Blast radius: this decision is what makes every other blast radius shared. It also means the retirement of `fenrir`
  must be finished deliberately, including removing the stale checks and secrets it left behind.
