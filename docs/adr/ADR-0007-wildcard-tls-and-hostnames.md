# ADR-0007 — One wildcard certificate, and two hostnames per application

- Status: accepted; the public-exposure consequence is corrected by ADR-0021
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `kubernetes/infrastructure/cert-manager/`, `kubernetes/infrastructure/network/certificate.yaml`, `docs/networking.md`

## Context

Once ingress is a single internal gateway (ADR-0006) the remaining problems are trust and naming. Every app
needs a certificate a phone will accept without a warning, and there are eighteen of them; issuing and renewing
one per app means eighteen ACME orders and eighteen ways to expire. Names, meanwhile, have no authority beyond
habit: some apps carry a `-lan` variant, some carry a role name (`task`, `pdf`, `speedtest`, `llm`), and a new
app has to fit whatever pattern the last one used.

## Decision

**One wildcard certificate for `*.nikolov.fyi` and `nikolov.fyi`**, issued by cert-manager against Let's
Encrypt over the **Cloudflare DNS-01 solver**, and a **two-name convention**: every app publishes
`<app>.nikolov.fyi` and `<app>-lan.nikolov.fyi` on the internal gateway, with an HTTP→HTTPS 301 on both.

How it is wired:

- **cert-manager** in `cert-manager`, with `ClusterIssuer letsencrypt-cloudflare` whose DNS-01 solver
  reads a Cloudflare API token from an `ExternalSecret` (ADR-0008).
- **The certificate is a single object** in the `network` namespace, `Certificate wildcard-nikolov-fyi`,
  `commonName: *.nikolov.fyi` with `dnsNames: [nikolov.fyi, *.nikolov.fyi]`; it materialises the secret
  `wildcard-nikolov-fyi-tls`, which the `envoy-internal` Gateway references as its only listener certificate.
- **Renewal** is cert-manager's default: 90-day Let's Encrypt certificates, renewed at 30 days left, plus a
  `PrometheusRule` alerting when a certificate is not ready or expires within 14 days
  (`kubernetes/infrastructure/monitoring-config/prometheusrule-platform.yaml`).
- **Names are the app's business**: an app declares its hostnames in `route.main.hostnames` plus the same list in
  `route.redirect.hostnames`, and DNS records are created by hand in UniFi/Cloudflare pointing at `10.50.10.60`.
  The wildcard covers any *single-label* name, so `paperless.nikolov.fyi` works and
  `paperless.home.nikolov.fyi` would not.
- **Deviations are allowed and recorded**: `task.nikolov.fyi` (Vikunja), `llm`/`pub-llm` (Open WebUI), `pdf`
  (Stirling), `speedtest` (LibreSpeed), `monitoring` (Grafana), and two LAN-only single names —
  `searxng-lan` and `ha-mcp-lan`, which have no canonical twin.

## Alternatives considered

| Option | Why not |
| --- | --- |
| One certificate per app (HTTP-01 or DNS-01) | Eighteen ACME orders, eighteen renewal risks and eighteen places a mistake expires silently. The wildcard removes an entire class of outage. |
| A private CA / self-signed certificates | No public CA dependency at all, which fits an internal-only cluster — but every device would need the root installed, and phones will not accept it without a profile. Revisit only if Let's Encrypt stops being viable. |
| Traefik's built-in ACME | Ties TLS to the proxy choice, which ADR-0006 rejected. |
| Name apps by role instead of by app (`task`, `pdf`) | Charming and memorable, but the mapping lives in someone's head; the convention is the app name, with role names as recorded exceptions. |
| No `-lan` twin | Half the estate already uses the twin as the "safe" name and it costs one line in a route block. Keeping both means renaming an app never breaks a bookmark. |

## Consequences

- Good: one certificate to reason about, automatic renewal, one alert for the whole estate, and a new app gets
  working TLS for free. Single-label wildcards keep the certificate scope tight.
- Bad / cost: the wildcard is only as safe as the Cloudflare API token, which can issue certificates for
  `*.nikolov.fyi` — anyone who reads it can mint a trusted certificate for any name in the domain. Certificate
  transparency logs mean every internal hostname is published publicly, so the estate's private naming is on
  the internet whether or not it intends to be — and one of those names is genuinely reachable through a
  Cloudflare Tunnel with an identity gate (ADR-0021), so a published name is not merely a leak of intent.
- Reversible? Yes — swap the issuer for a private CA and trust its root on the family's devices; the Gateway
  only needs a secret name, so nothing else changes.
- Blast radius: the gateway's listener (all apps) if the secret is missing or expired; nothing else touches TLS.
