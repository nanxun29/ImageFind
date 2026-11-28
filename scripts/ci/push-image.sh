#!/usr/bin/env bash
set -euo pipefail
SOURCE=${1:?local image required}
DESTINATION=${2:?registry image required}
if ! command -v skopeo >/dev/null 2>&1; then
    sudo apt-get update -qq
    sudo apt-get install -y --no-install-recommends skopeo
fi
# Bound stalled overseas registry connections and retain Docker's existing login.
skopeo --command-timeout 20m copy --retry-times 3 --format v2s2 \
    --dest-authfile "${DOCKER_CONFIG:-$HOME/.docker}/config.json" \
    "docker-daemon:$SOURCE" "docker://$DESTINATION"
skopeo --command-timeout 2m inspect \
    --authfile "${DOCKER_CONFIG:-$HOME/.docker}/config.json" \
    --format '{{.Digest}}' "docker://$DESTINATION"
