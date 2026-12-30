#!/bin/sh
# Slice gate wrapper — delegates to the native Odin maintainer runner in tools/maint.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec odin run "$ROOT/tools/maint" -collection:chiib="$ROOT" -o:none -- check "$@"
