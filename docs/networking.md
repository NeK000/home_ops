# Networking

## Address plan

| Range | Use |
| --- | --- |
| `10.50.10.0/24` | LAN (UniFi); host `10.50.10.161`, node `10.50.10.162`, gateway VIP `10.50.10.60` |
| `10.69.0.0/16` | pod network (Cilium, native routing) |
| `10.96.0.0/16` | service network |

`kube-proxy` is disabled (`KubeProxyConfig` in `talos/patches/freyja.yaml`) and Flannel is deleted.
Cilium (eBPF, `kubernetes/apps/kube-system/cilium`) does service load-balancing, masquerading and
IP advertisement via LB IPAM.

## Ingress path

```
client → LAN DNS (UniFi) → 10.50.10.60:443 → Cilium LB IPAM → envoy-internal (network ns)
       → HTTPRoute match on hostname → Service → pod
```

- `GatewayClass envoy` → `EnvoyProxy envoy` (`externalTrafficPolicy: Local`).
- `Gateway envoy-internal` requests its address from Cilium with the annotation
  `lbipam.cilium.io/ips: 10.50.10.60` and terminates TLS with the secret
  `wildcard-nikolov-fyi-tls` from the `network` namespace.
- Listeners: `http:80` and `https:443`, both accepting routes from all namespaces.

## Hostname convention

Every app gets a pair of names, both resolving internally:

| Pattern | Example | Notes |
| --- | --- | --- |
| `<app>.nikolov.fyi` | `paperless.nikolov.fyi` | the "canonical" name used in app config |
| `<app>-lan.nikolov.fyi` | `paperless-lan.nikolov.fyi` | second name, identical route |

Plus a redirect route on the `http` listener that 301s every name to HTTPS. Some apps deviate:
`task.nikolov.fyi` (Vikunja), `llm.nikolov.fyi` / `pub-llm.nikolov.fyi` (Open WebUI),
`speedtest.nikolov.fyi` (LibreSpeed), `pdf.nikolov.fyi` (Stirling PDF), `monitoring.nikolov.fyi`
(Grafana), and two LAN-only names — `searxng-lan.nikolov.fyi` and `ha-mcp-lan.nikolov.fyi`.

DNS is authoritative in Cloudflare for `nikolov.fyi` but every record resolves to a LAN address;
cert-manager only uses Cloudflare for the DNS-01 challenge. Nothing is published to the internet:
no tunnel, no public gateway, no port forward.

## TLS

| Piece | Where |
| --- | --- |
| `ClusterIssuer letsencrypt-cloudflare` | `kubernetes/infrastructure/cert-manager/clusterissuer.yaml`, DNS-01 solver, API token from a secret |
| `Certificate wildcard-nikolov-fyi` | `kubernetes/infrastructure/network/certificate.yaml`, `*.nikolov.fyi` + `nikolov.fyi`, secret in `network` |
| Consumers | the `envoy-internal` gateway only |

Renewal is automatic (Let's Encrypt 90-day certs, cert-manager renews at 30 days). To check:

```sh
kubectl -n network get certificate wildcard-nikolov-fyi
kubectl -n network get certificaterequest,order,challenge
```

## Adding a hostname

1. Add the name to the app's `route.main.hostnames` (app-template) or to its `HttpRoute` manifest.
2. Add the same name to the companion `route.redirect.hostnames`.
3. Point the DNS record at `10.50.10.60` in UniFi/Cloudflare — the wildcard certificate already
   covers any single-label name under `nikolov.fyi`.
4. Merge; Flux applies both routes on the next reconcile.

## Verifying

```sh
kubectl -n network get gateway envoy-internal            # PROGRAMMED=True, ADDRESS=10.50.10.60
kubectl get httproute -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,HOSTS:.spec.hostnames
curl -sI https://paperless.nikolov.fyi | head -1          # HTTP/2 302 or 200
curl -sI http://paperless.nikolov.fyi | head -1           # HTTP/1.1 301
```

## Common failure modes

| Symptom | Cause |
| --- | --- |
| Gateway `PROGRAMMED=False` | Cilium not ready, or the wildcard TLS secret missing in `network` |
| Route accepted but 404 | hostname mismatch between the route and the DNS name used |
| TLS handshake fails for a new name | name is not a single label under `nikolov.fyi` (wildcard depth) |
| `ERR_CONNECTION_REFUSED` on the VIP | envoy pods not scheduled or Cilium LB IPAM not advertising the IP |
