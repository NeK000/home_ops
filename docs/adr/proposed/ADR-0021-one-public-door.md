# ADR-0021 — One public door: `pub-llm` through a Cloudflare Tunnel, behind Access

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Nikolay (decision), Ada (recording)
- Amends: ADR-0006 (the gateway stays internal), ADR-0007 (the certificate-transparency consequence)
- Task: (to be written when the ADR is agreed)
- Network: `pub-llm.nikolov.fyi` — public Cloudflare A record → Cloudflare Tunnel → envoy-internal `10.50.10.60`:443 → svc `openwebui`:8080; Cloudflare Access gate; cert `wildcard-nikolov-fyi-tls`; the Sheriff owns the record and the segment
- Evidence: public DNS for `pub-llm.nikolov.fyi`, `curl -sI https://pub-llm.nikolov.fyi/`, `kubernetes/apps/openwebui/`, `docs/networking.md`

## Context

The repository says, in three places, that nothing is reachable from the internet. The estate says
otherwise, and the review found it:

- `pub-llm.nikolov.fyi` has **public A records** in Cloudflare (`104.21.19.212`, `172.67.190.55`).
- It answers with `HTTP/2 302` to `https://ninik.cloudflareaccess.com/cdn-cgi/access/login/pub-llm.nikolov.fyi`
  and `HTTP/2 200` once that identity check is passed — a Cloudflare Tunnel in front of Cloudflare
  Access in front of the Open WebUI route.
- Every other name in the estate has **no public record**: `mealie`, `llm`, `homepage`, `docs`,
  `nextcloud`, `vikunja` all resolve only from the LAN zone.
- Nothing in this repository and no pod in the cluster runs `cloudflared`, so the connector lives
  off-cluster — and ADR-0014 is about to retire the host that most plausibly runs it.

So the position "internal only" was true of the cluster and false of the estate, and the difference was
carried in someone's memory. That is exactly the kind of drift that turns into either an accidental
second public service or an outage nobody predicted when the Docker host is switched off.

## Decision

**One public name exists, it is `pub-llm.nikolov.fyi`, and it is published by a Cloudflare Tunnel that
this repository manages.** Everything else stays private to the LAN gateway; a second public name
requires a new ADR, not a DNS record.

How it is wired, once built:

- **The connector moves into the cluster** as app `cloudflared`: one `bjw-s/app-template` HelmRelease,
  namespace `cloudflared`, one replica, `strategy: Recreate`, tunnel token from Doppler
  (`CLOUDFLARE_TUNNEL_TOKEN`) via an `ExternalSecret`, `command: tunnel --no-autoupdate run`, no
  Service (egress only), and a memory limit like every other app. A Flux Kustomization
  `clusters/home-ops/flux-system/cloudflared.yaml` `dependsOn: infrastructure`, which also puts the
  connector on the same backup, alerting and upgrade path as everything else.
- **The origin is the internal gateway**, not the app: the tunnel ingress maps
  `pub-llm.nikolov.fyi` to `https://envoy-internal.network.svc.cluster.local:443` with
  `originRequest.originServerName: pub-llm.nikolov.fyi`, so the wildcard certificate (ADR-0007) is the
  certificate on both legs and the route, the hostname and the access policy stay in one place.
  Ingress rules live in a committed `ConfigMap`, not in the Cloudflare dashboard, so the answer to
  "what is public" is `grep -rn pub-llm kubernetes/`.
- **Access is mandatory.** Any public name carries a Cloudflare Access application with an identity
  policy; the tunnel is transport, Access is the control. The Access application itself is configured
  in Cloudflare (owner task) and its identity provider list is recorded in `docs/networking.md`.
- **The cluster is unchanged**: `envoy-internal` on `10.50.10.60` with no public listener, no
  `hostPort`, no `NodePort` service with a public address. ADR-0006's decision stands; this ADR only
  records the one exception above it.
- **It is watched like the rest**: a Gatus endpoint on `pub-llm.nikolov.fyi` (so a tunnel or Access
  break is announced) and an Alertmanager rule if the connector Deployment has no ready replica for
  10 minutes.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Drop `pub-llm` and keep the estate fully private | Cleanest possible answer, and the one ADR-0006 assumes. Rejected because the public share of Open WebUI is a deliberate, used feature — but it is now a *recorded* exception instead of an accident. |
| Keep the connector where it is (off-cluster, unmanaged) | Two ways this bites: retiring the Docker host silently kills the public name, and nothing in Git says the exposure exists. |
| A port-forward or public ingress on the gateway | Puts the whole gateway — every app — one misconfigured route away from the internet, and gives no identity gate. |
| Cloudflare Access in front of a public gateway IP without a tunnel | Needs an inbound port on a residential connection, which is what the tunnel exists to avoid. |
| More public names, each "just a small one" | The reason ADR-0006 was written. One name, one ADR, and a new decision for the second one. |

## Consequences

- Good: the public surface is one name, in Git, with an identity gate, on the same alerting and backup
  path as the rest of the estate; retiring the Docker host no longer breaks it; the docs can say what
  is reachable and be right.
- Bad / cost: Cloudflare is now in the critical path for that app *and* holds the DNS and the ACME
  token — the same provider that could mint a certificate for `*.nikolov.fyi` (ADR-0007's cost) can
  also drop the tunnel. The tunnel token in Doppler is a credential that can run a connector against
  that tunnel, so it is as sensitive as the Access policy. One more always-on pod, one more external
  account to keep current, and a public hostname whose certificate-transparency record names the
  estate.
- Reversible? Yes: delete the app and the Flux Kustomization and the name goes dark; the LAN path was
  never dependent on it.
- Blast radius: that one app. A broken connector or a wrong Access policy takes `pub-llm` down and
  nothing else — which is the property that makes it acceptable.

## Prerequisites (owner)

- Move (or re-mint) the tunnel in the Cloudflare Zero Trust dashboard for `nikolov.fyi` and put its
  token in Doppler `home-ops/prd` as `CLOUDFLARE_TUNNEL_TOKEN`.
- Record the Access application and its allowed identities in `docs/networking.md`.
