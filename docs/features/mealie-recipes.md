# Feature — Mealie as the household recipe store

## What the owner asked for

Recipe capture for the kitchen agent **Ratatouille** (Hermes profile on `thor`): recipes, weekly meal
plans and shopping lists the agent produces must land somewhere Nikolay can **read and edit in a UI**,
and that is **backed up with the rest of the estate** — not sitting in the agent's session history.

Decision is recorded in `docs/adr/proposed/ADR-0015-mealie-recipe-store.md`; this doc is the build spec and the
QA baseline, not a second copy of the reasoning. Summary: upstream Mealie in the Flux cluster, LAN only,
Postgres from CloudNativePG, tokens over an admin password, no MCP wrapper in the first cut.

## Acceptance criteria

1. **Namespace and app name.** `kubernetes/apps/mealie/` exists and every object lands in namespace
   `mealie`. `kubectl get ns mealie` returns the namespace; `kubectl -n mealie get helmrelease` shows
   one release named `mealie` (not `mealie-recipes`, not anything else).
2. **Image pinned.** `kubectl -n mealie get deploy mealie -o jsonpath='{.spec.template.spec.containers[0].image}'`
   prints `ghcr.io/mealie-recipes/mealie:v3.33.0` — a tag, never `latest`.
3. **CloudNativePG cluster.** `kubectl -n mealie get cluster.postgresql.cnpg.io mealie-postgres` shows
   `1` instance and `10Gi` storage, phase `Cluster in healthy state`; the app's `DATABASE_URL`/PG env
   points at the generated `mealie-postgres-app` secret rather than a hardcoded password.
4. **Longhorn app volume.** `kubectl -n mealie get pvc mealie-data` is `Bound`, `5Gi`, storage class
   Longhorn with `numberOfReplicas: "1"`, and is mounted at `/app/data` on the mealie container.
5. **HelmRelease shape.** `kubernetes/apps/mealie/helmrelease.yaml` is a `helm.toolkit.fluxcd.io/v2`
   HelmRelease using `chartRef: OCIRepository app-template` in `flux-system` (bjw-s/app-template
   5.4.0); no hand-rolled Deployment/PVC manifests for the app itself.
6. **Flux wiring.** `clusters/home-ops/flux-system/mealie.yaml` is a Kustomization with
   `path: ./kubernetes/apps/mealie`, `targetNamespace: mealie`, and `dependsOn: infrastructure`; it is
   listed in that directory's `kustomization.yaml`. `flux get kustomizations mealie` shows
   `Ready: True` and the HelmRelease reconciles without error.
7. **Route, internal only.** `kubectl -n mealie get httproute` shows hostname `mealie-lan.nikolov.fyi`
   with `parentRefs: envoy-internal` / `sectionName: https`, plus a second HTTP listener rule that
   redirects `http://` → `https://` (301/302). No `Gateway` outside `envoy-internal`, no
   Cloudflare/Tunnel/Ingress with a public hostname, and no reference to a non-`nikolov.fyi` domain.
   `curl -sI http://mealie-lan.nikolov.fyi` from the LAN returns a redirect; `https://` returns 200.
8. **ExternalSecret from Doppler.** `kubernetes/apps/mealie/externalsecret.yaml` is a
   `ClusterSecretStore: doppler` ExternalSecret; `kubectl -n mealie get externalsecret` shows
   `SecretSynced: True` for the keys `MEALIE_PG_PASS` (database) and any mail/OIDC keys used. No secret
   value, no `stringData` and no plain Password appears anywhere in Git (`grep -ri` on the app dir).
9. **Ratatouille token path.** A non-admin Mealie user `ratatouille` exists in the default household and
   holds a long-lived API token; the token is held only in Doppler `home-ops/prd` as
   `MEALIE_API_TOKEN` and reaches the agent as `MEALIE_API_TOKEN` in
   `/home/cluster/.hermes/profiles/ratatouille/.env`, with `terminal.env_passthrough` listing it.
   Read-back: a `GET /api/recipes` with that bearer token returns 200 and the response's owner/created-by
   for a test recipe is `ratatouille`; the token appears in **no** Git file.
10. **Signup closed.** Once Nikolay's own account exists, the app runs with `ALLOW_SIGNUP=false`
    (`kubectl -n mealie get deploy mealie -o yaml | grep ALLOW_SIGNUP` → `"false"`), and
    `POST /api/users/register` returns 403/405 rather than creating a user.
11. **Main stays protected.** Work arrives as a branch plus PR against `main`; `main` is never pushed
    to directly (`git log --oneline origin/main -1` shows a merge commit authored by the PR flow, not a
    direct push). Merging is Nikolay's call.

## Open prerequisites for the owner

- **Doppler `home-ops/prd`:** add `MEALIE_PG_PASS` (a fresh random password for the CNPG app user) and,
  at handover time, `MEALIE_API_TOKEN` (minted in Mealie's UI after his account exists). Bugsy cannot
  create these.
- **DNS:** an internal record for `mealie-lan.nikolov.fyi` → `10.50.10.60` (the Envoy internal VIP).
  LAN-only; nothing is published externally.
- **First-run account:** Nikolay creates his own admin account in the UI before `ALLOW_SIGNUP` is
  flipped to `false`; the `ratatouille` user and its token are minted after that.
