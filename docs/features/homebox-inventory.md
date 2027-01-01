# Homebox — the household ingredient inventory

- Status: proposed
- ADR: docs/adr/ADR-0023-homebox-inventory.md
- Requested by: Nikolay, 2027-01-01, Home Ops
- Owner of the build: Bugsy
- Validated by: Quinn (see the Verdict section at the end)

## Goal

One shared list of what ingredients are in the house — what, how much, and where (fridge, freezer, pantry)
— reachable at `https://homebox-lan.nikolov.fyi` from a phone in the kitchen and from a laptop, with a
photo and a receipt attachable to any item. Today that list exists only in people's heads; Mealie holds
recipes and cannot hold stock. This change delivers the app, wired the way every other app in this repo
is wired: Flux, app-template, CloudNativePG, Longhorn, Doppler, Gatus, LAN-only.

## Non-goals

- **No expiry tracking.** Homebox 0.27.1 has no best-before field that drives anything, so there is no
  "what goes off this week" view and nothing auto-fills a shopping list. This is a recorded cost of the
  decision (ADR-0023), not a bug to fix in review.
- **No shopping list.** Mealie keeps its recipe-derived shopping list. Duplicating it here would make
  the family type the same thing twice.
- **No Grocy.** Branch `design/grocy-household` is abandoned by ADR-0023: do not merge it, do not port
  anything from it, and ask Nikolay before deleting it.
- **No agent or MCP integration.** The API is exposed and an API key can be minted later; no consumer
  ships in this change.
- **No barcode scanner, no Home Assistant integration or voice skill, no public exposure, no second
  hostname, no OIDC** in this cut.
- **No database backups beyond what exists repo-wide.** Adding a `ScheduledBackup`/Barman object store is
  a separate change for every CNPG cluster, not this one.

## Acceptance criteria

1. `kubectl get ns homebox` shows `Active`, and the namespace is declared in
   `kubernetes/infrastructure/namespaces/namespaces.yaml` (not created by the app directory).
2. `flux get kustomizations homebox` is `Ready=True`; `clusters/home-ops/flux-system/kustomization.yaml`
   lists `homebox.yaml`; the Kustomization `dependsOn: infrastructure` and targets `./kubernetes/apps/homebox`.
3. `kubectl -n homebox get cluster homebox-postgres` reaches `Cluster in healthy state`, one instance,
   with a `Bound` 10 GiB `longhorn` PVC (`homebox-postgres-1`), bootstrapped as database and owner
   `homebox` from secret `homebox`.
4. `kubectl -n homebox get externalsecret homebox` is `SecretSynced=True`; the resulting Secret
   `homebox` has `type: kubernetes.io/basic-auth`, and the byte length of its
   `HBOX_AUTH_API_KEY_PEPPER` key is ≥ 32. The value itself is never printed, logged or pasted anywhere.
5. `kubectl -n homebox get deploy homebox -o jsonpath='{.spec.template.spec.containers[0].image}'` prints
   exactly `ghcr.io/sysadminsmedia/homebox:0.27.1-rootless@sha256:6bb4472e91d3084d292ce654772e26df765d01aa0d38aa7077a7bb07b7d44ac7`.
6. `kubectl -n homebox exec deploy/homebox -- id -u` prints `65532`, and the pod runs with
   `allowPrivilegeEscalation: false` and an empty capability set.
7. `kubectl -n homebox exec deploy/homebox -- printenv` shows `HBOX_MODE=production`,
   `HBOX_DATABASE_DRIVER=postgres`, `HBOX_DATABASE_HOST=homebox-postgres-rw`,
   `HBOX_DATABASE_DATABASE=homebox`, `HBOX_DATABASE_SSL_MODE=disable`, `HBOX_STORAGE_CONN_STRING=file:///data/`,
   `HBOX_OPTIONS_GITHUB_RELEASE_CHECK=false`, `HBOX_OPTIONS_ALLOW_ANALYTICS=false` — and the three
   credential variables come from `secretKeyRef` (asserted from the Deployment spec, not printed).
8. `curl -sI https://homebox-lan.nikolov.fyi` reaches the app (HTTP/2 200 on `/`), and
   `curl -sI http://homebox-lan.nikolov.fyi` answers `301` to the https URL.
9. `curl -s https://homebox-lan.nikolov.fyi/api/v1/status` returns `200` with `"health": true` without a
   token, and `curl -s -o /dev/null -w '%{http_code}' https://homebox-lan.nikolov.fyi/api/v1/entities`
   returns `401` without a token and `200` with `Authorization: Bearer hb_…`.
10. Two ordered merges, both verified: on the first deploy `/api/v1/status` reports
    `"allowRegistration": true`; after Nikolay registers the first account and reports back, the second
    merge sets `HBOX_OPTIONS_ALLOW_REGISTRATION: "false"`, the same endpoint reports `false`, and the
    sign-in page has no "Create account" link. Invite links from **Collection → Invites** still create
    accounts for the family.
11. Owner step verified by API: `GET /api/v1/entities/tree` (bearer key) contains `Kitchen` with children
    `Fridge`, `Freezer`, `Pantry`, and at least five items exist, each with a `quantity`.
12. Data outlives the pod: item count from `GET /api/v1/entities` is identical before and after
    `kubectl -n homebox delete pod -l app.kubernetes.io/name=homebox`, and identical again after deleting
    the CNPG pod `homebox-postgres-1` and waiting for it to return.
13. An uploaded photo survives a pod replacement and appears on the volume:
    `kubectl -n homebox exec deploy/homebox -- ls -R /data/.data | head` lists at least one file.
14. `kubectl -n homebox exec homebox-postgres-1 -- psql -U homebox -d homebox -c '\dt'` lists the Homebox
    tables, and the app log contains no migration error at startup.
15. Gatus shows `APP_HOMEBOX` green within two minutes of the route accepting traffic
    (`APP_HOMEBOX` present in `kubernetes/apps/gatus/configmap.yaml`, `[STATUS] < 400` on
    `https://homebox-lan.nikolov.fyi/api/v1/status`).
16. A revert cannot destroy the inventory: the `homebox` CNPG `Cluster` carries
    `kustomize.toolkit.fluxcd.io/prune: Disabled`, and the `homebox-data` PVC carries both
    `retain: true` and the same annotation in the HelmRelease values.
17. `docs/applications.md` has the inventory row plus a per-app note, and
    `docs/storage-and-backups.md` lists `homebox-postgres` in the database table — changed in the same PR.
18. `git diff` against `origin/main` contains no credential value, only Doppler key names
    (`HOMEBOX_PG_PASS`, `HOMEBOX_API_KEY_PEPPER`).

## Design

Decision from ADR-0023, applied. Nothing here is optional; names are part of the contract.

### Files

| Path | Change |
| --- | --- |
| `kubernetes/infrastructure/namespaces/namespaces.yaml` | add namespace `homebox` |
| `kubernetes/apps/homebox/kustomization.yaml` | new — resources `externalsecret.yaml`, `cluster-postgres.yaml`, `helmrelease.yaml` |
| `kubernetes/apps/homebox/externalsecret.yaml` | new |
| `kubernetes/apps/homebox/cluster-postgres.yaml` | new |
| `kubernetes/apps/homebox/helmrelease.yaml` | new |
| `clusters/home-ops/flux-system/homebox.yaml` | new Flux Kustomization |
| `clusters/home-ops/flux-system/kustomization.yaml` | list `homebox.yaml` |
| `kubernetes/apps/gatus/configmap.yaml` | add endpoint `APP_HOMEBOX` |
| `docs/applications.md` | inventory row + per-app note |
| `docs/storage-and-backups.md` | database table row for `homebox-postgres` |
| `docs/features/homebox-inventory.md` | this file; `Status` flips to `accepted` by Quinn |

### Secret — one ExternalSecret, one Secret

The repo rule is one ExternalSecret per app. Homebox needs two values, so they share one Secret: CNPG
only reads `username`/`password`, the app reads all three keys. `kubernetes/apps/homebox/externalsecret.yaml`:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: homebox
  namespace: homebox
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: doppler
  target:
    name: homebox
    creationPolicy: Owner
    template:
      engineVersion: v2
      type: kubernetes.io/basic-auth
      data:
        username: homebox
        password: "{{ .HOMEBOX_PG_PASS }}"
        # HMAC key for stored API keys. Rotating it invalidates every issued key.
        HBOX_AUTH_API_KEY_PEPPER: "{{ .HOMEBOX_API_KEY_PEPPER }}"
  data:
    - secretKey: HOMEBOX_PG_PASS
      remoteRef:
        key: HOMEBOX_PG_PASS
    - secretKey: HOMEBOX_API_KEY_PEPPER
      remoteRef:
        key: HOMEBOX_API_KEY_PEPPER
```

### Database — CloudNativePG, same shape as `mealie-postgres`

`kubernetes/apps/homebox/cluster-postgres.yaml` — one instance, Longhorn, no TLS (hence
`HBOX_DATABASE_SSL_MODE: disable` in the app), and protected from pruning:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: homebox-postgres
  namespace: homebox
  annotations:
    kustomize.toolkit.fluxcd.io/prune: Disabled
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie
  enableSuperuserAccess: false
  storage:
    size: 10Gi
    storageClass: longhorn
  resources:
    requests: { cpu: 100m, memory: 256Mi }
    limits: { memory: 1Gi }
  affinity:
    enablePodAntiAffinity: false
  bootstrap:
    initdb:
      database: homebox
      owner: homebox
      encoding: UTF8
      secret:
        name: homebox
```

### App — app-template 5.4.0

`kubernetes/apps/homebox/helmrelease.yaml`, `chartRef` `OCIRepository/app-template` in `flux-system`,
`interval: 30m`, `install.remediation.retries: -1`, `upgrade.cleanupOnFail: true` +
`remediation.strategy: rollback`. Values contract:

```yaml
global:
  createDefaultServiceAccount: false
defaultPodOptions:
  automountServiceAccountToken: false
  securityContext:
    runAsUser: 65532
    runAsGroup: 65532
    fsGroup: 65532
    fsGroupChangePolicy: OnRootMismatch
controllers:
  main:
    strategy: Recreate            # RWO attachments volume; also keeps one writer
    containers:
      app:
        image:
          repository: ghcr.io/sysadminsmedia/homebox
          tag: 0.27.1-rootless
          digest: sha256:6bb4472e91d3084d292ce654772e26df765d01aa0d38aa7077a7bb07b7d44ac7
          pullPolicy: IfNotPresent
        env:
          TZ: Europe/Copenhagen
          HBOX_MODE: production
          HBOX_WEB_PORT: "7745"
          HBOX_OPTIONS_HOSTNAME: https://homebox-lan.nikolov.fyi
          HBOX_OPTIONS_ALLOW_REGISTRATION: "true"   # merge 1; "false" in merge 2
          HBOX_OPTIONS_TRUST_PROXY: "true"
          HBOX_OPTIONS_GITHUB_RELEASE_CHECK: "false"
          HBOX_OPTIONS_ALLOW_ANALYTICS: "false"
          HBOX_DATABASE_DRIVER: postgres
          HBOX_DATABASE_HOST: homebox-postgres-rw
          HBOX_DATABASE_PORT: "5432"
          HBOX_DATABASE_DATABASE: homebox
          HBOX_DATABASE_SSL_MODE: disable
          HBOX_DATABASE_USERNAME:
            valueFrom: { secretKeyRef: { name: homebox, key: username } }
          HBOX_DATABASE_PASSWORD:
            valueFrom: { secretKeyRef: { name: homebox, key: password } }
          HBOX_AUTH_API_KEY_PEPPER:
            valueFrom: { secretKeyRef: { name: homebox, key: HBOX_AUTH_API_KEY_PEPPER } }
          HBOX_STORAGE_CONN_STRING: file:///data/
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: ["ALL"]
        ports:
          - name: http
            containerPort: 7745
        probes:
          readiness:
            type: HTTP
            path: /api/v1/status
            port: http
          liveness:
            type: HTTP
            path: /api/v1/status
            port: http
            spec:
              initialDelaySeconds: 60
              periodSeconds: 30
        resources:
          requests: { cpu: 50m, memory: 128Mi }
          limits: { memory: 512Mi }
service:
  main:
    ports:
      http:
        port: 7745
route:
  main:
    hostnames: [homebox-lan.nikolov.fyi]
    parentRefs:
      - { group: gateway.networking.k8s.io, kind: Gateway, name: envoy-internal, namespace: network, sectionName: https }
  redirect:                      # http -> https 301, same hostname
    hostnames: [homebox-lan.nikolov.fyi]
    parentRefs:
      - { group: gateway.networking.k8s.io, kind: Gateway, name: envoy-internal, namespace: network, sectionName: http }
    rules:
      - filters:
          - type: RequestRedirect
            requestRedirect: { scheme: https, statusCode: 301 }
        matches:
          - path: { type: PathPrefix, value: / }
persistence:
  data:
    forceRename: homebox-data
    type: persistentVolumeClaim
    accessMode: ReadWriteOnce
    size: 5Gi
    storageClass: longhorn
    retain: true
    annotations:
      kustomize.toolkit.fluxcd.io/prune: Disabled
    globalMounts:
      - path: /data
```

Renovate's `helm-values` manager already covers `kubernetes/apps/*/helmrelease.yaml`, so it will bump
`tag` and `digest` together; do not add a Renovate rule for this image.

### Flux wiring

`clusters/home-ops/flux-system/homebox.yaml` follows `mealie.yaml` exactly (`interval: 10m`,
`path: ./kubernetes/apps/homebox`, `prune: true`, `targetNamespace: homebox`, `dependsOn: infrastructure`,
`wait: true`, `timeout: 10m`), and the file name is added to that directory's `kustomization.yaml`.

### Data model the family will use

- Locations: `Kitchen` → `Fridge`, `Freezer`, `Pantry` (plus `Cellar` if Nikolay wants it).
- Item type stays Homebox's default; **do not create custom entity types**, and **do not put anything
  load-bearing in custom fields** — upstream still documents only *Text* as a supported field type, with
  integer/boolean/timestamp marked "future".
- `quantity` is the native field and is what "how much" means; tags carry categories (`dry`, `frozen`,
  `spice`, `baking`, …).
- Photos/receipts are attachments on the item and land in `/data/.data` on the Longhorn volume.

### Rollout order

1. PR 1: everything above with `HBOX_OPTIONS_ALLOW_REGISTRATION: "true"`. Nikolay merges.
2. Nikolay registers the first account (it becomes the collection owner), creates the locations, seeds
   items, and reports back.
3. PR 2: flip the value to `"false"`. Nikolay merges. Family joins through invite links thereafter.

## Failure behaviour

| Fault | What the operator sees | Fix |
| --- | --- | --- |
| CNPG cluster not ready / database missing | `homebox` pod in `CrashLoopBackOff`, logs contain the driver's connection error (`failed to connect`, `database "homebox" does not exist`); probe never passes so the route answers 503; Gatus fires `APP_HOMEBOX` after 3 failures | `kubectl -n homebox get cluster homebox-postgres`, `kubectl -n homebox logs homebox-postgres-1` |
| Wrong `HBOX_DATABASE_SSL_MODE` (default `require`) | startup log says the server does not support SSL; pod CrashLoopBackOff | set `disable`; the cluster here has no TLS |
| Doppler key missing or renamed | `kubectl -n homebox get externalsecret homebox` → `SecretSynced=False`, message names the missing key; pod CrashLoop with `HBOX_AUTH_API_KEY_PEPPER must be at least 32 bytes` | create the key in Doppler `home-ops/prd`, `annotate externalsecret homebox force-sync="$(date +%s)" --overwrite` |
| Image tag or digest typo, or a digest that is not that tag | `ImagePullBackOff` / `ErrImagePull` in namespace `homebox` only; Flux HelmRelease `Ready=False` with the pull error | correct the pin; the rest of the cluster is untouched |
| Attachments volume unbound | pod `Pending`, event `FailedAttachVolume` or unbound PVC; app never serves | check Longhorn (`kubectl -n longhorn-system get volumes.longhorn.io`) |
| Registration left open by mistake | `/api/v1/status` reports `"allowRegistration": true`; any LAN client can create their own empty collection (it cannot read the family's) | merge the flip to `"false"` |
| Pepper rotated | every issued API key returns 401; no data loss | mint a new key in Profile → API Keys, update the consumer's Doppler entry |
| App bumped past a schema-breaking release | pod CrashLoop at startup with a goose migration error | restore the previous digest and a pre-bump Longhorn snapshot; see Test plan |
| Rollback of the whole change | revert the merge; Flux prunes the HelmRelease and Service, but the `homebox-data` PVC (`retain: true` + prune-disabled) and the CNPG cluster (prune-disabled) stay, so the inventory survives | re-merge to bring it back; delete the leftovers by hand only when the data is genuinely unwanted |

## Test plan

Run in the `developer` profile (cluster wrappers on `PATH`), after `flux reconcile kustomization flux-system`
and `flux reconcile kustomization homebox`.

```sh
kubectl get ns homebox                                        # criterion 1
flux get kustomizations homebox                               # 2
kubectl -n homebox get cluster,pods,pvc                       # 3
kubectl -n homebox get externalsecret homebox                 # 4
kubectl -n homebox get secret homebox -o jsonpath='{.type}'; echo
kubectl -n homebox get secret homebox -o jsonpath='{.data.HBOX_AUTH_API_KEY_PEPPER}' | base64 -d | wc -c   # >= 32, value never echoed
kubectl -n homebox get deploy homebox -o jsonpath='{.spec.template.spec.containers[0].image}'; echo      # 5
kubectl -n homebox exec deploy/homebox -- id -u               # 6 -> 65532
kubectl -n homebox exec deploy/homebox -- printenv | grep -E '^HBOX_(MODE|DATABASE_(DRIVER|HOST|DATABASE|SSL_MODE)|STORAGE_CONN_STRING|OPTIONS_(GITHUB_RELEASE_CHECK|ALLOW_ANALYTICS))='   # 7
curl -sI https://homebox-lan.nikolov.fyi | head -1            # 8 (200)
curl -sI http://homebox-lan.nikolov.fyi  | head -1            # 8 (301)
curl -s https://homebox-lan.nikolov.fyi/api/v1/status         # 9, 10 (health / allowRegistration)
curl -s -o /dev/null -w '%{http_code}\n' https://homebox-lan.nikolov.fyi/api/v1/entities                        # 401
curl -s -H "Authorization: Bearer $HOMEBOX_TOKEN" https://homebox-lan.nikolov.fyi/api/v1/entities/tree | jq    # 11
kubectl -n homebox exec homebox-postgres-1 -- psql -U homebox -d homebox -c '\dt'                            # 14
kubectl -n homebox exec deploy/homebox -- ls -R /data/.data | head                                            # 13
kubectl -n homebox get cluster homebox-postgres -o jsonpath='{.metadata.annotations}'; echo                  # 16
kubectl -n homebox get pvc homebox-data -o jsonpath='{.metadata.annotations}'; echo                          # 16
```

Restart durability (criterion 12): record `jq '.items | length'` from `/api/v1/entities`, delete the app
pod, repeat; then `kubectl -n homebox delete pod homebox-postgres-1`, wait for `Cluster in healthy state`
and the app to come back, repeat again.

Before any later image bump (Renovate PR): note the current digest, take a Longhorn snapshot of
`homebox-postgres-1` and `homebox-data` via the Longhorn UI or `kubectl -n longhorn-system`, download one
`GET /api/v1/group/exports` archive, then merge. A migration failure without those is unrecoverable —
Homebox migrates forward only.

Nothing in this test plan is destructive to existing data. Deleting the namespace would be: it is a
`developer`-profile, owner-only action and must not be used to "reset" anything.

## Risks

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| Homebox is `0.x`; a minor bump changes the schema with no down-migration | Medium over a year | Inventory unusable until a restore | Pin tag+digest, Renovate `separateMajorMinor` + no automerge, snapshot and export before every bump (Test plan) |
| Postgres has no logical backup in this repo (no Barman, no `pg_dump`) | Backup gap is certain, data loss from it unlikely | A restore needs WAL replay from a crash-consistent volume | Download an export archive quarterly; adding `ScheduledBackup` is a separate repo-wide change |
| Data model has no expiry, so the fridge question the household actually asks stays unanswered | Certain (by design) | Nikolay re-opens the tool decision | Stated in advance in ADR-0023; exit path is Grocy (repo-built image) or KitchenOwl, both costed there |
| Single maintainer group / bus factor — `sysadminsmedia` is a small team, not one person; AGPL-3.0 | Low | No upgrades, no CVE fixes | `GET /api/v1/group/exports` (JSON+CSV zip, a few MB) imports into Grocy or KitchenOwl with column mapping in under an hour |
| Registry pull fails later (GHCR outage is fine, but tag deletion is not) | Low | Pod cannot reschedule after a node restart | Digest pin means a moved tag cannot change our image; a missing blob needs a bump to a live tag |
| Registration window left open between the two merges | Low | Strangers on the LAN create their own collections (no access to family data) | Criterion 10 checks `allowRegistration`; the window is one working session |
| Doppler key lost, so the pepper cannot be reproduced | Low | All API keys reissued, no data loss | Record in Doppler only; rotation is a deliberate act, not a recovery step |
| Single-node cluster: node down takes the inventory with it | Low | App offline, data intact | Accepted for every app in this repo |

## Open prerequisites for the owner

- **Doppler `home-ops/prd`:** add `HOMEBOX_PG_PASS` (`openssl rand -base64 24`) and
  `HOMEBOX_API_KEY_PEPPER` (`openssl rand -base64 48` — must be ≥ 32 bytes). Nikolay.
- **DNS:** add `homebox-lan.nikolov.fyi` → `10.50.10.60` in UniFi (the wildcard certificate already
  covers the name; the record is not automatic). Nikolay or the Subnet Sheriff.
- **Merge 1** of the implementation PR, then register the first account at
  `https://homebox-lan.nikolov.fyi` and report back. Nikolay.
- **Seed the inventory:** locations `Kitchen/Fridge`, `Kitchen/Freezer`, `Kitchen/Pantry` plus the first
  five items. Nikolay.
- **Merge 2** closing registration, and later minting the API key (`hb_…`) if an agent needs one —
  store it as `HOMEBOX_API_KEY` in Doppler, never in a file. Nikolay.

## Verdict

(Quinn appends here: PASS/FAIL, date, evidence pointers. Nobody else edits this section.)
