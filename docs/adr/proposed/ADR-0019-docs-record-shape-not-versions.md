# ADR-0019 — Documentation records shape, not versions

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Nikolay (request), Ada (proposal)
- Task: (to be written when the ADR is agreed)
- Network: none — documentation only
- Evidence: `docs/applications.md`, `docs/architecture.md`, `docs/index.md`, `README.md`

## Context

The reference pages carried versions as if they were facts: `applications.md` had 24 version
strings, the README badges 23, `architecture.md` 14, and the ADRs a scattering more. Within days of
being written they disagreed with the repository and the cluster — `applications.md` said ha-mcp
9.5.0 (manifest: 10.0.1), teslamate 4.5.0 (manifest: 4.6.0), vikunja 2.8.0 (manifest: 2.9.1),
`architecture.md` said kube-prometheus-stack 96.8.1 (manifest: 96.9.5) and "CloudNativePG operator
0.30.0" (the cluster runs 1.31.0), 80 pods and 26 volumes (live: 87 and 31).

Each of those is a small lie in a document whose own rule is "if a page and the cluster disagree, the
page is a bug". Worse, they are lies of the kind a reader cannot detect: nobody memorises that
kube-prometheus-stack is at 96.8.1, so the stale number is believed instead of checked. And they
create work with no decision in it — a docs change per Renovate PR, which nobody does.

## Decision

**No version numbers in `docs/*.md`.** A page describes what a component does, why it is there and how
it is wired, and names the file that pins it; the manifest and the live cluster are the only sources
for "which version". Where a version is a *value the system needs* — the pinned Talos installer image
ID in `talos/patches/freyja.yaml`, an image tag in a `HelmRelease`, the `chart.spec.version` — it stays
exactly where it is, in the manifest, and the doc points at it. An ADR may still name a version as
**evidence** (the upstream release that removes a feature, the two values that disagreed on the day of
review); it may not record what the estate is *currently* running.

Currency is then a **scheduled audit with an owner**, not a table someone forgets to edit: the
procedure lives in `docs/maintainability.md` and is run by Bugsy as a recurring task (weekly quick
pass, monthly deep pass), reporting a numbered list with one proposed action per item.

Concretely, "how do I know what is running" becomes:

```sh
kubectl get helmrelease -A                 # every app and platform chart, with its chart version
kubectl -n flux-system get ocirepository   # app-template, Cilium, CNPG, Envoy Gateway tags
kubectl get node freyja                    # Talos and Kubernetes on the machine
grep -rn "image:" kubernetes/apps/<app>    # the actual pins for one app
```

## Alternatives considered

| Option | Why not |
| --- | --- |
| Keep the versions and regenerate the tables weekly | Still wrong between runs, produces a docs diff per dependency bump, and needs a job that writes to `main` — which the no-CI policy (ADR-0013) deliberately does not have. |
| A generated page committed by Renovate alongside each bump | Same churn, and it couples the docs to Renovate's batching rules; the batches are exactly when the numbers move together. |
| A docs site that queries the cluster at read time | Correct by construction, but it is a new component with credentials to the API server, and the docs site is already a hand-filled PVC (see the review's finding on `docs-data`). |
| Keep versions but add "last verified" dates | Honest, still stale, and adds a second thing to maintain per row. |

## Consequences

- Good: a page cannot be wrong about a version because it does not state one; reviews are about
  decisions and shape; a dependency bump touches only the manifest and the Renovate PR; the docs read
  the same after a year.
- Bad / cost: a reader who wants "what are we on" must run a command — the docs are no longer a
  snapshot. Losing the versions also loses the only place where a *drift* was visible in prose, so
  the audit in `docs/maintainability.md` is now load-bearing: if nobody runs it, nobody notices.
- Reversible? Yes, trivially — but re-adding versions re-adds the bug.
- Blast radius: none to the cluster; the cost of getting this wrong is a reader who trusts a document
  for a fact documents no longer carry, which the index page and `maintainability.md` now say
  explicitly.
