# Applications

One namespace per app, one Flux Kustomization per app, one directory per app. Two shapes are in use:

- **app-template HelmRelease** — the default. Everything (controller, service, route, persistence)
  is expressed as values against `bjw-s/app-template`.
- **plain manifests** — `Deployment`, `Service`, `Pvc`, `HttpRoute` written by hand. Used for
  Actual, Karakeep, Open WebUI, Paperless and the three `tools/` apps.

## Inventory

The table names the image *repositories*; the tags and digests are pinned in each app's manifest, and
the running values come from the cluster (ADR-0019). For one app:

```sh
grep -rn "image:\|tag:\|imageName:" kubernetes/apps/<app>
kubectl -n <app> get deploy -o jsonpath='{range .items[*]}{.spec.template.spec.containers[*].image}{"\n"}{end}'
```

| App | Namespace | Images | Ports | Storage | Database |
| --- | --- | --- | --- | --- | --- |
| Actual Budget | `actual` | `actualbudget/actual-server` | 5006 | `actual-data` 5 GiB | SQLite in the volume |
| Karakeep | `karakeep` | `karakeep`, `karakeep-chrome`, `meilisearch` | 3000, 9222, 7700 | `karakeep-data` 10 GiB, `karakeep-meilisearch-data` 2 GiB | SQLite + Meilisearch index |
| Nextcloud | `nextcloud` | `nextcloud`, `redis`, `postgresql` | 80, 6379, 5432 | `nextcloud-html` 10 GiB, postgres 10 GiB | CNPG `nextcloud-postgres` |
| Open WebUI | `openwebui` | `open-webui`, `ollama/ollama` | 8080, 11434 | `openwebui-data` 10 GiB, `ollama-cloud-data` 2 GiB | SQLite |
| Paperless-ngx | `paperless` | `paperless-ngx`, `apache/tika`, `gotenberg`, `redis`, `postgresql` | 8000, 9998, 3000, 6379, 5432 | `paperless-data` 5 GiB, `-media` 10 GiB, `-consume` 1 GiB, `-export` 1 GiB, postgres 10 GiB | CNPG `paperless-postgres` |
| SearXNG | `searxng` | `searxng/searxng` | 8088 | — | — |
| TeslaMate | `teslamate` | `teslamate`, `teslamate/grafana`, `teslamate-abrp`, `postgresql` | 4000, 3000, 5432 | `teslamate-import` 1 GiB, `teslamate-grafana` 1 GiB, postgres 10 GiB | CNPG `teslamate-postgres` |
| Vikunja | `vikunja` | `vikunja/vikunja` | 3456 | `vikunja-data` 2 GiB | SQLite |
| Homepage | `homepage` | `gethomepage/homepage` | 3000 | `homepage-config` 1 GiB | — |
| Gatus | `gatus` | `twinproduction/gatus` | 8080 | `gatus-data` 1 GiB | SQLite |
| ha-mcp | `ha-mcp` | `homeassistant-ai/ha-mcp` | 8086 | `ha-mcp-data` 1 GiB | — |
| Training | `training` | `forgejo-lan.nikolov.fyi/ninik/training` | 8097 | `training-data` 1 GiB | — |
| Mealie | `mealie` | `ghcr.io/mealie-recipes/mealie` | 9000 | `mealie-data` 5 GiB, postgres 10 GiB | CNPG `mealie-postgres` |
| Buzz relay | `buzz` | `ghcr.io/block/buzz` | 3000, 5000 (pairing) | `buzz-git` (Longhorn), `buzz-minio-data`, postgres 10 GiB | CNPG `buzz-postgres` |
| Docs | `docs` | `nginx` | 80 | `docs-data` 1 GiB (read-only mount) | — |
| it-tools | `tools` | `corentinth/it-tools` | 80 | — | — |
| LibreSpeed | `tools` | `linuxserver/librespeed` | 80 | `librespeed-config` 1 GiB | SQLite (optional) |
| Stirling PDF | `tools` | `stirlingtools/stirling-pdf` | 8080 | `stirling-pdf-config` 2 GiB | — |
| Grafana | `monitoring` | `grafana/grafana` | 3000 | 5 GiB | shipped with kube-prometheus-stack |

## Per-app notes

**Actual Budget** — single container, SQLite on the PVC, no secret; login is configured inside the
app. `Recreate` strategy so only one process owns the database file.

**Karakeep** — three deployments. `karakeep-chrome` is headless Chromium used for page archiving and
is reachable only on 9222 inside the namespace; Meilisearch holds the search index and can be
rebuilt from the main database if lost.

**Nextcloud** — Apache image with a `nextcloud-cron` CronJob every 5 minutes (`Europe/Copenhagen`)
running `php occ` maintenance as the `www-data` user. Probes are `exec` based rather than HTTP,
because the app refuses requests on the pod IP (`trusted_hosts`). Redis is the local cache and file
lock backend; the database is CNPG.

**Open WebUI + Ollama** — two containers, one namespace. Ollama has its own hostname,
`ollama.nikolov.fyi`, separate from the UI. Model weights live in `ollama-cloud-data`; check free
space before pulling a new model.

**Paperless-ngx** — the widest app: web (8000), Tika (9998) for text extraction, Gotenberg (3000)
for Office→PDF, Redis as Celery broker. Document volumes are split on purpose: `-data` (index),
`-media` (originals), `-consume` (drop folder), `-export`. A `PodMonitor` exports app metrics into
Prometheus.

**SearXNG** — no persistence, LAN-only hostname (`searxng-lan.nikolov.fyi`) because it is a
scraper and would be abused if it were reachable.

**TeslaMate** — the app plus its Grafana (dashboards provisioned in the image) plus an ABRP bridge
for live telemetry. Database is CNPG.

**Vikunja** — SQLite database and uploaded files both under `vikunja-data`; `VIKUNJA_SERVICE_PUBLICURL`
must match the hostname users browse to or links in emails break.

**Training** — image built and pushed to the local Forgejo registry
(`forgejo-lan.nikolov.fyi/ninik/training`), pulled with the `training-registry` image pull secret.
Updating it means pushing a tag and bumping `images.tag` in the HelmRelease.

**Docs** — plain nginx serving whatever sits in the `docs-data` PVC (currently a pre-built static
site). Nothing in this repo writes that volume; it is filled by hand from outside the cluster.

**Mealie** — recipe manager and meal planner, LAN-only on `mealie-lan.nikolov.fyi`. Recipes, meal
plans and shopping lists live in CNPG `mealie-postgres`; uploads and the app's own data directory on
`mealie-data`. `BASE_URL` must keep pointing at the LAN hostname or share links and frontend API calls
break. The database credential comes from Doppler `MEALIE_PG_PASS`, materialised by the ExternalSecret
as the `mealie-postgres-app` secret that CNPG bootstraps the cluster owner from; nothing secret is in
Git. `ALLOW_SIGNUP=false`, so the first account is the admin Mealie seeds on an empty database
(`changeme@example.com`) — log in, change the password, then create the non-admin `ratatouille` user in
the default household for the kitchen agent. That agent is the Hermes profile `ratatouille` on `thor`;
it reads the token as `MEALIE_API_TOKEN` from `/home/cluster/.hermes/profiles/ratatouille/.env` (listed
in `terminal.env_passthrough`, because Hermes strips `*TOKEN*` variables from child shells otherwise),
and the same value lives in Doppler `home-ops/prd` as `MEALIE_API_TOKEN`. Mint the token in Mealie under
user settings → API tokens, and revoke it there if the agent's access needs to end. Mealie's API
(`/api/recipes`, `/api/households/mealplans`, `/api/households/shopping/lists`) is what the agent writes
to; writes are attributable to the `ratatouille` user.

**Buzz** — the self-hosted Block Buzz relay: CNPG Postgres, a MinIO bucket for media, Redis, and a
Longhorn volume for git state. Membership is enforced, so a new member needs the owner to grant the
key. Clients are the desktop app (Tauri, holds the identity key in the OS keychain) and the mobile
app; there is no usable browser *chat* client, because `block/buzz-app` gets its identity from the
native shell (`invoke()` into Rust) and the web build only runs as a development viewer
(block/buzz-app#5628, still open).

The relay does serve a web bundle of its own, and it is worth knowing which URLs answer what
(`crates/buzz-relay/src/router.rs`):

| Path | Serves | Needs |
|---|---|---|
| `/` | the NIP-11 relay document (JSON), by design — not a bug | — |
| `/invite/<handle>` | SPA invite landing page | `BUZZ_WEB_DIR` (baked into the image) |
| `/open/<…>` | SPA front for `buzz://` navigation links | same |
| `/repos` | SPA repository browser | `BUZZ_SERVE_GIT_WEB_GUI=true` |
| `buzz-admin.<domain>` | SPA moderation dashboard | `BUZZ_ADMIN_HOST` (unset = off) |

Everything else 404s: the fallback only answers `/assets/`, the invite and open routes, and the
`/repos` page when the git GUI is on. The admin dashboard is off until an admin host is set, and its
API takes NIP-98 auth.

**Tools** — it-tools and LibreSpeed are stateless; Stirling PDF keeps `configs/` on a PVC and takes
its admin password from an ExternalSecret.

## Hostnames

See [Networking](networking.md#hostname-convention) for the naming rule. A quick reference of the
non-obvious ones:

| App | Hostnames |
| --- | --- |
| Vikunja | `task.nikolov.fyi`, `vikunja-lan.nikolov.fyi` |
| Open WebUI | `llm.nikolov.fyi`, `llm-lan.nikolov.fyi`, `pub-llm.nikolov.fyi`; Ollama at `ollama.nikolov.fyi` |
| Stirling PDF | `pdf.nikolov.fyi` |
| LibreSpeed | `speedtest.nikolov.fyi` |
| Grafana (monitoring) | `monitoring.nikolov.fyi` |
| TeslaMate Grafana | `teslamate-grafana.nikolov.fyi`, `teslamate-grafana-lan.nikolov.fyi` |
| SearXNG | `searxng-lan.nikolov.fyi` only |
| ha-mcp | `ha-mcp-lan.nikolov.fyi` only |
| Buzz | relay `buzz-lan.nikolov.fyi`, pairing `buzz-pairing.nikolov.fyi` |

## Adding, changing, removing

Adding an app: [Adding an application](adding-an-application.md).

Changing an app: edit the HelmRelease/Deployment in place, merge, let Flux reconcile. Image bumps
are the same thing — change the tag, do not add a floating tag.

Removing an app: delete the directory, delete its Flux Kustomization and its entry in
`clusters/home-ops/flux-system/kustomization.yaml`. `prune: true` removes the workloads; the
namespace and its PVCs stay unless they are deleted by hand, which is deliberate — data outlives
the app that wrote it.
