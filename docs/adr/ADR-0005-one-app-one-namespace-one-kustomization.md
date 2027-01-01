# ADR-0005 — One namespace, one Kustomization, one directory per application, on bjw-s app-template

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/apps/`, `kubernetes/infrastructure/app-template/`, `docs/adding-an-application.md`

## Context

Eighteen applications, one maintainer, no CI. The value of a convention here is that adding the nineteenth
app is a copy-and-edit, and that reading any app's directory tells you everything about it. Without one,
every app becomes an individual snowflake whose storage class, probe and route differ for reasons lost to
history — and the failure modes (missing memory limit, missing route, floating tag) hide in that variety.

## Decision

Every application is **one namespace, one directory under `kubernetes/apps/<app>/`, one Flux
Kustomization in `clusters/home-ops/flux-system/`**, and — by default — **one HelmRelease against
`bjw-s/app-template` 5.4.0**. Platform components follow the same shape under
`kubernetes/infrastructure/<component>/`, deployed by the single `infrastructure` Kustomization.

How it is wired:

- **The chart**: `kubernetes/infrastructure/app-template/ocirepository.yaml` pulls
  `oci://ghcr.io/bjw-s-labs/helm/app-template` at tag `5.4.0` into `flux-system`; every app's HelmRelease
  uses `chartRef` against it. The chart renders `controllers`, `service`, `route`, `persistence` and
  `defaultPodOptions` from one file, so an app is a values document, not five manifests.
- **The skeleton** (`docs/adding-an-application.md`): pinned image tag with `pullPolicy: IfNotPresent`,
  `TZ: Europe/Copenhagen`, a readiness probe, `resources.requests` plus a **mandatory memory limit** (CPU
  limits are deliberately absent so the single node is not throttled into idleness), `Recreate` for stateful
  workloads, `automountServiceAccountToken: false`, `createDefaultServiceAccount: false`, a `route` block
  with both hostnames and a companion redirect route.
- **Namespaces are declared centrally** in `kubernetes/infrastructure/namespaces/namespaces.yaml`, not per
  app, so a namespace is created before anything that targets it and deletion is an explicit act.
- **Two shapes exist.** `actual`, `karakeep`, `openwebui`, `paperless` and the three `tools/` apps are
  hand-written `Deployment`/`Service`/`Pvc`/`HttpRoute` manifests instead of app-template values. They
  predate or escaped the template (multi-container shapes and an unmanaged Ollama were the usual reasons)
  and are the exception, not the pattern.
- **`targetNamespace` is used sparingly** (e.g. the `mealie` Kustomization), because most app manifests name
  their namespace themselves.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Plain Kubernetes manifests for every app | Five files per app and five places to forget a probe, a limit or a route; the template exists precisely to make that impossible. |
| app-template for every app, no exceptions | Cleaner, but Karakeep's three deployments and Paperless's four containers with distinct probes fight the values schema, and a plain Deployment is easier to read than 200 lines of values mapping onto one. |
| One directory per *component* with a shared kustomization | The "one big Kustomization" shape: one YAML error blocks every app, and there is no per-app status to point at. |
| Helmfile / Jsonnet / CUE | Another tool to learn and pin for a repository whose charts already come from Helm; Flux renders Helm natively. |
| Namespace per team / environment | One family, one environment, one cluster. |

## Consequences

- Good: adding an app is a directory, a namespace entry, a Flux Kustomization and one index line; every app
  is visible in `kubectl get kustomization`; an app can be deleted without touching another. The memory
  limit convention means one runaway container cannot take the family's weekend.
- Bad / cost: app-template is an opinionated third-party chart — a bump from 5.4.0 can change the values
  schema and touch every app at once, so it is on Renovate's slow track. The two-shape reality means
  `docs/adding-an-application.md` describes one of them and the seven plain-manifest apps are their own
  style guide. Namespaces living in a single file also means two people editing it conflict, and it grows
  one block per app forever.
- Reversible? Yes, per app, cheaply. Replacing app-template itself is a migration of every HelmRelease.
- Blast radius: a mistake in `kubernetes/infrastructure` is cluster-wide; a mistake in one app directory is
  one app.
