# ADR-0006 — Internal-only ingress: one Envoy Gateway on a LAN address

- Status: accepted; the estate's one public name is recorded in ADR-0021
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/infrastructure/network/`, `kubernetes/infrastructure/envoy-gateway/`, `docs/networking.md`

## Context

Every app is for the family, on the LAN, on a phone or a laptop: no external users, no third-party callbacks
that need a public endpoint, and a standing rule that nothing family-related is exposed to the internet.
The estate still wants normal web behaviour — one hostname per app, HTTPS with a certificate a browser
accepts, HTTP that redirects — and one place to add a route, not one port per app. The cluster already has a
CNI that can hand out a LAN address (ADR-0003), so the ingress layer only has to consume it.

## Decision

**One Gateway, internal only**: `GatewayClass envoy` → `EnvoyProxy envoy` → `Gateway envoy-internal` in the
`network` namespace, holding the LAN address **10.50.10.60**. Applications attach `HTTPRoute` objects to it.
There is **no public listener, no port-forward and no second gateway per service**: the gateway itself only
ever answers on the LAN address. One name in the estate is published in front of it by a Cloudflare Tunnel
with an identity gate, and that exception is ADR-0021.

How it is wired:

- **Envoy Gateway** (`OCIRepository` + `HelmRelease`, `envoy-gateway-system`) provides the Gateway API
  implementation; the `EnvoyProxy` sets `provider.type: Kubernetes` with `envoyService.externalTrafficPolicy:
  Local`, which on a single node is both correct and free (ADR-0002).
- **The address is declared, not negotiated**: the Gateway's infrastructure carries the annotation
  `lbipam.cilium.io/ips: "10.50.10.60"`, so Cilium LB IPAM pins it and L2 announcement ARPs it on `bond0`.
- **Two listeners**, `http:80` and `https:443`, both `allowedRoutes.namespaces.from: All` — an app in any
  namespace may attach a route without editing the `network` namespace. TLS on `https` terminates with the
  secret `wildcard-nikolov-fyi-tls` (ADR-0007).
- **Apps attach routes, they do not own listeners.** With app-template this is the `route.main` +
  `route.redirect` block (`sectionName: https` for the app, `sectionName: http` for the 301); the plain-manifest
  apps write `HttpRoute` objects by hand. Every app therefore exists twice on the gateway: a serving route and
  a redirect route.
- **The path**: LAN DNS (UniFi) → `10.50.10.60:443` → Cilium LB IPAM → Envoy → `HTTPRoute` hostname match →
  Service → pod. DNS records live outside the repository, in UniFi and Cloudflare; this repo only assumes the
  names resolve.

## Alternatives considered

| Option | Why not |
| --- | --- |
| ingress-nginx | The older, simpler choice, and the Ingress API is a dead end; Gateway API is where the ecosystem is going and Envoy Gateway is the CNCF-backed implementation of it. |
| Traefik | Fewer moving parts and built-in ACME, but it is an Ingress-first proxy with its own CRDs; adopting it would put routing semantics in annotations rather than in API objects. |
| Cloudflare Tunnel or a public reverse proxy in front of the gateway | Rejected as the *default* ingress: it publishes family services to the internet and makes the WAN the critical path for internal use. Admitted for exactly one hostname with an identity gate, which is ADR-0021. |
| MetalLB plus a plain `LoadBalancer` Service per app | One address per app, a second LB implementation, and no hostname routing — the certificate story collapses immediately. |
| NodePort or `hostPort` on the node | Ports in URLs, no TLS termination, and a hard tie to whichever pod owns the port. |

## Consequences

- Good: one place to look for "what is reachable", one address, one certificate, one redirect rule; adding a
  hostname is an app-side change that needs no gateway edit; the LAN path is short and debuggable
  (`curl -sI https://paperless.nikolov.fyi` proves the whole chain).
- Bad / cost: the gateway is a shared blast radius — a bad Envoy Gateway bump or a missing TLS secret makes
  every app return 502/404 at once (`PROGRAMMED=False` on the Gateway). `allowedRoutes: All` means any
  namespace can claim any hostname, so two apps can silently fight over a name. The "internal only" rule is
  enforced by convention, not by the cluster: nothing stops someone adding a public DNS record that points at
  `10.50.10.60`, which is exactly how `pub-llm.nikolov.fyi` came to be public without a decision on record
  (ADR-0021).
- Reversible? Yes: the Gateway API objects are portable to another implementation, and a second gateway for a
  different address is additive.
- Blast radius: every interactive service a person uses. Storage and backups keep running if the gateway is
  down, but nobody can reach the UI to notice.
