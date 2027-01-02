# ADR-0015 — Mealie as the household recipe store, consumed by Ratatouille over its REST API

- Status: proposed
- Pipeline: draft
- Date: 2026-12-31
- Deciders: Ada (proposal), Nikolay (approval)
- Task: docs/features/mealie-recipes.md
- Network: `mealie.nikolov.fyi` + `mealie-lan.nikolov.fyi` on envoy-internal (sectionName https) → svc `mealie`:9000; record → `10.50.10.60`; cert `wildcard-nikolov-fyi-tls`; no public DNS
- Task: docs/features/mealie-recipes.md

## Context

Recipes have no home in the estate. The kitchen agent (Hermes profile `ratatouille`, running on
`thor`) does recipe capture, weekly meal plans and shopping lists, and everything it produces today
lives in its own session history or workspace files: Nikolay cannot read or edit it, and it is not
backed up with the rest of the estate. Nikolay asked for upstream Mealie
(<https://github.com/mealie-recipes/mealie>) to be deployed into the `home-ops` Flux cluster and made
usable by that agent.

Constraints that shape the decision, all standing rules of this repo:

- Apps live in the cluster: one HelmRelease (`bjw-s/app-template`) in `kubernetes/apps/<app>/`,
  one Flux Kustomization in `clusters/home-ops/flux-system/`, Postgres from CloudNativePG in the same
  namespace, Longhorn with a single replica. Nothing runs on a Docker host to dodge this.
- LAN only. The app is reachable through Envoy Gateway's internal VIP `10.50.10.60`, on `nikolov.fyi`
  names only; it is not the estate's one public name (ADR-0021 publishes `pub-llm`, not Mealie).
- Secrets come from Doppler `home-ops/prd`; nothing secret in Git.
- Single-node Talos cluster on `freyja`: no anti-affinity games, no node drain.
- The consumer is not in the cluster. Ratatouille is a process on `thor`, so a Kubernetes Secret is
  the wrong delivery mechanism for its credential.

## Decision

Deploy upstream Mealie as app `mealie`: image `ghcr.io/mealie-recipes/mealie` (pinned tag and digest),
namespace `mealie`, CNPG cluster `mealie-postgres` (1 instance, 10 GiB), Longhorn PVC `mealie-data`
5 GiB at `/app/data`, LAN-only route `mealie-lan.nikolov.fyi` on the `envoy-internal` gateway with an
http→https redirect, `ALLOW_SIGNUP=false` once the owner's account exists.

Ratatouille consumes Mealie as **a second, non-admin Mealie user named `ratatouille` in the default
household**, authenticated with a long-lived Mealie API token minted for that user
(`POST /api/users/api-tokens`). The token is stored as Doppler `home-ops/prd` key
`MEALIE_API_TOKEN` and delivered to the agent as `MEALIE_API_TOKEN` in
`/home/cluster/.hermes/profiles/ratatouille/.env` plus `terminal.env_passthrough`, because Hermes
strips `*TOKEN*`-named variables from child shells otherwise. The app's database credential is
Doppler `MEALIE_PG_PASS`, consumed by the app through an ExternalSecret.

The agent speaks Mealie's REST API directly — `/api/recipes`, `/api/recipes/create/url`,
`/api/households/mealplans`, `/api/households/shopping/…` — and gets a `mealie-recipes` skill
capturing those calls in its own profile. No MCP wrapper in the first cut.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Bridge Mealie behind `mcp-proxy` and hand the agent MCP tools | One more image to build, push and pin, and one more thing to debug, for a capability the agent already has (HTTP with a bearer token). Revisit when a second, non-Hermes consumer appears or when token handling spreads beyond one skill. |
| Agent authenticates as Nikolay's own admin account | Recipe writes become indistinguishable from his, revocation breaks his own logins, and an agent error has admin blast radius. A household user costs nothing. |
| Tandoor Recipes | Mealie is what Nikolay asked for; Tandoor's API is thinner on meal plans and shopping lists. No reason to argue with the requester here. |
| Recipes as Markdown in the Obsidian vault or in Git | No meal planner, no URL import, no shopping lists, and every edit is a commit. It also puts family content into a repo. |
| Mealie as another Fenrir Docker stack | Violates the apps-in-the-cluster rule, and Fenrir's stacks are being retired. |
| Username/password in the agent skill instead of a token | Storing a password in a skill file is worse than a revocable, per-user token; Mealie's token can be deleted in the UI without touching anyone's login. |

## Consequences

- Good: recipes, meal plans and shopping lists become durable, backed-up, human-editable state with a
  UI for the family and an API for the agent. Agent writes are attributable to the `ratatouille` user
  and revocable by deleting one token. The image is upstream, so updates are a tag bump.
- Bad / cost: a second Postgres cluster and ~15 GiB of Longhorn for a single-node cluster; the 5 GiB
  app volume holds uploads the database does not, so a database-only restore is not a full restore.
  The `ratatouille` user shares the household, so it can read every recipe — acceptable, they are
  family recipes.
- Reversible? Yes, cheaply: revert the merge commit and Flux prunes the app. Data survives, because
  the namespace and PVC are separate objects; deleting those is an explicit, separate request.
- Blast radius: wrong, this wastes 15 GiB and a namespace. It cannot break other apps — its own
  Postgres, its own PVC, one route on the shared gateway. The one shared thing it touches is the
  gateway, and only to add a hostname.
