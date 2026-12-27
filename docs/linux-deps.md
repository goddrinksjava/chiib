# Linux dependencies

Runtime libraries (linked directly; dev headers NOT required — Odin
declares its own foreign bindings):

| Library | Soname | Present via | Used by |
|---|---|---|---|
| wayland-client | `libwayland-client.so.0` | any Wayland compositor session | `platform/wayland` |
| harfbuzz | `libharfbuzz.so.0` | GTK/Qt/Pango stack (all graphical distros) | `text` (Linux backend) |
| freetype | `libfreetype.so.6` | GTK/Qt stack | `text` (Linux backend) |

Vector support (SVG + Lottie JSON / `.lottie`) additionally links a **static**
ThorVG v1.1.4 C-ABI shim (`images/vector_shim`, CPU/SIMD rasterizer with SVG,
Lottie, PNG, JPG, and WebP loaders; links system `libstdc++` and `libm`). It is
built at build time, not loaded at runtime; the resulting archive is
`images/vector_shim/lib/linux_amd64/libchiib_vector.a` (gitignored). Android
and other targets compile `images.svg_*` and `images.lottie_*` as
`.Unsupported` stubs until the shim is cross-built.

Optional runtime-loaded media libraries (NOT linked; loaded via
`core:dynlib` at run time, no dev headers required):

| Library tuple | Loaded by |
|---|---|
| `libavutil.so.61`, `libswresample.so.7`, `libswscale.so.10`, `libavcodec.so.63`, `libavformat.so.63` | `video/ffmpeg` |
| `libpipewire-0.3.so.0` | `audio/pipewire` |

Verified on Fedora-class systems 2026-12 (Arch/Ubuntu/Fedora package
names: `wayland`, `harfbuzz`, `freetype2`). If a target distro lacks
harfbuzz at runtime, the fallback is a vendored static build behind
`scripts/build.sh` flags — decided by the slice-0 spike, not assumed.

Build-time tools (not runtime deps): the pinned `glslc` and `spirv-val`
(LunarG Vulkan SDK `1.4.370.0`: shaderc `v2026.5-rc1`, spirv-tools `v2026.5`)
are fetched on demand into the gitignored `.tools/` cache by
`scripts/fetch-glslc.sh` (SHA-256 checked; `scripts/compile-vulkan-shaders.sh`
uses them with `-O --target-env=vulkan1.2`; set `GLSLC=/path/to/glslc` to
override).
`meson`, `ninja`, and a C++ compiler (`g++`/`clang++`) build the ThorVG
vector static shim (`scripts/build-vector-shim.sh`); DXC
on Windows (slice 10). No runtime shader compiler ships. When system C dev
headers (`freetype2`, `harfbuzz`, `wayland-cursor`) are installed, `scripts/check.sh` also compiles
and runs `scripts/verify-abi.c` to verify Odin FFI struct sizes/offsets at
zero runtime cost.
