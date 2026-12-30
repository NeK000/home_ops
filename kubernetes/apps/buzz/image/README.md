# Buzz web client image

`block/buzz-app` publishes desktop builds only. The web client is the same
frontend bundled by Vite, so it is built here and served as static files by
nginx.

- `Dockerfile` — multi-stage: node 24 + pnpm build the SPA from a pinned
  `block/buzz-app` release, nginx-unprivileged (port 8080, non-root) serves it.
- `nginx.conf` — SPA fallback for client-side routes, immutable caching for
  `/assets`, `no-store` for `index.html`.
- `build.sh` — builds and pushes to the local Forgejo registry.

```sh
./build.sh 1.0.23                     # relay defaults to wss://buzz-lan.nikolov.fyi
./build.sh 1.0.23 wss://buzz-lan.nikolov.fyi
```

Push happens from a host with Docker (Fenrir does not run the cluster; the
registry is reachable there as `forgejo-lan.nikolov.fyi`). Then bump `tag:` in
`../helmrelease-buzz-web.yaml` and let Flux roll it out.

`BUZZ_DEFAULT_COMMUNITY_URL` is compiled into the bundle: it preselects the
community on a fresh install. It is a hint, not a lock — anyone can join another
relay from the community picker.

Two things the browser build cannot do, which are desktop-only: keep the
identity key in the OS keychain, and run local agent harnesses (Claude Code,
Codex, Goose, Pi) on your machine.
