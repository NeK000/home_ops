#!/usr/bin/env bash
# Build and push the Buzz web client image.
#
#   ./build.sh [app-version] [relay-url]
#
# app-version is a block/buzz-app release (default 1.0.23); relay-url is baked
# into the bundle as the community offered on first run.
set -euo pipefail

cd "$(dirname "$0")"

APP_VERSION="${1:-1.0.23}"
RELAY_URL="${2:-wss://buzz-lan.nikolov.fyi}"
IMAGE="forgejo-lan.nikolov.fyi/ninik/buzz-web:${APP_VERSION}"

docker build \
  --build-arg "APP_VERSION=${APP_VERSION}" \
  --build-arg "DEFAULT_COMMUNITY_URL=${RELAY_URL}" \
  -t "${IMAGE}" .

docker push "${IMAGE}"
echo "pushed ${IMAGE} — update the tag in ../helmrelease-buzz-web.yaml"
