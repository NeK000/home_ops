# Adding an application

The recipe the other apps follow. Eight files at most, four of them one-liners.

## 1. Namespace

`kubernetes/infrastructure/namespaces/namespaces.yaml` — append:

```yaml
---
apiVersion: v1
kind: Namespace
metadata:
  name: <app>
```

Only add Pod Security labels if the app needs them (`longhorn-system` and `monitoring` are
`privileged`; application namespaces stay unlabelled).

## 2. Directory

```
kubernetes/apps/<app>/
├── kustomization.yaml
├── externalsecret.yaml     # only if the app needs a credential
└── helmrelease.yaml
```

`kustomization.yaml`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - externalsecret.yaml
  - helmrelease.yaml
```

## 3. HelmRelease

Copy an existing app of similar shape (Vikunja or Gatus are the cleanest) and keep the skeleton:

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: <app>
  namespace: <app>
spec:
  interval: 30m
  chartRef:
    kind: OCIRepository
    name: app-template
    namespace: flux-system
  install:
    remediation:
      retries: -1
  upgrade:
    cleanupOnFail: true
    remediation:
      strategy: rollback
      retries: 3
  values:
    global:
      createDefaultServiceAccount: false
    defaultPodOptions:
      automountServiceAccountToken: false
    controllers:
      main:
        strategy: Recreate            # so a new pod never fights the old one for its PVC
        containers:
          app:
            image:
              repository: <repo>
              tag: <pinned tag>        # never :latest
              pullPolicy: IfNotPresent
            env:
              TZ: Europe/Copenhagen
            ports:
              - name: http
                containerPort: <port>
            probes:
              readiness:
                enabled: true
                type: HTTP
                port: http
                path: /
                spec:
                  initialDelaySeconds: 10
            resources:
              requests:
                cpu: 10m
                memory: 64Mi
              limits:
                memory: 256Mi      # memory limit is mandatory, CPU limit is not
    service:
      main:
        ports:
          http:
            port: <port>
    route:
      main:
        hostnames:
          - <app>.nikolov.fyi
          - <app>-lan.nikolov.fyi
        parentRefs:
          - group: gateway.networking.k8s.io
            kind: Gateway
            name: envoy-internal
            namespace: network
            sectionName: https
      redirect:
        hostnames:
          - <app>.nikolov.fyi
          - <app>-lan.nikolov.fyi
        parentRefs:
          - group: gateway.networking.k8s.io
            kind: Gateway
            name: envoy-internal
            namespace: network
            sectionName: http
        rules:
          - filters:
              - type: RequestRedirect
                requestRedirect:
                  scheme: https
                  statusCode: 301
            matches:
              - path:
                  type: PathPrefix
                  value: /
    persistence:
      data:                       # only for stateful apps
        type: persistentVolumeClaim
        accessMode: ReadWriteOnce
        size: 5Gi
        storageClass: longhorn
        globalMounts:
          - path: /data
```

## 4. Secret (if needed)

`kubernetes/apps/<app>/externalsecret.yaml`, using an existing file as the template — details in
[Secrets](secrets.md). Add the value to Doppler first, or the operator will report
`SecretSyncedError` and the pod will sit in `CreateContainerConfigError`.

## 5. Database (if needed)

Apps that need Postgres get a CloudNativePG cluster in their own namespace, `cluster-postgres.yaml`,
`instances: 1`, 10 GiB on `longhorn`, `enableSuperuserAccess: false`. The app connects to
`<app>-postgres-rw`. Do not add an in-cluster Postgres Deployment.

## 6. Flux Kustomization

`clusters/home-ops/flux-system/<app>.yaml`:

```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: <app>
  namespace: flux-system
spec:
  interval: 10m
  path: ./kubernetes/apps/<app>
  prune: true
  dependsOn:
    - name: infrastructure
  sourceRef:
    kind: GitRepository
    name: flux-system
  wait: true
  timeout: 10m
```

and list it in `clusters/home-ops/flux-system/kustomization.yaml`:

```yaml
  - <app>.yaml
```

A Kustomization that is not in that list never runs, no matter what else exists in the repo.

## 7. DNS

Add both hostnames pointing at `10.50.10.60` in UniFi/Cloudflare. The wildcard certificate already
covers them, so no cert-manager work is required for a single-label name under `nikolov.fyi`.

## 8. Network policy

`kubernetes/apps/<app>/networkpolicy.yaml` and list it in `kustomization.yaml`. Ingress is default-deny
in every application namespace (ADR-0022); the file carries the three standard allows — the internal
gateway on the app port, anything in the same namespace, and Prometheus on the metrics port — plus
`cnpg-system` (8000, 5432) when the app owns a CNPG cluster. Egress stays open.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: <app>
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-gateway
  namespace: <app>
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: envoy-gateway-system}
      ports:
        - {protocol: TCP, port: <port>}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: <app>
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {}
```

## 9. Verify after merge

```sh
kubectl -n flux-system get kustomization <app>            # READY=True within ~1m
kubectl -n <app> get helmrelease,pods,pvc,httproute
kubectl -n <app> logs deploy/<app> --tail=50              # startup errors
curl -sI https://<app>.nikolov.fyi | head -1              # 200/302, not 404/502
```

Then add the app to Gatus (`kubernetes/apps/gatus/configmap.yaml`) and to Homepage if it should be
on the dashboard — an app nobody monitors is an app nobody notices dying.

## Checklist

- [ ] namespace added
- [ ] `kubernetes/apps/<app>/` with pinned image tag, probes, memory limit
- [ ] ExternalSecret instead of a literal secret
- [ ] Flux Kustomization + entry in the flux-system kustomization
- [ ] both hostnames + redirect route, DNS records
- [ ] CNPG cluster if stateful SQL is needed
- [ ] `networkpolicy.yaml` with default-deny plus the gateway, namespace and scraping allows
- [ ] Gatus endpoint
- [ ] `docs/applications.md` table updated
