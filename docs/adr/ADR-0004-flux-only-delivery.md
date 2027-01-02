# ADR-0004 — Flux is the only path from Git to the cluster

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `clusters/home-ops/flux-system/`, `docs/architecture.md`, `docs/operations.md`

## Context

`main` is protected and the repository is public. The cluster has to be reproducible: from a reinstalled
node and an empty Kubernetes, the estate should come back without anyone typing `kubectl apply`. There is
no staging cluster, no CI and one person reviewing. Whatever delivers manifests has to make a mistake
visible as a status, not as a half-applied state nobody notices.

## Decision

**Flux v2 is the only mechanism** that puts anything into the cluster (the controller versions live in the committed `gotk-components.yaml`). It is bootstrapped once by hand, then reconciles itself from `main`.

How it is wired:

- `GitRepository flux-system` polls `github.com/NeK000/home_ops` branch `main` **every minute** over HTTPS
  with **no `secretRef`** — the repository is public, which is the reason no secret may ever be committed
  (ADR-0008).
- `Kustomization flux-system` applies `clusters/home-ops/flux-system`, whose `kustomization.yaml` is the
  single list of every other Kustomization. A file that is not in that list never runs, no matter what else
  exists in the repo.
- **One Kustomization per app or platform group**, each `interval: 10m`, `prune: true`, `wait: true`,
  `timeout: 5–10m`.
- **Ordering is explicit, not alphabetical**: `cilium` first, `infrastructure` `dependsOn: cilium`, every
  app `dependsOn: infrastructure`, `monitoring-config` and `paperless` (for its `PodMonitor`) `dependsOn:
  monitoring`. `wait: true` means a failing dependency blocks its dependants instead of racing them.
- **HelmReleases** (`interval: 30m–1h`) reference charts either by `chartRef` to an `OCIRepository`
  (app-template, Cilium, CNPG, Envoy Gateway) or by `chart.spec` against a `HelmRepository`
  (cert-manager, external-secrets, Longhorn, kube-prometheus-stack). Installs retry forever
  (`retries: -1`); upgrades `cleanupOnFail: true` and roll back after 3 failures.
- **`prune: true` everywhere**: deleting a file deletes the object. Deleting an app's Flux Kustomization and
  its index entry removes the workloads; the namespace and PVCs stay because data outlives the app that
  wrote it.
- **Flux upgrades itself**: `gotk-components.yaml` is a generated file in Git and Renovate bumps the
  `fluxcd/flux2` version in it (ADR-0013).

## Alternatives considered

| Option | Why not |
| --- | --- |
| Argo CD | A heavier control plane with its own UI, RBAC and SSO, and its own notion of sync waves — for one cluster, one operator and no team. Its Helm support is a wrapper around Helm, whereas Flux's `HelmRelease` is a first-class CRD with the remediation policy in Git. |
| A CI pipeline that runs `kubectl apply` | Puts cluster credentials in a workflow, gives no drift correction and no status object in the cluster; a failed run is a log, not a resource to inspect. |
| Rancher Fleet / Argo CD ApplicationSets | Fleet management for a fleet of one. |
| Manual `kubectl apply` from a workstation | What this repository exists to replace. |
| Flux with a per-directory auto-generated Kustomization | Explicit lists are boring and readable, and a missing entry is a real failure mode that shows up immediately rather than a magic walk that hides what is deployed. |

## Consequences

- Good: the cluster state is `git log`; every object has a `Kustomization` that says whether it applied;
  `prune` makes deletion as declarative as creation; a fresh node needs Flux bootstrapped and nothing else.
- Bad / cost: nothing validates a manifest before Flux applies it — a YAML error or a bad field surfaces as
  `Kustomization: False` in a live cluster, which is the only test suite. One minute after a merge the change
  is real; there is no staging and no canary. Flux failure notifications are **not** wired up (no `Alert` or
  `Provider` objects are authored), so a broken reconcile is only noticed by whatever Gatus still answers
  for, or by a human reading `kubectl get kustomization`. `wait: true` with short timeouts can also make
  `infrastructure` time out while a certificate is still being issued, which reads like a failure but is not.
- Reversible? Yes — the manifests are ordinary Kubernetes YAML, so a different reconciler can adopt them.
  Replacing Flux itself is a day of work, not a rewrite.
- Blast radius: everything in the cluster. The one thing Flux cannot break is the machine (ADR-0001).
