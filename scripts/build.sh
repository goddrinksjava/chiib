#!/bin/sh
# Build an example or package in dev mode (-o:none) unless MODE=speed.
# Usage: scripts/build.sh <odin target> [extra odin args...]
set -eu
mode=${MODE:-none}
target=$1; shift
exec odin build "$target" -collection:chiib=. -o:"$mode" "$@"
