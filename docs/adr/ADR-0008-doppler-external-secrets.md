# ADR-0008 — Secrets live in Doppler and arrive as ExternalSecrets

- Status: accepted
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/infrastructure/external-secrets/`, `docs/secrets.md`, `kubernetes/apps/*/externalsecret.yaml`

## Context

The repository is public (ADR-0004), so a secret in Git is a leaked secret — not a risk, a certainty. Yet
nineteen workloads need credentials: database passwords, API tokens, the Cloudflare token that issues the
wildcard certificate, the rclone crypt passphrase. The values also have to be changeable without a commit, and
readable by a machine that is not this cluster (a Hermes profile on `thor` reads the Mealie token).

## Decision

**No secret value exists in this repository.** All of them live in **Doppler, project `home-ops`, config `prd`**,
and reach the cluster through **External Secrets Operator v3.0.0** and a single `ClusterSecretStore`.

How it is wired:

- `ClusterSecretStore doppler` authenticates with a read-only Doppler service token held in the Secret
  `doppler-token` (namespace `external-secrets`), created **out of band at bootstrap** — the only secret in the
  estate that is not self-managed.
- **One ExternalSecret per app, in the app's namespace** (`kubernetes/apps/<app>/externalsecret.yaml`), with
  `refreshInterval: 1h`, `creationPolicy: Owner` and `template.engineVersion: v2`. The template decides the shape
  of the resulting Secret: `secretKey` names the Go-template variable, `remoteRef.key` names the Doppler key.
- **Compound configs are assembled, not stored whole**: the rclone config in
  `kubernetes/infrastructure/backup/externalsecret-rclone.yaml` is built from six Doppler keys into one
  `rclone.conf` with a crypt remote, and the Alertmanager configuration is a Doppler-sourced template.
- **Consumers** read the Secret via `env.valueFrom.secretKeyRef`, a mounted volume, or the chart's own
  `existingSecret` setting — never the Doppler value directly.
- **Rotation** is "change it in Doppler": the operator re-reads within an hour, the Secret updates, and any
  consumer with the value in an environment variable needs a `rollout restart` (annotate the ExternalSecret with
  `force-sync` to skip the wait).
- Some values are deliberately consumed **outside** the cluster as well (Mealie's agent token is in Doppler and
  in a profile `.env` on `thor`), which is why the store is the source of truth rather than a Kubernetes Secret.

## Alternatives considered

| Option | Why not |
| --- | --- |
| SOPS with an age key | The encrypted values live in Git, so the public repository holds ciphertext forever and the age key becomes the one secret that must be backed up out of band anyway — with no rotation story beyond re-encrypting files. |
| Sealed Secrets | Same shape as SOPS, with the additional problem that every consumer must be re-sealed per cluster and rotation is a re-seal. |
| HashiCorp Vault | A stateful service to run, unseal and back up, on one node, for 19 credentials. It is the right answer for a team with many clusters; it is a second cluster here. |
| Plain Secrets committed as base64 | The repository is public. |
| ESO against a cloud store (AWS SSM, 1Password, Bitwarden) | Doppler was already in use and its config-per-environment model fits "one project, one config". |

## Consequences

- Good: `git grep -i password` returns nothing but key names; one place to look for and rotate a credential; the
  same value can serve a cluster consumer and a non-cluster consumer; adding a secret is a Doppler key plus an
  ExternalSecret.
- Bad / cost: bootstrap has a secret that cannot be recreated from this repository — losing `doppler-token`
  means re-minting it before anything can start, and that step is written down rather than automated. Doppler is
  a SaaS dependency: the cluster keeps running without it (existing Secrets persist, `creationPolicy: Owner`), but
  no new or rotated credential arrives. **One read-only service token reads the entire project**, so a leak in any
  pod that can reach Doppler compromises every secret at once — there is no per-app scoping. Environment-variable
  consumers also need a manual restart after a rotation, which is the kind of step that gets forgotten.
- Reversible? Yes; the ExternalSecrets are ordinary manifests and the store can be repointed at another backend,
  but the values would have to be migrated by hand.
- Blast radius: every credential in the estate. Notably the Cloudflare token can issue certificates for the whole
  domain (ADR-0007).
