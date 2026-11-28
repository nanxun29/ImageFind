#!/usr/bin/env bash
set -euo pipefail
image=${1:?image required}
kind=${2:?main or transfer required}
name="imagefind-ci-${GITHUB_RUN_ID:-local}-${kind}"
password_file=""
cleanup() {
  docker logs "$name" || true
  docker rm -f "$name" >/dev/null 2>&1 || true
  if [ -n "$password_file" ]; then rm -f "$password_file"; fi
}
trap cleanup EXIT
case "$kind" in
  main)
    docker run -d --name "$name" -e IMAGEFIND_ADMIN_PASSWORD='ImageFind-CI-Smoke-2026!' "$image"
    check=(docker exec "$name" curl -fsS http://127.0.0.1:8765/)
    ;;
  transfer)
    password_file=$(mktemp)
    printf '%s' 'ImageFind-CI-Smoke-2026!' > "$password_file"
    chmod 0644 "$password_file"
    docker run -d --name "$name" \
      --mount "type=bind,src=$password_file,dst=/run/ci-admin-password,readonly" \
      -e TRANSFER_ADMIN_PASSWORD_FILE=/run/ci-admin-password "$image"
    check=(docker exec "$name" /app/transferd healthcheck)
    ;;
  *) exit 2 ;;
esac
for attempt in $(seq 1 90); do
  if "${check[@]}" >/dev/null 2>&1; then
    echo "Container health check passed: $kind"
    exit 0
  fi
  test "$(docker inspect -f '{{.State.Running}}' "$name")" = true
  sleep 2
done
echo "Container did not become ready: $kind" >&2
exit 1
