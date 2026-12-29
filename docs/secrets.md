# Secrets

No secret value exists in this repository. There is no SOPS, no age key, no sealed secret.

```
Doppler  (project home-ops, config prd)
   │  a read-only service token
   ▼
Secret doppler-token  (namespace external-secrets)
   │
   ▼
ClusterSecretStore doppler
   │
   ▼
ExternalSecret  (one per namespace)
   │  creationPolicy: Owner, template engine v2
   ▼
Secret  →  env valueFrom / volume / config template
```

| Piece | File |
| --- | --- |
| Operator | `kubernetes/infrastructure/external-secrets/helmrelease.yaml` (external-secrets 3.0.0) |
| Store | `kubernetes/infrastructure/external-secrets/clustersecretstore.yaml` |
| Token | `doppler-token` secret, created out-of-band at bootstrap — the only secret that is not self-managed |
| Consumers | `kubernetes/apps/<app>/externalsecret.yaml` |

## Anatomy of an ExternalSecret

This is the smallest real one, `kubernetes/apps/tools/stirling-pdf/externalsecret.yaml`:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: stirling-pdf-admin
  namespace: tools
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: doppler
  target:
    name: stirling-pdf-admin
    creationPolicy: Owner
    template:
      engineVersion: v2
      data:
        password: "{{ .STIRLING_ADMIN_PASSWORD }}"
  data:
    - secretKey: STIRLING_ADMIN_PASSWORD
      remoteRef:
        key: STIRLING_ADMIN_PASSWORD
```

- `data[].remoteRef.key` is the Doppler key name; `secretKey` is the Go-template variable name.
- The `template` block decides the shape of the resulting Secret. The name of the Doppler key is
  not automatically the name of the Secret key — spell both out.
- Some resources assemble a whole config file this way; the rclone config in
  `kubernetes/infrastructure/backup/externalsecret-rclone.yaml` is built from six keys into one
  `rclone.conf` with a crypt remote.
- Naming convention: ExternalSecret `<app>` or `<app>-<purpose>`, resulting Secret referenced by
  the HelmRelease through `secretKeyRef` or a chart-level `existingSecret`.

## Adding a secret for a new app

1. Add the value to Doppler in project `home-ops`, config `prd`. Keys are upper-snake-case and
   app-prefixed (`VIKUNJA_JWT_SECRET`, `STIRLING_ADMIN_PASSWORD`).
2. Add an `ExternalSecret` in the app directory, in the same namespace as the workload.
3. Reference the produced Secret from the HelmRelease (`env.valueFrom.secretKeyRef`,
   `global.additionalVolumes`, or the chart's own `existingSecret` setting).
4. Merge. Flux applies the ExternalSecret; the operator fetches within seconds and refreshes hourly.

## Rotating a secret

Change the value in Doppler. The operator re-reads it at the next `refreshInterval` (1h by default).
Most consumers pick up the new value only when the pod restarts, because environment variables are
immutable in a running container:

```sh
kubectl -n <namespace> annotate externalsecret <name> force-sync="$(date +%s)" --overwrite
kubectl -n <namespace> rollout restart deployment/<app>
```

Files mounted from a Secret (the rclone config, chart `existingSecret` volumes) appear in the pod
once the kubelet refreshes the projected volume, but the process may still need a restart to re-read
them.

## Rules

- Never put a literal credential in a manifest — not in `stringData`, not in a Helm value, not in a
  ConfigMap that is "only used internally". If Doppler cannot hold it, it does not belong here.
- Never commit a kubeconfig, talosconfig, age key, or `.env`. `main` is public.
- Keep Doppler key names stable: renaming a key breaks every ExternalSecret that references it.
- One ExternalSecret per app, in the app's namespace. Do not share a Secret across namespaces.

## Checking

```sh
kubectl get clustersecretstore doppler              # STATUS=Valid
kubectl get externalsecret -A                       # STATUS=SecretSynced, READY=True
kubectl -n <namespace> describe externalsecret <n>  # error detail when it is False
```
