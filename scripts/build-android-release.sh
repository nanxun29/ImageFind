#!/bin/sh
set -eu
# Keep Flutter's platform tooling regeneration enabled. On Flutter 3.41,
# --no-pub can retain a debug registrant containing integration_test while
# Gradle correctly excludes that dev dependency from the release classpath.
PROJECT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
case "${1:-mobile}" in
  mobile|transfer-app) APP_PROJECT=${1:-mobile} ;;
  *) printf '%s\n' 'Usage: build-android-release.sh [mobile|transfer-app]' >&2; exit 2 ;;
esac
cd "$PROJECT_ROOT/$APP_PROJECT"
flutter pub get --enforce-lockfile
# Native-asset installation is cached separately from build/native_assets.
# A cleared build directory must not reuse an installation result whose .so
# files no longer exist. Preserve Gradle and hook download caches, but rerun
# Flutter's asset installation and compilation for every release.
rm -rf .dart_tool/flutter_build
exec flutter build apk --release --target-platform android-arm,android-arm64,android-x64
