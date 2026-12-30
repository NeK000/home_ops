# Buzz web client — static SPA built from block/buzz-app, served by nginx.
#
# The upstream project ships desktop binaries only; `vite build` produces the
# web client. Build with ./build.sh (it sets the relay baked into the bundle),
# or by hand:
#   docker build -t forgejo-lan.nikolov.fyi/ninik/buzz-web:1.0.23 .
FROM node:24-alpine AS build

ARG APP_VERSION=1.0.23
ARG DEFAULT_COMMUNITY_URL=wss://buzz-lan.nikolov.fyi

RUN apk add --no-cache git
RUN git clone --depth 1 --branch "v${APP_VERSION}" https://github.com/block/buzz-app /src

WORKDIR /src
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0
RUN corepack enable pnpm \
 && pnpm install --frozen-lockfile \
 && BUZZ_DEFAULT_COMMUNITY_URL="${DEFAULT_COMMUNITY_URL}" pnpm exec vite build

FROM nginxinc/nginx-unprivileged:1.29-alpine

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /src/dist /usr/share/nginx/html

EXPOSE 8080
