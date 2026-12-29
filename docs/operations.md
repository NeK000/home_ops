# Operations

Read-only commands below assume `kubectl` pointed at the cluster. Set `KUBECONFIG` to wherever the
kubeconfig lives on your workstation; nothing about it is stored in this repository.

## Routine checks

| What | Command | Healthy looks like |
| --- | --- | --- |
| Node | `kubectl get node freyja` | `Ready` |
| Flux | `kubectl -n flux-system get kustomization` | all `READY=True` |
| Pods | `kubectl get pods -A \| grep -vE 'Running\|Completed'` | no output |
| Routes | `kubectl -n network get gateway envoy-internal` | `PROGRAMMED=True` |
| Certificate | `kubectl -n network get certificate wildcard-nikolov-fyi` | `READY=True`, expiry months out |
| Backups | `kubectl -n longhorn-system get backups.longhorn.io \| tail -3` | recent `Completed` entries |
| Volumes | `kubectl -n longhorn-system get volumes.longhorn.io` | `STATE=attached`, `ROBUSTNESS=healthy` |
| Databases | `kubectl get clusters.postgresql.cnpg.io -A` | `Cluster in healthy state` |
| Secrets | `kubectl get externalsecret -A` | `STATUS=SecretSynced`, `READY=True` |

Grafana (`monitoring.nikolov.fyi`) and Gatus (`gatus.nikolov.fyi`) answer the same questions with
history and alerting; Alertmanager routes to ntfy.

## Forcing Flux to reconcile

Flux polls `main` every minute, so the normal answer is "wait". To skip the wait:

```sh
# one application
kubectl -n flux-system annotate kustomization <app> \
  reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite

# the same for a single HelmRelease
kubectl -n <app> annotate helmrelease <app> \
  reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite

# pull the repository immediately
kubectl -n flux-system annotate gitrepository flux-system \
  reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite
```

A Kustomization that stays `False` prints its reason in `kubectl -n flux-system describe
kustomization <app>` and in `kubectl -n flux-system logs deploy/kustomize-controller | tail -50`.

## Restarting a workload

```sh
kubectl -n <namespace> rollout restart deployment/<app>
kubectl -n <namespace> rollout status deployment/<app>
```

For a HelmRelease-managed app this is safe: Flux does not revert a pod restart, only the spec.
Never `kubectl delete pvc` to "clear" a problem — it deletes the volume with it.

## Checking backups properly

```sh
# anything not Completed?
kubectl -n longhorn-system get backups.longhorn.io \
  -o custom-columns=VOL:.status.volumeName,STATE:.status.state | grep -v Completed

# which volumes have no completed backup at all
kubectl -n longhorn-system get backups.longhorn.io --no-headers \
  -o custom-columns=V:.status.volumeName,S:.status.state \
  | awk '$2=="Completed"{print $1}' | sort -u > /tmp/backed
kubectl -n longhorn-system get volumes.longhorn.io --no-headers \
  -o custom-columns=V:.metadata.name | sort -u > /tmp/vols
comm -23 /tmp/vols /tmp/backed
```

Volumes listed by the last command are younger than the most recent 00:30 run, or their job is
failing. Confirm with `kubectl -n longhorn-system get cronjob,job`.

A dry run of the restore path costs nothing and is the only real proof that backups are usable:

```sh
PATH=… bash talos/scripts/restore-longhorn.sh      # prints the plan, changes nothing
```

## Troubleshooting by symptom

| Symptom | First thing to check |
| --- | --- |
| Kustomization `False` | `describe kustomization` — usually a YAML error or a missing dependency |
| HelmRelease `False` / `upgrade retries exhausted` | `describe helmrelease` → events; then pod logs |
| Pod `CreateContainerConfigError` | the referenced Secret is missing: check the `ExternalSecret` status and Doppler |
| Pod `Pending`, PVC `Pending` | Longhorn volume not attachable: `kubectl -n longhorn-system get volumes.longhorn.io,pods` |
| 502/504 from the gateway | pod not Ready, or service port/name mismatch with the route |
| 404 from the gateway | hostname in the route does not match the DNS name |
| TLS error on a new hostname | name is not a single label under `nikolov.fyi`, or the wildcard cert is expired |
| Everything down | single node: check the machine first (`ping`, Talos console), not Kubernetes |
| Nextcloud login "untrusted domain" | `trusted_domains` in the app config vs the hostname used |
| Prometheus evictions | 25 GiB PVC with `retentionSize: 20GB`; reduce retention or grow the volume |

## Updating an image or chart

1. Change the pinned tag/version in the app directory (image tag, `chart.spec.version`, or the
   OCIRepository tag for app-template/Cilium/CNPG).
2. Open a PR, read the diff, merge.
3. Watch `kubectl -n flux-system get kustomization <app>` and the app's pods.
4. Platform components (Cilium, Longhorn, CloudNativePG, Envoy Gateway, cert-manager, Flux itself)
   are worth doing one at a time, with a working `talosctl` and a fresh Longhorn backup in hand.

Longhorn and Cilium upgrades are the two that can take the cluster down rather than an app; treat
them as maintenance windows.

## Recovering from a lost node

Full recovery order — Talos install, Git, volumes — is in
[Storage and backups](storage-and-backups.md#restoring-volumes) and the README's recovery section.
The short version: reinstall Talos from the schematic, restore the node's disk UUIDs, restore
volumes with the script, then let Flux rebuild everything else from `main`.
