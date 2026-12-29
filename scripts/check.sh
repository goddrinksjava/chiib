#!/bin/sh
# Slice gate: typecheck test-less packages, test all tested packages, build
# examples, run seeded fuzz smoke, verify shaders, ABI mirrors and design-doc
# links. Scoped runs per slice; full pass before a commit.
# Override parallelism with JOBS=<n> (default: min(nproc, 6)).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

if [ -z "${JOBS:-}" ]; then
  ncpu=$(nproc 2>/dev/null || echo 4)
  if [ "$ncpu" -gt 6 ]; then JOBS=6; else JOBS="$ncpu"; fi
fi

case "$(uname -s)" in
  Linux)
    if [ ! -f images/vector_shim/lib/linux_amd64/libchiib_vector.a ]; then
      echo "missing images/vector_shim/lib/linux_amd64/libchiib_vector.a; run: sh scripts/build-vector-shim.sh" >&2
      exit 1
    fi
    ;;
esac

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

# Simple POSIX parallel job queue: launches jobs up to $JOBS, records
# per-job logs under $tmpdir/logs/, and fails on any non-zero exit.
mkdir -p "$tmpdir/logs"
job_idx=0
active_pids=""
active_cnt=0
all_pids=""
all_names=""

wait_one() {
  # Wait for the oldest active pid to free a slot.
  set -- $active_pids
  first=$1
  shift
  active_pids="$*"
  active_cnt=$((active_cnt - 1))
  wait "$first" || true
}

spawn() {
  name=$1
  shift
  while [ "$active_cnt" -ge "$JOBS" ]; do
    wait_one
  done
  job_idx=$((job_idx + 1))
  log="$tmpdir/logs/$job_idx.log"
  rcf="$tmpdir/logs/$job_idx.rc"
  (
    rc=0
    "$@" >"$log" 2>&1 || rc=$?
    printf '%s\n' "$rc" >"$rcf"
    exit "$rc"
  ) &
  pid=$!
  active_pids="$active_pids $pid"
  active_cnt=$((active_cnt + 1))
  all_pids="$all_pids $pid"
  all_names="$all_names $job_idx:$name"
}

drain_phase() {
  for p in $active_pids; do
    wait "$p" || true
  done
  active_pids=""
  active_cnt=0
  failed=0
  for entry in $all_names; do
    idx=${entry%%:*}
    name=${entry#*:}
    log="$tmpdir/logs/$idx.log"
    rcf="$tmpdir/logs/$idx.rc"
    rc=$(cat "$rcf" 2>/dev/null || echo 1)
    if [ "$rc" -ne 0 ]; then
      echo "FAILED [$name] (exit $rc):" >&2
      cat "$log" >&2
      failed=1
    elif [ -s "$log" ]; then
      cat "$log"
    fi
  done
  all_pids=""
  all_names=""
  [ "$failed" -eq 0 ] || exit 1
}

run_test_pkg() {
  pkg=$1
  safe=$(printf '%s' "$pkg" | tr '/' '_')
  out=$(odin test "$pkg" -collection:chiib=. -o:none -out:"$tmpdir/test-$safe.bin" 2>&1) || {
    case "$out" in
      *"no procedures with @(test)"*) return 0 ;;
    esac
    printf '%s\n' "$out"
    return 1
  }
  case "$out" in
    *"[WARN ]"*)
      warn=$(printf '%s\n' "$out" | grep '\[WARN \]' || true)
      if printf '%s\n' "$warn" | grep -q 'images\.test_decode_png_fixture' &&
         ! printf '%s\n' "$warn" | grep -v 'images\.test_decode_png_fixture' | grep -q . &&
         printf '%s\n' "$warn" | grep -q '160B/'; then
        printf '%s\n' "$warn"
        echo "[allow] images.test_decode_png_fixture known core:image/png 160B leak"
      else
        printf '%s\n' "$warn"
        echo "unexpected leak warning in package $pkg"
        return 1
      fi
      ;;
  esac
  return 0
}

run_fuzz() {
  # Short gate run: 500 seeds (-o:none avoids LLVM opt overhead for a smoke test).
  # Long campaigns on demand:
  #   odin run examples/fuzz -collection:chiib=. -o:speed -- -seed 1 -count 20000
  odin build "examples/fuzz" -collection:chiib=. -o:none -out:"$tmpdir/chiib-fuzz" >/dev/null
  "$tmpdir/chiib-fuzz" -seed 1 -count 500 2>/dev/null
}

run_shaders() {
  shdir="$tmpdir/shaders"
  mkdir -p "$shdir"
  sh scripts/compile-vulkan-shaders.sh "$shdir" >/dev/null
  for f in backends/vulkan/shaders/*.spv; do
    base=$(basename "$f")
    cmp -s "$f" "$shdir/$base" || { echo "shader drift: $base"; return 1; }
  done
  for f in examples/cad_viewport/shaders/*.spv; do
    base=$(basename "$f")
    cmp -s "$f" "$shdir/cad_viewport/$base" || { echo "shader drift: $base"; return 1; }
  done
  for f in examples/effects/shaders/*.spv; do
    base=$(basename "$f")
    cmp -s "$f" "$shdir/effects/$base" || { echo "shader drift: $base"; return 1; }
  done
}

run_abi() {
  if command -v cc >/dev/null 2>&1 && command -v pkg-config >/dev/null 2>&1; then
    abi_cflags=""
    if pkg-config --exists freetype2 2>/dev/null; then
      abi_cflags="$abi_cflags $(pkg-config --cflags freetype2 2>/dev/null)"
    fi
    if pkg-config --exists harfbuzz 2>/dev/null; then
      abi_cflags="$abi_cflags $(pkg-config --cflags harfbuzz 2>/dev/null)"
    fi
    if pkg-config --exists libpipewire-0.3 2>/dev/null; then
      abi_cflags="$abi_cflags $(pkg-config --cflags libpipewire-0.3 2>/dev/null)"
    fi
    if [ -d /usr/include/ffmpeg ]; then
      abi_cflags="$abi_cflags -I/usr/include/ffmpeg"
    fi
    cc -std=c11 -D_GNU_SOURCE $abi_cflags scripts/verify-abi.c -o "$tmpdir/verify-abi"
    "$tmpdir/verify-abi"
    if [ -f "$ROOT/.android-deps/include/freetype2/ft2build.h" ]; then
      cc -std=c11 -D_GNU_SOURCE -I"$ROOT/.android-deps/include/freetype2" \
        scripts/verify-abi.c -o "$tmpdir/verify-abi-ft213"
      "$tmpdir/verify-abi-ft213"
    fi
    if [ -n "${ODIN_ANDROID_NDK:-}" ]; then
      ndk_clang="$ODIN_ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/clang"
      ndk_sysroot="$ODIN_ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot"
      if [ -x "$ndk_clang" ] && [ -d "$ndk_sysroot/usr/include/media" ]; then
        "$ndk_clang" --target=x86_64-linux-android34 --sysroot="$ndk_sysroot" \
          -std=c11 -D_GNU_SOURCE -c scripts/verify-abi.c -o "$tmpdir/verify-abi-android.o"
      fi
    fi
  else
    echo "skip: cc or pkg-config not installed"
  fi
}

run_doc_links() {
  # Every docs/design/*.md referenced from code must exist (design docs are
  # authoritative; dead references fail the gate).
  missing=0
  for ref in $(grep -rho 'docs/design/[A-Za-z0-9_.-]*\.md' ui widgets render text buffer images video audio platform shell hot dev backends examples tools 2>/dev/null | sort -u); do
    if [ ! -f "$ref" ]; then echo "missing design doc: $ref"; missing=1; fi
  done
  [ "$missing" -eq 0 ]
}

echo "== odin check (test-less) + odin test (JOBS=$JOBS) =="
# Tested packages are already typechecked by `odin test`; only packages without
# @(test) procedures need a standalone `odin check`.
for pkg in platform icons platform/mobile; do
  spawn "check:$pkg" odin check "$pkg" -collection:chiib=. -no-entry-point
done

tests="app logging ui widgets widgets/material3 hot render text buffer images video audio audio/aaudio video/android platform/android backends/software http http/inspect icons/compiler plugin capabilities bindings storage"
case "$(uname -s)" in
  Linux) tests="$tests shell inspect inspect/remote dev platform/dbus platform/wayland backends/vulkan audio/pipewire video/ffmpeg" ;;
esac
for pkg in $tests; do
  spawn "test:$pkg" run_test_pkg "$pkg"
done
spawn "test:ui-inspect" odin test ui -collection:chiib=. -o:none -define:CHIIB_INSPECT=true -out:"$tmpdir/test-ui-inspect.bin"
drain_phase

echo "== examples build + fuzz + shaders + ABI + docs (JOBS=$JOBS) =="
spawn "fuzz" run_fuzz
spawn "shaders" run_shaders
spawn "abi" run_abi
spawn "doc-links" run_doc_links
for ex in counter imageview settings editor graph cad_viewport dataview multiwindow workbench perf layout_bench effects subsurface video svg_demo inline_flow telemetry input_studio; do
  spawn "example:$ex" odin build "examples/$ex" -collection:chiib=. -o:none -out:"$tmpdir/chiib-ex-$ex"
done
case "$(uname -s)" in
  Linux)
    spawn "tool:chiib-hot" odin build tools/chiib-hot -define:CHIIB_INSPECT=true -collection:chiib=. -o:none -out:"$tmpdir/chiib-hot"
    spawn "tool:chiib" odin build tools/chiib -collection:chiib=. -o:none -out:"$tmpdir/chiib"
    spawn "tool:chiib-rpc" odin build tools/chiib-rpc -collection:chiib=. -o:none -out:"$tmpdir/chiib-rpc"
    spawn "tool:chiib-dap" odin build tools/chiib-dap -collection:chiib=. -o:none -out:"$tmpdir/chiib-dap"
    spawn "tool:chiib-icons" odin build tools/chiib-icons -collection:chiib=. -o:none -out:"$tmpdir/chiib-icons"
    spawn "tool:chiib-inspect" odin build tools/chiib-inspect -collection:chiib=. -o:none -out:"$tmpdir/chiib-inspect"
    spawn "hot-dll:workbench" odin build examples/workbench -build-mode:dll -define:CHIIB_HOT=true -collection:chiib=. -o:none -out:"$tmpdir/workbench.so"
    ;;
esac
drain_phase

echo "check OK"
