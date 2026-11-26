#!/usr/bin/env bash
set -euo pipefail
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
VERSION=${1:-0.1.1}
case "$VERSION" in ''|*[!0-9.]*|*..*) echo 'Invalid version' >&2; exit 2;; esac
OUT=${2:-$ROOT/dist/transfer-linux-$VERSION}
mkdir -p "$OUT"
docker buildx inspect --bootstrap >/dev/null
for arch in amd64 arm64; do
  archive="$OUT/imagefind-transfer-linux-$VERSION-$arch.tar"
  docker buildx build --platform "linux/$arch" --provenance=false \
    -f "$ROOT/transfer-linux/Dockerfile" -t "imagefind-transfer-linux:$VERSION" \
    --output "type=docker,dest=$archive" "$ROOT"
  gzip -f "$archive"
done
sed "s/imagefind-transfer-linux:0.1.1/imagefind-transfer-linux:$VERSION/" "$ROOT/transfer-linux/compose.yaml" > "$OUT/compose.yaml"
cp "$ROOT/transfer-linux/README.md" "$OUT/README.md"
(cd "$OUT" && sha256sum ./*.tar.gz > SHA256SUMS.txt)
printf 'Built archives in %s\nRun container acceptance on each architecture before publishing.\n' "$OUT"
