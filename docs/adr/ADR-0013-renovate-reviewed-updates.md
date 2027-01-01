# ADR-0013 — Dependency updates arrive as reviewed Renovate pull requests, with no CI gate

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; in place since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `renovate.json5`, `.github/workflows/renovate.yml`, `docs/operations.md`

## Context

Everything in the cluster is version-pinned in Git: container tags, chart versions, `OCIRepository` tags, the Flux
release in `gotk-components.yaml`, the Talos installer image, CNPG's Postgres images. Pinning is what makes the
estate reproducible, but nothing pinned gets security fixes by itself, and there is no Renovate app or bot account
and no CI to build a test suite with. The choice is therefore not "automate or not" but *how much* to automate on a
public repository with one reviewer.

## Decision

**Renovate runs as a scheduled GitHub Action and opens pull requests; nothing merges without a human.** There is no
CI in this repository — the review is reading the diff, and the cluster is the first thing that parses a manifest.

How it is wired:

- `.github/workflows/renovate.yml` runs `renovatebot/github-action@v48.0.4` weekdays at 03:00 UTC with
  `GITHUB_TOKEN` (PRs made with that token do not trigger other workflows, which is fine here because there are
  none), `RENOVATE_ONBOARDING: "false"`, and `workflow_dispatch` for an early run.
- **Managers**: `flux`, `helm-values` (restricted to `kubernetes/apps/*/helmrelease.yaml`), `kubernetes`, and four
  `custom.regex` managers for what no built-in manager sees — `OCIRepository` chart tags, `HelmRepository` chart
  versions in `chart.spec`, CNPG `imageName` pins, and the Talos factory installer image in
  `talos/patches/freyja.yaml`.
- **Cadence**: patch and digest updates are batched into one PR after a 3-day age; minor updates are batched after 7
  days; majors get their own PR; the nine platform components (Flux, Cilium, Longhorn, CNPG, Envoy Gateway,
  app-template, cert-manager, external-secrets, kube-prometheus-stack) get their own PR with a 7-day delay.
  `automerge: false` everywhere. `kubernetes-api` bumps are disabled as noise, and the Forgejo-hosted `training`
  image is exempt because a GitHub runner cannot resolve `forgejo-lan.nikolov.fyi`.
- **The dependency dashboard issue** lists everything pending, including what the schedule is holding back, and
  `run` is manual for everything beyond that (see `docs/operations.md`).

## Alternatives considered

| Option | Why not |
| --- | --- |
| Renovate self-hosted as a CronJob in the cluster | Keeps the token in-cluster and would work without GitHub Actions — but the cluster's `GITHUB_TOKEN` equivalent becomes another credential to secure, and an updater that dies with the node cannot open the PR you need after an incident. |
| GitHub's native Dependabot | Simpler and free, with no regex managers — so the Talos installer pin, CNPG image pins and `OCIRepository` tags would silently stop being tracked, which is exactly where the platform lives. |
| Automerging patch updates | On a cluster with no CI and no staging, the only test is production; an automerged patch to Longhorn or Cilium is an unattended outage. |
| Pinning nothing and floating tags | The opposite failure: no reproducibility and every restart is a silent upgrade. |

## Consequences

- Good: every pin has a tracked upgrade path, including the four shapes that no off-the-shelf manager understands; the
  review burden is one diff per group; the repository stays free of bot accounts and secrets; nothing changes
  without a person deciding it.
- Bad / cost: **no CI means the diff is the whole safety net** — a typo, a renamed chart value or a major bump that
  needs a manual migration is discovered when Flux reports `False` in production. The update lag is deliberate but
  real: a patch lands at best three days late, a platform security fix at least seven. Renovate cannot see the
  Talos/Kubernetes version actually running on the node, so the badge in the README and the machine can drift. Batching
  hides the individual version in the group PR, so a regression inside a "patch updates" batch takes longer to bisect.
  Running updates from GitHub also means the repository's dependency story depends on GitHub Actions being enabled.
- Reversible? Yes, per rule; the config is a file.
- Blast radius: whatever the merged PR touches. The batching rules mean a bad batch can touch several apps at once.
