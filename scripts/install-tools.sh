#!/bin/sh
# Tool installer wrapper — delegates to the native Odin maintainer runner in tools/maint.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec odin run "$ROOT/tools/maint" -collection:chiib="$ROOT" -o:none -- install-tools "$@"
