#!/bin/sh
# Compile GLSL -> SPIR-V with the pinned glslc (Google shaderc CLI,
# build-time only). Artifacts are committed; check.sh recompiles to a temp
# dir and diffs. Override the compiler with GLSLC=/path/to/glslc.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ -z "${GLSLC:-}" ]; then
  GLSLC=$(sh "$ROOT/scripts/fetch-glslc.sh")
fi
SPIRV_VAL=${SPIRV_VAL:-}
if [ -z "$SPIRV_VAL" ]; then
  sibling="$(dirname -- "$GLSLC")/spirv-val"
  if [ -x "$sibling" ]; then
    SPIRV_VAL="$sibling"
  elif command -v spirv-val >/dev/null 2>&1; then
    SPIRV_VAL="spirv-val"
  fi
fi
OUT=${1:-"$ROOT/backends/vulkan/shaders"}
if [ "$#" -ge 1 ]; then
  CAD_OUT="$1/cad_viewport"
  EFFECTS_OUT="$1/effects"
else
  CAD_OUT="$ROOT/examples/cad_viewport/shaders"
  EFFECTS_OUT="$ROOT/examples/effects/shaders"
fi
mkdir -p "$OUT" "$CAD_OUT" "$EFFECTS_OUT"
for spec in \
  "rect.vert vert" "rect.frag frag" \
  "text.vert vert" "text.frag frag" \
  "image.vert vert" "image.frag frag" "image_ycbcr.frag frag" \
  "path.vert vert" "path.frag frag" \
  "comp.vert vert" "comp.frag frag" \
  "effect.vert vert" "grad.frag frag" "blur.frag frag" \
  "custom_test.frag frag"
do
  set -- $spec
  in="$ROOT/backends/vulkan/shaders/$1"
  out="$OUT/$1.spv"
  "$GLSLC" -O --target-env=vulkan1.2 -fshader-stage="$2" "$in" -o "$out"
  if [ -n "$SPIRV_VAL" ]; then
    "$SPIRV_VAL" --target-env vulkan1.2 "$out"
  fi
done
for spec in \
  "cube.vert vert" "cube.frag frag"
do
  set -- $spec
  in="$ROOT/examples/cad_viewport/shaders/$1"
  out="$CAD_OUT/$1.spv"
  "$GLSLC" -O --target-env=vulkan1.2 -fshader-stage="$2" "$in" -o "$out"
  if [ -n "$SPIRV_VAL" ]; then
    "$SPIRV_VAL" --target-env vulkan1.2 "$out"
  fi
done
for spec in \
  "lens.frag frag"
do
  set -- $spec
  in="$ROOT/examples/effects/shaders/$1"
  [ -f "$in" ] || continue
  out="$EFFECTS_OUT/$1.spv"
  "$GLSLC" -O --target-env=vulkan1.2 -fshader-stage="$2" "$in" -o "$out"
  if [ -n "$SPIRV_VAL" ]; then
    "$SPIRV_VAL" --target-env vulkan1.2 "$out"
  fi
done
