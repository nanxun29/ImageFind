#!/usr/bin/env bash
set -euo pipefail
SOURCE=${1:?local image required}
DESTINATION=${2:?registry image required}
WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
case "$(uname -m)" in
    x86_64) ARCH=amd64; SHA=3737fbbdd791e04e7a831640b681f3397a376498e80e2ad9b1b2d27296f239bc ;;
    aarch64) ARCH=arm64; SHA=9f349bab5c407ac04f3dabf99c7c7a6b0f9e9723c23f2775380e804d02c6dbb9 ;;
    *) echo 'Unsupported registry upload architecture' >&2; exit 1 ;;
esac
curl --fail --location --silent --show-error --retry 3 --connect-timeout 30 --max-time 180 \
    "https://github.com/regclient/regclient/releases/download/v0.11.7/regctl-linux-$ARCH" -o "$WORK/regctl"
printf '%s  %s\n' "$SHA" "$WORK/regctl" | sha256sum -c -
chmod +x "$WORK/regctl"
# regctl reads the existing Docker login. Small resumable PATCH requests avoid
# stalled whole-layer uploads between overseas runners and Tencent Cloud CCR.
"$WORK/regctl" registry set ccr.ccs.tencentyun.com \
    --blob-chunk 1048576 --blob-max 1048576 --req-concurrent 2
docker save "$SOURCE" -o "$WORK/image.tar"
for attempt in 1 2; do
    if timeout 25m "$WORK/regctl" image import "$DESTINATION" "$WORK/image.tar"; then
        "$WORK/regctl" image digest "$DESTINATION"
        exit 0
    fi
    echo "Chunked image upload attempt $attempt failed" >&2
    sleep 5
done
exit 1
