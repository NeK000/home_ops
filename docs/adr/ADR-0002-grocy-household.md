# ADR-0002 — Grocy for household stock, built here because no maintained image exists

- Status: proposed
- Date: 2027-01-01
- Deciders: Ada (proposal), Nikolay (approval)
- Task: docs/features/grocy-household.md

## Context

Nikolay wants Grocy (<https://grocy.info>, `grocy/grocy`, 4.8.1 released 2026-12-20) as the household
stock and shopping system: what is in the fridge and the pantry, what expires next, what to put on the
shopping list, plus its smaller modules (chores, tasks, equipment, batteries). Mealie already covers
recipes and meal plans (ADR-0001, `docs/features/mealie-recipes.md`), so this is not a second recipe
store — it is the stock ledger Mealie has no idea about.

Two facts force decisions that no existing app in this repo has needed:

1. **Grocy ships no container image and no maintained one exists.** The author publishes release
   archives only (`releases.grocy.info/latest`). `linuxserver/grocy` was deprecated on 2026-12-19
   ("no support, will not be updated", last tag 4.8.0 — already behind 4.8.1) and its build repo was
   archived the same day; the community `grocy/grocy-docker` image is archived too. Grocy is a PHP
   8.5 application needing `pdo_sqlite`, `gd`, `intl`, `mbstring`, `fileinfo`, `zlib` and Apache
   rewriting over `public/` as the document root.
2. **Grocy is SQLite-only.** `services/DatabaseService.php` in the 4.8.1 archive opens
   `\PDO\Sqlite('sqlite:' . GROCY_DATAPATH . '/grocy.db')` — there is no Postgres or MySQL driver left
   in the codebase, so the CloudNativePG-per-app rule in this repo has nothing to point at, and
   `app.php` hard-requires `$GROCY_DATAPATH/config.php` to exist before it will boot.

Constraints that carry over unchanged: apps live in the cluster as one `bjw-s/app-template` HelmRelease
plus one Flux Kustomization; LAN-only through Envoy `envoy-internal` (VIP `10.50.10.60`), `nikolov.fyi`
names only; secrets only in Doppler `home-ops/prd`; single-node Talos, Longhorn single replica.

## Decision

Deploy Grocy as app `grocy` in namespace `grocy` from **an image built in this repo**, published to the
Forgejo registry as `forgejo-lan.nikolov.fyi/ninik/grocy:4.8.1`.

- `kubernetes/apps/grocy/image/` holds `Dockerfile`, `entrypoint.sh` and `build.sh`: `php:8.5-apache-trixie`,
  Apache document root moved to `public/` with `mod_rewrite` + `AllowOverride All`, `gd` and `intl`
  compiled in, the official `4.8.1` archive fetched at build time and verified against
  `sha256 5fa8724ae2441f327c319c9b21ff2e583f09d9458f77f44cc78ff980d6e938e0` before it is unpacked.
  Built on `fenrir` and pushed with `FORGEJO_REGISTRY_AUTH`, exactly as `training` does.
- The container runs with `GROCY_DATAPATH=/var/www/grocy-data` on Longhorn PVC `grocy-data` (5 GiB,
  RWO, `Recreate`), so the SQLite database, `config.php`, `viewcache/` and `plugins/` all live on one
  backed-up volume and the app directory stays disposable. `entrypoint.sh` seeds
  `/var/www/grocy-data/config.php` from the image's `config-dist.php` on first start, then execs
  `apache2-foreground`; behaviour is set by `GROCY_*` env vars, which Grocy gives priority over
  `config.php`, so the HelmRelease values are the configuration.
- Reachability is a single LAN hostname, `grocy-lan.nikolov.fyi`, on `envoy-internal`
  (`sectionName: https`, wildcard `wildcard-nikolov-fyi-tls`) with an `http`→`https` 301. No `grocy.nikolov.fyi`,
  no public record, no tunnel.
- **Mealie keeps recipes and meal plans; Grocy owns stock, shopping list, chores, tasks, equipment and
  batteries.** Grocy's `FEATURE_FLAG_RECIPES` and `FEATURE_FLAG_RECIPES_MEALPLAN` are off, so no recipe
  is entered twice and the two apps do not compete for the same data. Shopping-list auto-fill from
  minimum stock is Grocy's, not Mealie's.
- No app consumes Grocy in the first cut. The API (`GROCY-API-KEY` header, Swagger at `/api`) is exposed
  and an API key for a future kitchen agent is minted in the UI and stored as Doppler `GROCY_API_KEY`,
  but no agent integration ships here.

## Alternatives considered

| Option | Why not |
| --- | --- |
| `linuxserver/grocy:4.8.0` (last tag) and stop thinking about images | Deprecated 2026-12-19, build repo archived, no upstream support or security updates, already one release behind. A pinned dead image is a smaller problem than a custom one today and a bigger one in a year. |
| `ghcr.io/grocy/grocy-docker` community image | Archived; nobody answers a CVE there. |
| Run the Home Assistant Grocy add-on on HAOS | Moves a household system out of the cluster and onto an appliance this repo does not manage, with its own backup story, and blocks the planned Docker-based HA migration. Also collides with the cluster-first rule. |
| CloudNativePG Postgres for Grocy | Grocy 4.8.1 has no Postgres driver; `pdo_sqlite` is the only backend left. Nothing to migrate to. |
| Put Grocy on Fenrir as a Docker stack | Violates apps-in-the-cluster, and Fenrir's stacks are being retired. |
| Init-container that downloads the release at pod start | Removes the build, but makes every restart depend on `releases.grocy.info`, leaves the app directory writable and unpinned, and forfeits the SHA-256 check that a build performs once. |
| Grocy replaces Mealie as the recipe store | Mealie was delivered days ago with the `ratatouille` agent writing to it, URL import and meal plans; Grocy's recipe module is the weaker of the two. Revisit only if the family stops using Mealie. |

## Consequences

- Good: stock and expiry tracking arrive with one small Dockerfile this repo owns and can pin, patch and
  audit (the 44 MB release archive is verified by hash at build time). Everything mutable is on one
  Longhorn volume that inherits the existing `daily-backup` recurring job automatically.
- Bad / cost: a second kind of image lifecycle — Grocy releases now require a manual bump of
  `GROCY_VERSION`/`GROCY_SHA256`, a rebuild on Fenrir and a new push; Renovate cannot help because the
  digest it would bump is not what produces the image. SQLite is a single-writer file: `Recreate` is
  mandatory, no rolling update, no second replica, and the nightly backup is crash-consistent rather
  than quiesced.
- Reversible? Yes: revert the merge commit and Flux prunes the app; the namespace and PVC survive, so the
  database is not lost by accident.
- Blast radius: one namespace, one 5 GiB volume, one hostname on the shared gateway. A wrong image tag
  fails as `ImagePullBackOff` in that namespace only. The shared pieces touched are the gateway (one more
  hostname), Gatus (one more endpoint) and the Forgejo registry (one more repository).
