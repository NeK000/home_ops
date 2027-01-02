# Documentation

Reference for the `home_ops` repository — the GitOps-managed single-node Talos cluster `freyja`.

| Page | Read it when |
| --- | --- |
| [Architecture](architecture.md) | you need the component map or the reconciliation flow |
| [Networking](networking.md) | you are adding a hostname, debugging routing, or touching TLS |
| [Storage and backups](storage-and-backups.md) | you are growing a volume, verifying backups, or restoring |
| [Secrets](secrets.md) | an app needs a credential and you want to know where it comes from |
| [Applications](applications.md) | you need to know what runs where, on which image, with which storage |
| [Adding an application](adding-an-application.md) | you are bringing a new service into the cluster |
| [Operations](operations.md) | something is wrong, or you need the routine checks and commands |
| [Talos](talos.md) | machine-level work: extensions, disks, network bonding, reinstalls |
| [Maintainability](maintainability.md) | you are keeping a third-party dependency current, or auditing what is stale |
| [Architecture decisions](adr/README.md) | you want to know *why* a component was chosen, what was rejected, and what is waiting to be built |

## Ground rules these pages assume

- `main` is protected. All work lands through a branch and a pull request; Flux only ever reads `main`.
- Flux reconciles within ~1 minute of a merge. There is no manual `apply` step — if Git says it,
  the cluster converges to it.
- Secrets are never committed. They live in Doppler and arrive as `ExternalSecret` objects.
- One namespace per application, one Flux `Kustomization` per application, one directory per
  application under `kubernetes/apps/`.
- Everything here is written to be true of the running cluster, not aspirational. If a page and
  the cluster disagree, the page is a bug.
- Pages describe what a component does and how it is wired, and name the file that pins it. They do
  not state versions (ADR-0019): the manifest and the cluster are the only source for those.
