# Feature — Grocy for household stock and shopping

- Status: proposed
- ADR: `docs/adr/ADR-0002-grocy-household.md`
- Requested by: Nikolay, 2027-01-01, Home Ops
- Owner of the build: Bugsy
- Validated by: Quinn (see the Verdict section at the end)

## Goal

Nikolay gets Grocy 4.8.1 in the cluster on `grocy-lan.nikolov.fyi`: what is in the fridge, freezer and
pantry, what expires next, what has fallen below its minimum and therefore belongs on the shopping list,
plus Grocy's chores, tasks, equipment and battery modules. He notices it exists when the hostname answers
in the browser, the stock page lists a product he added, and Gatus shows a green `APP_GROCY` check.

Recipes and meal plans stay in Mealie (ADR-0001). This app does not replace it and must not become a
second recipe store.

## Non-goals

- **No recipe or meal-plan data in Grocy.** `FEATURE_FLAG_RECIPES` and `FEATURE_FLAG_RECIPES_MEALPLAN` are
  off. Do not migrate Mealie content, do not add a Grocy → Mealie bridge, do not enable the flags "to see
  what it looks like".
- **No agent integration.** No `Grocy API` skill, no MCP wrapper, no scheduler that reads Grocy. The API
  is reachable and an API key can be minted in the UI, but wiring a kitchen agent to it is a separate
  feature doc.
- **No Home Assistant integration** (calendar entity, todo sync, expiry notifications over ntfy). Later.
- **No image build automation.** Grocy releases are bumped by hand (see Updating in the Design section).
  Do not add a Renovate custom manager for `GROCY_VERSION`: Renovate would open a PR for a tag that no
  build ever produced.
- **No `grocy.nikolov.fyi` hostname.** LAN name only.
- **No Postgres.** Grocy 4.8.1 has no Postgres driver; do not add a CloudNativePG cluster for it.

## Acceptance criteria

1. **Namespace.** `kubernetes/infrastructure/namespaces/namespaces.yaml` declares namespace `grocy` and
   `kubectl get ns grocy` shows it `Active` with no Pod Security labels.
2. **Image is ours and pinned.** `kubectl -n grocy get deploy grocy -o jsonpath='{.spec.template.spec.containers[0].image}'`
   prints `forgejo-lan.nikolov.fyi/ninik/grocy:4.8.1`, and the release notes/PR body record the pushed
   digest (`docker inspect --format '{{index .RepoDigests 0}}'`). Never `:latest`.
3. **Image provenance is reproducible.** `kubernetes/apps/grocy/image/Dockerfile` pins
   `ARG GROCY_VERSION=4.8.1`, downloads `…/releases/download/v${GROCY_VERSION}/grocy_${GROCY_VERSION}.zip`
   and fails the build unless `sha256sum` equals
   `5fa8724ae2441f327c319c9b21ff2e583f09d9458f77f44cc78ff980d6e938e0`. The image carries
   `LABEL org.opencontainers.image.version="4.8.1"` and a working `/var/www/html/public/index.php`.
4. **HelmRelease shape.** `kubernetes/apps/grocy/helmrelease.yaml` is
   `helm.toolkit.fluxcd.io/v2` with `chartRef: OCIRepository app-template` in `flux-system`,
   `controllers.main.strategy: Recreate`, one container named by app-template's default, `ports.http`
   `containerPort: 80`, a memory limit set, and `imagePullSecrets` from `defaultPodOptions` — copy that
   part from `kubernetes/apps/training/helmrelease.yaml`.
5. **Registry credential.** `kubernetes/apps/grocy/externalsecret.yaml` templates Doppler
   `FORGEJO_REGISTRY_AUTH` into a `kubernetes.io/dockerconfigjson` secret, exactly as
   `kubernetes/apps/training/externalsecret.yaml` does. `kubectl -n grocy get externalsecret` →
   `SecretSynced: True`.
6. **State on one volume.** `kubectl -n grocy get pvc grocy-data` is `Bound`, `5Gi`, storage class
   `longhorn`. The container runs with `GROCY_DATAPATH=/var/www/grocy-data` and mounts `grocy-data` there;
   after the first HTTP request, `kubectl -n grocy exec deploy/grocy -- ls -l /var/www/grocy-data` lists
   `config.php`, `grocy.db` and `viewcache/`. Nothing writes to the image's own `data/` directory.
7. **Configuration is in the HelmRelease, not a config file.** `kubectl -n grocy exec deploy/grocy -- printenv`
   shows `GROCY_DATAPATH=/var/www/grocy-data`, `GROCY_MODE=production`, `GROCY_BASE_URL=https://grocy-lan.nikolov.fyi/`,
   `GROCY_CURRENCY=EUR`, and the four flags `GROCY_FEATURE_FLAG_RECIPES=false`,
   `GROCY_FEATURE_FLAG_RECIPES_MEALPLAN=false`, `GROCY_FEATURE_FLAG_LABEL_PRINTER=false`,
   `GROCY_FEATURE_FLAG_THERMAL_PRINTER=false`.
8. **Flags took effect.** The rendered UI has no *Recipes* entry in the sidebar
   (`curl -sk https://grocy-lan.nikolov.fyi/ -H 'Cookie: …'` is not required: Grocy's own
   `GET /api/system/config/1` with the API key returns the resolved `FEATURE_FLAG_RECIPES` as `false`).
9. **Route, internal only.** `kubectl -n grocy get httproute` shows hostname `grocy-lan.nikolov.fyi` only,
   `parentRefs` `network/envoy-internal` `sectionName: https`, plus a redirect route on `sectionName: http`
   returning 301. No `grocy.nikolov.fyi`, no other gateway, no public host, no reference to a domain
   outside `nikolov.fyi`.
10. **Serves over the gateway before DNS exists.** `curl -sk -o /dev/null -w '%{http_code}' --resolve grocy-lan.nikolov.fyi:443:10.50.10.60 https://grocy-lan.nikolov.fyi/`
    returns `200` or `302`, and the same URL on port 80 returns `301`.
11. **DNS record live.** `getent hosts grocy-lan.nikolov.fyi` (or a query to `10.50.10.1`) returns
    `10.50.10.60`, and `curl -sI https://grocy-lan.nikolov.fyi/` without `--resolve` returns 200/302. The
    Subnet Sheriff owns this half and confirms it in the channel.
12. **Auth is real.** An unauthenticated `GET /api/system/info` returns 401; with
    `-H "GROCY-API-KEY: $GROCY_API_KEY"` it returns 200. The `admin`/`admin` default has been changed by
    Nikolay (he reports it in the channel; the spec does not require the password anywhere).
13. **Backup covers the volume.** `kubectl -n longhorn-system get volume -o wide` shows the volume behind
    `grocy-data` carrying the `daily-backup` recurring job, and after the first 00:30 run
    `kubectl -n longhorn-system get backups.longhorn.io` lists a backup whose `status.volumeName` is that
    volume and `status.state` is `Completed`.
14. **Flux wiring.** `clusters/home-ops/flux-system/grocy.yaml` uses `path: ./kubernetes/apps/grocy`,
    `targetNamespace: grocy`, `dependsOn: infrastructure`, and is listed in that directory's
    `kustomization.yaml`. `kubectl -n flux-system get kustomization grocy` → `Ready: True`, and
    `kubectl -n flux-system get kustomization flux-system` → `Ready: True`.
15. **Monitored and inventoried.** `kubernetes/apps/gatus/configmap.yaml` has an `APP_GROCY` endpoint on
    `https://grocy-lan.nikolov.fyi/api/system/info` with `[STATUS] < 400` and the ntfy alert, and
    `docs/applications.md` gains the table row plus a paragraph in the app notes.
16. **No secrets in Git.** `grep -rEi 'password|api-key|GROCY-API-KEY: [A-Za-z0-9]' kubernetes/apps/grocy`
    finds nothing but the ExternalSecret's key *names*. The registry token is referenced as
    `FORGEJO_REGISTRY_AUTH`, never inlined.
17. **Main stays protected.** All of the above arrives as one branch plus a PR against `main`; merging is
    Nikolay's call.

## Design

### Files

| Path | What |
| --- | --- |
| `kubernetes/infrastructure/namespaces/namespaces.yaml` | append namespace `grocy` |
| `kubernetes/apps/grocy/kustomization.yaml` | resources: `externalsecret.yaml`, `helmrelease.yaml` |
| `kubernetes/apps/grocy/externalsecret.yaml` | `FORGEJO_REGISTRY_AUTH` → dockerconfigjson (copy of `training`) |
| `kubernetes/apps/grocy/helmrelease.yaml` | app-template 5.4.0, one container, PVC, two routes |
| `kubernetes/apps/grocy/image/Dockerfile` | `php:8.5-apache-trixie` + Grocy release |
| `kubernetes/apps/grocy/image/entrypoint.sh` | seed `config.php`, then `apache2-foreground` |
| `kubernetes/apps/grocy/image/build.sh` | build on Fenrir, push to Forgejo, print the digest |
| `clusters/home-ops/flux-system/grocy.yaml` | Flux Kustomization |
| `clusters/home-ops/flux-system/kustomization.yaml` | add `- grocy.yaml` |
| `kubernetes/apps/gatus/configmap.yaml` | `APP_GROCY` endpoint |
| `docs/applications.md`, `docs/secrets.md` | inventory row, note, `GROCY_API_KEY` row |

### Container image

```dockerfile
FROM php:8.5-apache-trixie
ARG GROCY_VERSION=4.8.1
ARG GROCY_SHA256=5fa8724ae2441f327c319c9b21ff2e583f09d9458f77f44cc78ff980d6e938e0
# Grocy's required extensions: fileinfo pdo_sqlite ctype zlib mbstring gd intl
RUN apt-get update && apt-get install -y --no-install-recommends \
      libicu-dev libpng-dev libjpeg62-turbo-dev libfreetype6-dev libzip-dev unzip curl \
 && docker-php-ext-configure gd --with-freetype --with-jpeg \
 && docker-php-ext-install -j"$(nproc)" gd intl \
 && a2enmod rewrite headers \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /var/www/html
RUN curl -fsSLo /tmp/grocy.zip \
      "https://github.com/grocy/grocy/releases/download/v${GROCY_VERSION}/grocy_${GROCY_VERSION}.zip" \
 && echo "${GROCY_SHA256}  /tmp/grocy.zip" | sha256sum -c - \
 && unzip -q /tmp/grocy.zip -d /var/www/html \
 && rm /tmp/grocy.zip \
 && chown -R www-data:www-data /var/www/html
LABEL org.opencontainers.image.title="grocy" org.opencontainers.image.version="${GROCY_VERSION}"
COPY entrypoint.sh /usr/local/bin/grocy-entrypoint
COPY apache-grocy.conf /etc/apache2/conf-available/grocy.conf
RUN a2enconf grocy && chmod +x /usr/local/bin/grocy-entrypoint
ENTRYPOINT ["/usr/local/bin/grocy-entrypoint"]
CMD ["apache2-foreground"]
```

`apache-grocy.conf` (new file next to the Dockerfile — the archive unpacks to the webroot root, and only
`public/` may be served):

```apache
<Directory /var/www/html/public>
    Options -Indexes +FollowSymLinks
    AllowOverride All
    Require all granted
</Directory>
DocumentRoot /var/www/html/public
```

`entrypoint.sh`:

```sh
#!/bin/sh
set -eu
DATADIR="${GROCY_DATAPATH:-/var/www/html/data}"
mkdir -p "$DATADIR/viewcache" "$DATADIR/plugins"
[ -f "$DATADIR/config.php" ] || cp /var/www/html/config-dist.php "$DATADIR/config.php"
chown -R www-data:www-data "$DATADIR"
exec docker-php-entrypoint "$@"
```

Do not bake a `config.php` with secrets or settings into the image: settings come from `GROCY_*` env vars,
which Grocy gives priority over `config.php` and over `config-dist.php` defaults
(`helpers/extensions.php`, `Setting()` → `getenv('GROCY_' . $name)`; `false`/`true` strings are coerced to
booleans by `ExternalSettingValue()`).

### HelmRelease values (the parts that are the contract)

```yaml
    defaultPodOptions:
      automountServiceAccountToken: false
      imagePullSecrets:
        - name: grocy-registry          # from the ExternalSecret
    controllers:
      main:
        strategy: Recreate              # SQLite: never two writers
        containers:
          app:
            image:
              repository: forgejo-lan.nikolov.fyi/ninik/grocy
              tag: 4.8.1
            env:
              TZ: Europe/Copenhagen
              GROCY_DATAPATH: /var/www/grocy-data
              GROCY_MODE: production
              GROCY_BASE_URL: https://grocy-lan.nikolov.fyi/
              GROCY_CURRENCY: EUR
              GROCY_DEFAULT_LOCALE: en
              GROCY_FEATURE_FLAG_RECIPES: "false"
              GROCY_FEATURE_FLAG_RECIPES_MEALPLAN: "false"
              GROCY_FEATURE_FLAG_LABEL_PRINTER: "false"
              GROCY_FEATURE_FLAG_THERMAL_PRINTER: "false"
            ports:
              - name: http
                containerPort: 80
            probes:
              readiness:
                enabled: true
                type: HTTP
                port: http
                path: /
                spec: { initialDelaySeconds: 15 }
              liveness:
                enabled: true
                type: HTTP
                port: http
                path: /
            resources:
              requests: { cpu: 10m, memory: 128Mi }
              limits:   { memory: 512Mi }
    service:
      main:
        ports:
          http:
            port: 80
    route:
      main:
        hostnames: [grocy-lan.nikolov.fyi]
        parentRefs: [{ group: gateway.networking.k8s.io, kind: Gateway, name: envoy-internal, namespace: network, sectionName: https }]
      redirect:   # sectionName: http, 301 to https — same shape as kubernetes/apps/vikunja/helmrelease.yaml
    persistence:
      data:
        forceRename: grocy-data
        type: persistentVolumeClaim
        accessMode: ReadWriteOnce
        size: 5Gi
        storageClass: longhorn
        globalMounts: [{ path: /var/www/grocy-data }]
```

`GROCY_BASE_URL` keeps the trailing slash: Grocy builds absolute URLs from it, and a missing slash
produces `/dashboard`-style links that break behind the gateway.

### Build and push (Fenrir, Forgejo registry)

```sh
cd kubernetes/apps/grocy/image
tar cz Dockerfile apache-grocy.conf entrypoint.sh build.sh \
  | ssh 10.50.10.160 'mkdir -p /tmp/grocy-build && tar xz -C /tmp/grocy-build'
ssh 10.50.10.160 'cd /tmp/grocy-build && docker build --build-arg GROCY_VERSION=4.8.1 -t forgejo-lan.nikolov.fyi/ninik/grocy:4.8.1 .'
ssh 10.50.10.160 'docker login forgejo-lan.nikolov.fyi -u ninik --password-stdin' < ~/.config/forge-token
ssh 10.50.10.160 'docker push forgejo-lan.nikolov.fyi/ninik/grocy:4.8.1 && docker inspect --format "{{index .RepoDigests 0}}" forgejo-lan.nikolov.fyi/ninik/grocy:4.8.1'
```

`build.sh` wraps the three commands above and refuses to push if the digest is empty. A local smoke test
before pushing: `docker run --rm forgejo-lan.nikolov.fyi/ninik/grocy:4.8.1 sh -c 'php -m | grep -E "pdo_sqlite|gd|intl" && test -f /var/www/html/public/index.php'`.

### Updating Grocy later

Bump `GROCY_VERSION` and `GROCY_SHA256` (from the GitHub release asset digest), bump the `tag` in the
HelmRelease, rebuild and push with `build.sh`, then merge. Record it in `docs/applications.md` next to the
version. The SQLite schema migrates on the first request after the version change; take a Longhorn
snapshot (`kubectl -n longhorn-system … snapshot create`) before merging.

## Failure behaviour

| Situation | What the operator sees | Recovery |
| --- | --- | --- |
| Registry secret not synced (Doppler `FORGEJO_REGISTRY_AUTH` missing) | Pod `CreateContainerConfigError`, `secret "grocy-registry" not found`; ExternalSecret `SecretSyncedError` | add the Doppler key, wait for the next ESO retry (~7 min), delete the pod |
| Image tag does not exist in Forgejo | `ImagePullBackOff` with `manifest unknown` | run `build.sh`; the tag in the HelmRelease must match what was pushed |
| `config.php` never seeded (PVC mounted, entrypoint skipped) | container exits, log `Failed opening required '/var/www/grocy-data/config.php'` | confirm `command` was not overridden; the image's `ENTRYPOINT` must be the one running |
| Wrong `GROCY_BASE_URL` | app loads but every asset and API call 404s behind the gateway | fix the env var in the HelmRelease, `flux reconcile kustomization grocy --with-source` |
| Two pods on the PVC | second pod `Multi-Attach error` (Longhorn RWO) — `Recreate` prevents it | do not add an HPA or change the strategy |
| Disk full on the volume | Grocy returns 500, `longhorn_volume_actual_size_bytes` alert fires | grow the PVC (`allow volume expansion` is on); Grocy's own media is small, so this is the wrong place to look first |
| Migration failure after a version bump | 500 with a database error on every page; the old schema is intact on the volume | roll the HelmRelease back to the previous tag (data-compatible only to the old migrations — restore the pre-bump snapshot if not) |
| Route accepted, DNS missing | `getent hosts grocy-lan.nikolov.fyi` empty; `--resolve` proves the app is fine | Subnet Sheriff creates the record; do not debug the gateway |

Rollback of the whole app: revert the merge commit; Flux prunes the HelmRelease, namespace and PVC stay.

## Test plan

```sh
K="kubectl"; NS=grocy
$K -n $NS get deploy,pods,pvc,httproute,externalsecret,helmrelease
$K -n $NS exec deploy/grocy -- printenv | grep -E '^GROCY_'
$K -n $NS exec deploy/grocy -- ls -l /var/www/grocy-data
curl -sk -o /dev/null -w '%{http_code}\n' --resolve grocy-lan.nikolov.fyi:443:10.50.10.60 https://grocy-lan.nikolov.fyi/
curl -sk -o /dev/null -w '%{http_code}\n' --resolve grocy-lan.nikolov.fyi:80:10.50.10.60   http://grocy-lan.nikolov.fyi/
curl -sk -o /dev/null -w '%{http_code}\n' --resolve grocy-lan.nikolov.fyi:443:10.50.10.60 https://grocy-lan.nikolov.fyi/api/system/info   # 401
curl -sk -H "GROCY-API-KEY: $GROCY_API_KEY" --resolve grocy-lan.nikolov.fyi:443:10.50.10.60 \
     https://grocy-lan.nikolov.fyi/api/system/info | head -c 200                                                                     # 200 + JSON
getent hosts grocy-lan.nikolov.fyi                                                                                                    # 10.50.10.60
$K -n longhorn-system get backups.longhorn.io -o custom-columns=VOL:.status.volumeName,STATE:.status.state | grep -c Completed
```

Expected: all pods `Running`/`1/1`; PVC `Bound`; 200 (or 302 to `/login`) on https; 301 on http; 401 then
200 from the API; a `Completed` backup for the volume. A regression is any `ImagePullBackOff` after a
successful push, a 404 on `/api/system/info` (means the route or `BASE_URL` is wrong), or a missing
`grocy.db` on the volume after the first request.

Destructive steps requiring Nikolay, not Quinn: deleting the namespace or PVC, restoring the volume,
re-running the schema migration against a rolled-back image.

## Open prerequisites for the owner

- **Doppler `home-ops/prd`:** nothing new is needed for the app itself. `FORGEJO_REGISTRY_AUTH` already
  exists (used by `training`). `GROCY_API_KEY` is only needed when an agent is wired up later.
- **DNS:** internal record `grocy-lan.nikolov.fyi` → `10.50.10.60`. Subnet Sheriff.
- **First login:** `admin`/`admin` exists on the empty database. Nikolay changes it, sets
  `DEFAULT_PERMISSIONS`-based users if the family needs logins, and mints an API key if he wants one now.

## Risks

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| Nightly Longhorn backup catches the SQLite file mid-write (`-wal`/`-shm` torn) | medium | restored DB needs SQLite recovery or loses the last hours | take a snapshot before version bumps; verify a restore once per quarter; Grocy writes are tiny and the 00:30 window is idle |
| Nobody rebuilds the image when Grocy patches a CVE | medium | stale household app | update ritual in `docs/applications.md` and a Renovate disabled-rule comment naming the reason |
| Grocy's SQLite needs a single writer and someone adds an HPA/cron job later | low | `Multi-Attach error`, 500s | `strategy: Recreate` plus a comment in the HelmRelease |
| Recipe/meal-plan data drifts into Grocy anyway | medium | two stores, family confusion | feature flags off and non-goals above; revisit with a new ADR |
| Base image rebuild pulls a different PHP patch level than tested | low | Apache/PHP mismatch at runtime | pin the digest of `php:8.5-apache-trixie` in `build.sh` once proven; record it next to the tag |

## Verdict

(Quinn appends here: PASS/FAIL, date, evidence pointers. Nobody else edits this section.)
