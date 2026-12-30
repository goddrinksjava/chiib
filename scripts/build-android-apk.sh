#!/bin/sh
# Android APK builder wrapper — delegates to the native Odin builder in `chiib build-apk`.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec odin run "$ROOT/tools/chiib" -collection:chiib="$ROOT" -o:none -- build-apk "$@"
