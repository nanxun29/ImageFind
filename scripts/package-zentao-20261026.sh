#!/usr/bin/env bash
set -euo pipefail
REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT="${IMAGEFIND_DELIVERY_OUT:-$REPO/dist/delivery-20261026-zentao}"
VERSION="${IMAGEFIND_PACKAGE_VERSION:-0.5.7100002}"
WORK=$(mktemp -d /tmp/imagefind-20261026.XXXXXX)
STAGE="$WORK/imagefind"
PYTHON="$REPO/.tools/regression-linux/bin/python"
mkdir -p "$STAGE/app/bin" "$STAGE/app/frontend" "$STAGE/app/runtime/ai" "$STAGE/app/runtime/wheels"
cp -R "$REPO/fnos/." "$STAGE/"
sed -i -E "s/^version[[:space:]]*=.*/version=$VERSION/" "$STAGE/manifest"
cp -R "$REPO/frontend/dist/." "$STAGE/app/frontend/"
cp -p "$REPO/vendor/libOpenCL.so.1" "$STAGE/app/bin/"
cp -p "$REPO/requirements/runtime-core.txt" "$STAGE/app/runtime/"
cp -p "$REPO/requirements/runtime-ai/"*.txt "$STAGE/app/runtime/ai/"
cp -p "$OUT/wheel/imagefind-0.5.71-py3-none-any.whl" "$STAGE/app/runtime/"
"$PYTHON" - "$REPO" "$STAGE" "$VERSION" <<'PY'
import hashlib, pathlib, re, shutil, sys, zipfile
repo,stage=map(pathlib.Path,sys.argv[1:3]); version=sys.argv[3]
cache=repo/'.fnos-wheel-cache/python312-20261025'
normalize=lambda s:re.sub(r'[-_.]+','-',s).lower()
for line in (repo/'requirements/runtime-core.txt').read_text().splitlines():
    if not line.strip() or line.lstrip().startswith('#'): continue
    match=re.fullmatch(r'([A-Za-z0-9_.-]+)(?:\[[^]]+\])?==([^\s]+)',line)
    if not match: raise SystemExit('Invalid pinned dependency: '+line)
    name,pinned=match.groups()
    wheels=[p for p in cache.glob('*.whl') if normalize(p.name.split('-')[0])==normalize(name) and p.name.split('-')[1]==pinned]
    if len(wheels)!=1: raise SystemExit('Missing/ambiguous wheel: '+line)
    shutil.copy2(wheels[0],stage/'app/runtime/wheels'/wheels[0].name)
wheel=stage/'app/runtime/imagefind-0.5.71-py3-none-any.whl'
h=hashlib.sha256()
with zipfile.ZipFile(wheel) as z:
    for name in sorted(z.namelist()): h.update(name.encode()); h.update(z.read(name))
h.update((stage/'app/runtime/runtime-core.txt').read_bytes())
(stage/'app/runtime/VERSION').write_text(version+'\n0.5.71\n'+h.hexdigest()+'\n')
PY
"$PYTHON" "$REPO/scripts/make_icons.py" "$STAGE"
find "$STAGE" -type d -exec chmod 0755 {} +
find "$STAGE" -type f -exec chmod 0644 {} +
chmod 0755 "$STAGE/cmd/"*
cd "$WORK"
"$REPO/.tools/fnpack-linux-1.2.3" build --directory "$STAGE"
PACKAGE="$OUT/imagefind-$VERSION-x86_64.fpk"
cp imagefind.fpk "$PACKAGE"
(cd "$OUT" && sha256sum "$(basename "$PACKAGE")" > "$(basename "$PACKAGE").sha256")
"$PYTHON" "$REPO/tools/verify-fpk-content.py" "$PACKAGE"
bash "$REPO/scripts/verify-fnos-package.sh" "$PACKAGE" "$VERSION"
printf '%s\n' "$WORK" > "$OUT/linux-build-workspace.txt"
printf 'Verified package: %s\n' "$PACKAGE"
