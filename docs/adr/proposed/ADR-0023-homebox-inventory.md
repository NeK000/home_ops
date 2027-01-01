# ADR-0023 — Homebox for the household ingredient inventory

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Ada (proposal), Nikolay (approval)
- Task: docs/features/homebox-inventory.md
- Network: `homebox-lan.nikolov.fyi` on envoy-internal (sectionName https) plus the http→https 301; record → `10.50.10.60`; cert `wildcard-nikolov-fyi-tls`; no public DNS, no tunnel

## Context

Nikolay wants one shared list of what ingredients are in the house — fridge, freezer, pantry — with a
quantity and a place for each item, readable from a phone in the kitchen and from a laptop. Mealie
already owns recipes and meal plans (ADR-0015); this is the inventory beside it.

Grocy was the first candidate and was vetted first: it is the better *data model* for the fridge, because
it tracks consumable stock with best-before dates and can fill a shopping list when stock drops below a
minimum. It was dropped for a packaging reason, not a product reason — Grocy ships no container image,
the author states he maintains none and never will, `linuxserver/grocy` was deprecated on 2026-12-19 over
base-image drift (Alpine's SQLite 3.54 broke Grocy's migrations and could not be rolled back), and
`grocy/grocy-docker` is archived. Running it would mean owning a PHP image build in this repo for the
lifetime of the app. The Grocy proposal lives on branch `design/grocy-household` and is abandoned by this
ADR. This is ADR-0023 because the number series was rebuilt platform-first while the proposal sat on an
unmerged branch (`design/homebox-inventory`), which had reserved 0002 for itself.

Nikolay chose Homebox on 2027-01-01. Homebox (`sysadminsmedia/homebox`, AGPL-3.0, ~8.3k stars, a
continuation of `hay-kot/homebox`) is a catalogue of belongings: items with locations, quantities,
photos, receipts, warranties and maintenance records. It publishes its own multi-arch images on GHCR in
three flavours, it supports PostgreSQL as a first-class driver, and it has a documented REST API with
bearer API keys.

**The cost of that choice, stated up front so it is not rediscovered in production:** Homebox has no
expiry semantics. There is no best-before field that drives anything, no "what goes off this week", and
nothing auto-fills a shopping list when a quantity runs low. What the family gets is an accurate,
shared, queryable list of what is in the kitchen. If the expiry loop becomes the requirement, the exit is
Grocy with a repo-built image (see `design/grocy-household`) or KitchenOwl for the list half — not a
Homebox setting.

Constraints unchanged from the rest of the cluster: one app = one `bjw-s/app-template` HelmRelease + one
Flux Kustomization; LAN-only through `envoy-internal` (VIP `10.50.10.60`) on `nikolov.fyi` names; secrets
only in Doppler `home-ops/prd`; single-node Talos with Longhorn at one replica; CloudNativePG per app
where a database is needed.

## Decision

Deploy Homebox **0.27.1** as app `homebox` in namespace `homebox`, from upstream's own rootless image
pinned by tag **and** digest:

```
ghcr.io/sysadminsmedia/homebox:0.27.1-rootless
sha256:6bb4472e91d3084d292ce654772e26df765d01aa0d38aa7077a7bb07b7d44ac7
```

- **Database: PostgreSQL via CloudNativePG**, `homebox-postgres` in namespace `homebox` — one instance,
  `ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie`, 10 GiB Longhorn, `enableSuperuserAccess:
  false`, `affinity.enablePodAntiAffinity: false`, bootstrapped from secret `homebox-postgres-app`
  exactly as `mealie-postgres` is. The cluster carries no TLS, so the app sets
  `HBOX_DATABASE_SSL_MODE: disable`; the default `require` would make it fail to connect.
- **Attachments stay on a volume.** `homebox-data` (5 GiB, Longhorn, RWO) mounts at `/data` and holds
  uploaded photos, receipts and thumbnails under `/data/.data`. The database holds rows, not bytes.
- **Two Doppler-sourced secrets.** `HOMEBOX_PG_PASS` → ExternalSecret `homebox-postgres-app`
  (`kubernetes.io/basic-auth`, used both by CNPG bootstrap and by the app's
  `HBOX_DATABASE_USERNAME`/`HBOX_DATABASE_PASSWORD`), and `HOMEBOX_API_KEY_PEPPER` → ExternalSecret
  `homebox-secrets`. The pepper is mandatory (the binary refuses to start below 32 bytes) and must never
  be rotated casually: it is HMACed into every stored API key, so rotation invalidates all of them.
- **Reachability:** one LAN hostname, `homebox-lan.nikolov.fyi`, on `envoy-internal` `sectionName: https`,
  with an `http`→`https` 301, the same shape as Mealie. No public record, no tunnel.
- **Registration is closed after the first account.** Homebox ships with no accounts and the first
  person to register becomes the collection owner, so the rollout is two ordered commits: deploy with
  `HBOX_OPTIONS_ALLOW_REGISTRATION: "true"`, Nikolay registers, then the second commit sets it to
  `"false"`. Invite links keep working when registration is off, so the family joins through
  **Collection → Invites**.
- **Data model is locations + tags, no custom entity types.** `Kitchen` with children `Fridge`,
  `Freezer`, `Pantry`; items keep Homebox's native `quantity`; tags carry categories (`dry`, `frozen`,
  `spice`, …). Custom fields are deliberately not part of the contract: Homebox's own documentation
  still lists only *Text* as a supported custom field type, with integer/boolean/timestamp marked
  "future", so nothing may depend on a date field existing.
- **No agent integration in this change.** An API key (`hb_…`, minted in the UI) can be issued later for
  an inventory agent; the API is `/api/v1` with `Authorization: Bearer hb_…`, keys default to a 30-day
  TTL unless an explicit `expiresAt` is supplied, and `GET /api/v1/status` is public.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Grocy 4.8.1 with a repo-built image (branch `design/grocy-household`) | Better data model — consumable stock, best-before dates, shopping-list auto-fill — but no upstream image at all, a PHP/SQLite build this repo would own forever, `Recreate`-only deployment, and a manual version bump ritual. Rejected by Nikolay on 2027-01-01 in favour of an app with an official image. |
| KitchenOwl (`tombursch/kitchenowl`) | Official image and active, but it is a shopping list, recipe book and expense splitter with no inventory semantics; its own README still calls the project a public alpha. Wrong shape for "what is in the pantry". |
| Mealie foods as the ingredient list | Mealie stores recipe ingredients, not stock; using it as inventory would invent quantities inside recipe data and collide with ADR-0015's ownership. Mealie keeps recipes, meal plans and its shopping list. |
| Homebox on SQLite instead of Postgres | Fewer moving parts, and Homebox defaults to it. Rejected because the repo's convention is CNPG-per-app, Homebox supports postgres first-class, and a single-writer SQLite file on Longhorn buys a crash-consistency problem the managed cluster already has. |
| `0.27.1-hardened` (distroless) instead of `-rootless` | No shell and no MQTT client in the image. Debugging a stuck household service without `kubectl exec` is a worse trade than one shell in a non-root container. |
| HA community add-on `hassio-addons/app-homebox` | Couples a household service to HAOS and sits outside this repo's GitOps, backups and monitoring — the same objection that ruled out the Grocy add-on. It also compiles the frontend from source at build time, so its releases lag. |
| Fenrir Docker stack | Violates apps-in-the-cluster, and Fenrir's stacks are being retired. |

## Consequences

- **Good.** The image is upstream's, signed by their CI, multi-arch, and rebuilds for Node/PHP-class
  CVEs without us doing anything — `0.27.1` is itself a security release. Because it lives in a
  `helmrelease.yaml`, Renovate's `helm-values` manager already bumps the tag *and* the digest, so unlike
  a self-built image there is no manual update ritual. Postgres is the repo's standard shape:
  CNPG + Longhorn, credentials in Doppler, no new pattern to learn or explain.
- **Bad / cost.** An app at `0.x` makes no API or schema stability promise: a minor bump can change the
  schema, and Homebox migrates forward on start with goose, with no down-migration. Every bump therefore
  needs a snapshot first. Data-model gap: no expiry, so "what is going off" and "what to buy" remain
  unanswered — Mealie's shopping list is manual. The Postgres PVC inherits the repo-wide backup gap (no
  Barman object store, no `pg_dump`): durability is "a crash-consistent filesystem inside a Longhorn
  backup".
- **Reversible?** Yes. Revert the merge and Flux prunes the app; the namespace, the PVC and the CNPG
  cluster survive, so data is not lost by accident. Data leaving the app properly is
  `GET /api/v1/group/exports` (create, then download a JSON+CSV zip) — roughly the whole inventory,
  a few MB, and importable into Grocy or KitchenOwl with column mapping in under an hour.
- **Blast radius.** One namespace, one 5 GiB volume, one 10 GiB database, one hostname on the shared
  gateway, one Gatus endpoint, one new Renovate-tracked image. A bad image tag fails as
  `ImagePullBackOff` inside that namespace only.
