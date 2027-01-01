# Maintainability — keeping up with third parties

Nothing in this estate is vendored: every app is somebody else's image, every platform component is
somebody else's chart, and two of them (Longhorn, CloudNativePG) can take the cluster down rather
than an app. "Maintained" therefore does not mean *nothing is out of date* — it means **every
dependency is either current or deliberately held, and somebody looked in the last week**.

This page is the procedure. The decisions behind it are in [ADR-0013](adr/ADR-0013-renovate-reviewed-updates.md)
(Renovate opens reviewed PRs) and [ADR-0019](adr/proposed/ADR-0019-docs-record-shape-not-versions.md) (the docs
do not carry versions, so this audit is where currency lives).

## What "current" means

| State | Meaning | Action |
| --- | --- | --- |
| **Current** | running the newest release that Renovate has proposed, or a release less than one cycle old | none |
| **Held** | a newer release exists and we are not taking it | the hold is written down, with the reason and the condition that ends it |
| **Blocked** | upstream has not released, or we cannot build/pull the image | an issue naming the blocker, reviewed monthly |
| **Stale** | newer release exists, nobody decided | a bug in this process, not a state |

Two things are deliberately **not** dependencies and never will be: `karakeep-chrome` (pinned by
digest because the tag floats, see ADR-0013's consequences) and images we build ourselves in
`kubernetes/apps/<app>/image/` (they follow the upstream *application*, and the rebuild is manual
and recorded in that app's ADR).

## Cadence

| When | Who | What |
| --- | --- | --- |
| Weekdays 03:00 UTC | Renovate (GitHub Action) | opens PRs: patch/digest and minor batched, major and platform one PR each, nothing automerged |
| Weekly | Bugsy (scheduled task) | the quick pass below; posts one numbered digest to Home Ops |
| Monthly | Bugsy, on Nikolay's go-ahead | the deep pass: one platform component per week, plus a restore rehearsal |
| Quarterly | Nikolay + Ada | a page like this one audited against the estate; ADRs whose consequences no longer hold |

## The weekly quick pass

Read-only, cheap, no changes. Every step produces a line in the digest or it did not happen.

```sh
# 1. What is out of date — Renovate's dashboard is the list, the PRs are the work
nix shell nixpkgs#gh -c gh issue list --repo NeK000/home_ops --label dependencies \
  --state open --limit 50
nix shell nixpkgs#gh -c gh pr list --repo NeK000/home_ops --state open --limit 50

# 2. What is actually running, versus what the repo pins
kubectl get helmrelease -A -o custom-columns=NS:.metadata.namespace,N:.metadata.name,CHART:.spec.chart.spec.chart,VER:.spec.chart.spec.version
kubectl -n flux-system get ocirepository -o custom-columns=N:.metadata.name,TAG:.spec.ref.tag
kubectl get node freyja -o custom-columns=N:.metadata.name,V:.status.nodeInfo.kubeletVersion,OS:.status.nodeInfo.osImage
kubectl get clusters.postgresql.cnpg.io -A -o custom-columns=NS:.metadata.namespace,N:.metadata.name,IMG:.spec.imageName

# 3. Is anything broken in a way nobody noticed
kubectl -n flux-system get kustomization | grep -v True
kubectl get pods -A | grep -vE 'Running|Completed'

# 4. Are the backups, the certificates and the alerts still true
kubectl -n longhorn-system get backups.longhorn.io --no-headers | wc -l
kubectl get clusters.postgresql.cnpg.io,backups.postgresql.cnpg.io -A    # after ADR-0016
kubectl -n network get certificate
```

Then read the release notes of **anything major** that Renovate has proposed and decide: take it,
hold it (write the hold down), or close the PR as wrong.

## The monthly deep pass

One platform component per week, in this order — each can take the estate down, so they never move
together: **Talos/Kubernetes → Cilium → Longhorn → Envoy Gateway → cert-manager/External Secrets →
CloudNativePG → Flux**. An application image bump is not a deep-pass item.

For each:

1. Read the upstream release notes and the upgrade notes, not the changelog headline. Look for the
   word *deprecat*, *remove*, *breaking*, and for anything about the API version we consume.
2. Take a fresh Longhorn backup and confirm the last one is `Completed` — not "the nightly ran".
3. Change one component, merge, watch the Kustomization, the pods, the gateway, the backups.
4. If it fails: roll back by reverting the commit; Flux re-applies. Say so in the digest.

Also monthly, because ADR-0017 made it possible: **restore something**. One small volume and one
Postgres cluster into a scratch namespace, check a hash or a row count, delete it. A backup that has
never been read is a hypothesis.

## When upstream stops

A dead project is a decision, not a surprise. The three questions, in order:

1. **Is it dead, or is the packaging dead?** Read the upstream repository's releases page and its
   issues. A maintainer dropping a container image (base-image drift) is not a project ending; a
   project with no commits and unanswered issues for a year is.
2. **What is the exit?** For an app: which file holds the data, in which format, and what would the
   replacement import. That belongs in the app's ADR before the app is deployed, not after it dies.
3. **Is it worth our own build?** If the answer is yes, the image is built in
   `kubernetes/apps/<app>/image/` from the pinned upstream release asset and pushed to the Forgejo
   registry — the shape recorded for Grocy and Homebox. If the answer is no, the app is replaced.

## What Bugsy reports

The digest is short and every line is actionable:

```
Currency digest, week of <date>
Stale (newer release exists, no decision): <n> — <list>
Held: <n> — <component, reason, ends when>
Blocked: <n> — <component, blocker>
Broken: <n> — <kustomization, one line of why>
Backups: last Longhorn Completed <n> h ago · last Postgres base backup <n> h ago
Proposed this week: <one platform bump, one app bump>
```

Rules for the digest: cite the command or PR number behind each line; propose at most three changes
per week; never merge a platform bump without Nikolay's go-ahead; never touch Talos without an
approved window (ADR-0020 is the pending one).

## What the audit is not

- It is not a licence audit. Licences are checked when a dependency enters (see the app-vetting
  procedure in the `home-ops-architecture` skill), not every week.
- It is not a security scan. There is no image scanner in the estate; the honest position is that
  we do not scan, and pinned digests plus a small dependency surface are what we have instead.
- It is not a licence to change things. Everything lands as a branch and a PR, `main` is protected.
