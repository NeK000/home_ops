# Architecture decision records

One file per decision, `ADR-<4-digit>-<kebab-slug>.md`. The number is allocated **when the draft is
created**, not when the work starts, so two people drafting at once can never collide on a number (the
numbering rebuild collided exactly that way once). Numbers are monotonic and never reused; a gap is
fine and means "that draft was abandoned".

A decision is not edited after it is delivered, except its `Status` and `Pipeline` lines. A changed
decision is a new ADR that supersedes the old one, so the reasoning trail survives.

An ADR names a version only as evidence (the upstream release that removes a feature, two values that
disagreed on the day of review). It never records what the estate is running today — those numbers
went stale within days and are now removed from the pages and the ADRs alike
([ADR-0019](proposed/ADR-0019-docs-record-shape-not-versions.md)); ask the manifests or the cluster.

## Where a record lives

```
docs/adr/
├── README.md          this page: the lifecycle and both indexes
├── TEMPLATE.md        copy this to start a draft
├── proposed/          not yet true of the cluster: draft, agreed, in build
└── ADR-00NN-*.md      delivered: the decision is in force
```

| Path | Means | Who puts it there |
| --- | --- | --- |
| `proposed/ADR-00NN-*.md` | the decision is **not yet** true of the cluster | Ada writes the draft; Nikolay agrees it; Bugsy flips it to `in build` |
| `ADR-00NN-*.md` | the decision is **in force**: implemented, verified, running | Quinn, or Bugsy with Quinn's verdict, at delivery |
| either, with `Status: superseded by ADR-00NN` or `rejected` | terminal; stays where it is | Ada |

A delivered ADR that is later superseded **stays** in `docs/adr/` with its `Status` line changed — it
is the record of why the estate used to look like that.

## The pipeline

| `Pipeline:` | Meaning | Gate to reach it | Who moves it |
| --- | --- | --- | --- |
| `draft` | being written and clarified. **Nobody builds from a draft.** | — | Ada |
| `agreed` | the decision is settled and it is in the build queue | Nikolay has read the branch and signed off the two or three calls the ADR asks about | Nikolay says yes, Ada commits the line |
| `in build` | Bugsy has started | a feature doc exists (`Task:` points at it) and the `Network:` line carries the Sheriff's answer, not a guess | Bugsy |
| `delivered` | in the cluster and validated | Quinn's PASS verdict in the feature doc: criteria met, evidence quoted | Quinn, in the same PR that `git mv`s the file |

**The queue Bugsy picks from:**

```sh
grep -l "^- Pipeline: agreed" docs/adr/proposed/*.md
```

Rules that keep the pipeline honest:

- **A draft is not a task.** Nothing is built, no Doppler key is created and no DNS record is added
  before `Pipeline: agreed`.
- **`agreed` is a decision, not a plan.** If agreeing changes the decision, it was a draft.
- **The move happens once**, in the delivery PR, together with the index row and every inbound link:
  `grep -rn "proposed/ADR-00NN" --include=*.md .`
- **The feature doc carries the build contract** (`docs/features/<slug>.md`), the ADR carries the
  decision. Both are updated together when the decision changes, and the feature doc keeps Quinn's
  verdict after delivery — it is the evidence that delivery happened.
- **Status and path never disagree.** `docs/adr/` + `Status: proposed` is a bug; so is
  `proposed/` + `Status: accepted`.

## Header

```markdown
# ADR-00NN — <one-line decision, imperative>

- Status: proposed | accepted | superseded by ADR-00NN | rejected
- Pipeline: draft | agreed | in build | delivered
- Date: 2027-01-01            # retrospective: "<date> (recorded retrospectively; in force since <date>)"
- Deciders: Nikolay (decision), Ada (recording)
- Amends: ADR-00NN             # optional
- Task: docs/features/<slug>.md                     # forward-looking: the build contract
- Network: <hostname> on envoy-internal (sectionName https) → svc <name>:<port>; record → <ip>;
  cert wildcard-nikolov-fyi-tls; no public DNS   # anything with a name, listener, cert, firewall or segment
- Evidence: k8s/<path>, kubectl get …               # retrospective: the files that prove it
```

The `Network:` line is mandatory for anything with a hostname, a listener, a certificate, a firewall
hole or a segment decision, and it quotes the Subnet Sheriff's answer rather than guessing one.

## In force

| ADR | Title | Status |
| --- | --- | --- |
| [0001](ADR-0001-talos-linux-node-os.md) | Talos Linux as the operating system of the node | accepted |
| [0002](ADR-0002-single-node-cluster.md) | One machine, one node: availability comes from backups, not replicas | accepted |
| [0003](ADR-0003-cilium-only-cni.md) | Cilium as the only CNI, replacing kube-proxy and MetalLB | accepted |
| [0004](ADR-0004-flux-only-delivery.md) | Flux as the only path from Git to the cluster | accepted |
| [0005](ADR-0005-one-app-one-namespace-one-kustomization.md) | One namespace, one Kustomization and one directory per app, on bjw-s app-template | accepted |
| [0006](ADR-0006-internal-envoy-gateway.md) | Internal-only ingress on one Envoy Gateway and a LAN address | accepted |
| [0007](ADR-0007-wildcard-tls-and-hostnames.md) | One wildcard certificate and two hostnames per application | accepted |
| [0008](ADR-0008-doppler-external-secrets.md) | Secrets in Doppler, delivered as ExternalSecrets | accepted |
| [0009](ADR-0009-longhorn-single-replica.md) | Longhorn on a dedicated NVMe as the only StorageClass | accepted |
| [0010](ADR-0010-longhorn-backups-to-pcloud.md) | Nightly Longhorn backups to pCloud through an in-cluster rclone S3 gateway | accepted |
| [0011](ADR-0011-cloudnativepg-per-app.md) | CloudNativePG, one cluster per application | accepted |
| [0012](ADR-0012-observability-two-layers.md) | Metrics with kube-prometheus-stack, uptime with Gatus, both to ntfy | accepted |
| [0013](ADR-0013-renovate-reviewed-updates.md) | Dependency updates arrive as reviewed Renovate pull requests | accepted |
| [0014](ADR-0014-apps-in-cluster-not-docker-host.md) | Applications live in the cluster, not on the Fenrir Docker host | accepted |

## In the pipeline

| ADR | Title | Status | Pipeline | Task |
| --- | --- | --- | --- | --- |
| [0015](proposed/ADR-0015-mealie-recipe-store.md) | Mealie as the household recipe store, consumed by Ratatouille over its REST API | proposed | draft | `docs/features/mealie-recipes.md` |
| [0016](proposed/ADR-0016-logical-database-backups.md) | Logical, restorable backups for every Postgres cluster | proposed | draft | not written |
| [0017](proposed/ADR-0017-longhorn-backups-to-the-nas.md) | Longhorn backups go to the NAS over NFS; pCloud stays the offsite copy | proposed | draft | not written |
| [0018](proposed/ADR-0018-flux-failures-reach-ntfy.md) | Reconciler failures reach ntfy through Alertmanager, with a metrics backstop | proposed | draft | not written |
| [0019](proposed/ADR-0019-docs-record-shape-not-versions.md) | Documentation records shape, not versions | proposed | draft | not written |
| [0020](proposed/ADR-0020-talos-hardening-back-on.md) | Talos hardening back on, SELinux later, gvisor dropped (amends ADR-0001) | proposed | draft | not written |
| [0021](proposed/ADR-0021-one-public-door.md) | One public door: `pub-llm` through a Cloudflare Tunnel behind Access | proposed | draft | not written |
| [0022](proposed/ADR-0022-network-policies-per-namespace.md) | Ingress default-deny and an allow list in every application namespace | proposed | draft | not written |
| [0024](proposed/ADR-0024-second-node-worker.md) | A second node joins as a worker, and the entry point and storage stay on freyja | proposed | draft | `docs/features/second-node-heimdall.md` |
