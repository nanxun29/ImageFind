#!/usr/bin/env bash
set -euo pipefail
REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT="${IMAGEFIND_DELIVERY_OUT:-$REPO/dist/delivery-20261026-zentao}"
VERSION="${IMAGEFIND_PACKAGE_VERSION:-0.5.7100002}"
WORK=$(mktemp -d /tmp/imagefind-runtime-20261026.XXXXXX)
tar -xzf "$OUT/imagefind-$VERSION-x86_64.fpk" -C "$WORK" app.tgz
mkdir "$WORK/app"
tar -xzf "$WORK/app.tgz" -C "$WORK/app"
python3 -m venv --without-pip "$WORK/venv"
python3 -m pip --python "$WORK/venv/bin/python" install --no-index --find-links "$WORK/app/runtime/wheels" "$WORK/app/runtime/"imagefind-*.whl > "$WORK/install.log" 2>&1
"$WORK/venv/bin/python" "$REPO/tools/verify-fpk-runtime.py"
"$WORK/venv/bin/python" - <<'PY'
from imagefind.api import router, ResourcePolicyBody
from imagefind.server_uploads import ServerUploads
from imagefind.direct_transfers import RegistrationPending
from imagefind.config import Settings
paths={r.path for r in router.routes}
assert {'/api/v1/uploads/server-directory','/api/v1/uploads/server-directory/preview','/api/v1/uploads/server-directory/browse','/api/v1/uploads/server-directory/batches','/api/v1/uploads/recovery/cleanup','/api/v1/videos/{video_id}/direct-access'} <= paths
assert ResourcePolicyBody(ai_gpu_device='GPU.1').ai_gpu_device=='GPU.1'
assert Settings().ai_gpu_device=='auto'
assert RegistrationPending('pending','object_pending').retryable
print('Packaged server upload, recovery cleanup, GPU selection and registration repair verified')
PY
printf '%s\n' "$WORK" > "$OUT/linux-runtime-workspace.txt"
printf '{"clean_offline_install":true,"application_imports":true,"new_routes_and_types":true}\n' > "$OUT/runtime-verification.json"
