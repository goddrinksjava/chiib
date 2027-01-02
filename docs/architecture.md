# Architecture — chiib (Odin)

## Package map

| Package | Owns | Never contains |
|---|---|---|
| `ui` | Frame tree (32-byte `#align(8)` entity cores + component streams), declaration, four-pass layout, input routing, focus, scroll/vlist/vgrid, selection, find, anim store, draw-list walk, semantic emission | Platform types, GPU types, foreign imports |
| `widgets` | Generic/desktop widget kit (buttons, inputs, rich editor, tables, trees, charts, log viewer, combobox, command palette, modals, toasts) on top of `ui` only | Window/GPU state, foreign imports |
| `widgets/material3` | Material 3 design system: `Theme`/`Color_Scheme`/`Color_Schemes`, default M3 typography/shapes, theme/color/seed scopes, exact HCT/CAM16 `Scheme_Variant` generator (`scheme_from_seed`, `Scheme_Source`), Material Theme Builder JSON import/generator, and M3-owned widgets (`text`, `button`, `toggle`, `divider`, `badge`, top/bottom bars, sheets, dialogs, pickers, etc.) built on `ui` only | Generic `widgets` imports, window/GPU state, foreign imports |
| `platform/mobile` | Shared mobile platform helpers: safe-area scope | Design-system widget code, window/GPU state, foreign imports |
| `render` | 32-byte tagged `Cmd` wire format + side tables, clip entries, mailbox types | GPU calls, handles |
| `text` | HarfBuzz/FreeType shaping, glyph atlas, caches, measure, line breaking, Linux Fontconfig & Android `AFontMatcher` + system-font fallback discovery | Platform types in `api.odin` |
| `buffer` | Rope `Document` for the editor | Rendering |
| `images` | Sync image decode (pure-Odin codecs + Android `AImageDecoder` for WebP/HEIF/OS mainline formats), color conversion, mip generation, optional SVG/Lottie (`vector_shim`) | GPU types |
| `images/loader` | Async image loader & LRU cache over `images` and `ui` (`async_image_scope`) with injected `fetch`/`enqueue`/`upload`/`disk_*` hooks; opt-in `chiib:http` + `chiib:storage` adapters live in `images/loader/std` | `http`, `storage`, concrete GPU backends, `shell` imports |
| `platform` | Shared vocabulary (`Window_Key`, `Event`, `Capabilities`) and cross-platform `app_dirs` helper (`data_dir`, `cache_dir`, `config_dir`) | UI logic, foreign imports |
| `platform/wayland` | libwayland client, commit-time protocol, CSD/libdecor, DnD, clipboard, IME, tray, AT-SPI2 | UI logic |
| `platform/dbus` | D-Bus client/server helpers (SNI tray, dbusmenu, portal appearance/shortcuts, AT-SPI2) | UI logic |
| `platform/android` | Android NDK / NativeActivity / ANativeWindow / Choreographer / IME & JNI bridge (`ChiibBridge`), config-change hooks, and Android Monet `Scheme_Source` backed by system color resources | UI logic |
| `backends/vulkan` | Wayland/Android surface + scene renderer + cached partial present + canvas host | UI logic |
| `backends/software` | CPU rasterizer over `render.Cmd` (headless conformance & fallback) | UI logic |
| `shell` | Main loop, multi-window lifecycle, tray/shortcuts/drag/clipboard/IME/SVG cache, `Frame_Hook` | Layout logic |
| `app` | App-scoped runtime: typed services, state-root registry, shell hook composition, ordered lifecycle hooks, `run` helper | Layout logic, platform calls |
| `audio` / `video` | Optional PipeWire/AAudio audio & FFmpeg/MediaCodec video playback | UI logic |
| `http` / `storage` / `db` | HTTP/1.1 + WebSockets client (OpenSSL on Linux, JNI `SSLSocket`/Conscrypt on Android); sandboxed atomic file storage with nested directory ACLs and quotas; static SQLite3 + FTS5 database with SoA `Result_Set`, `type_info` struct scanning, migrations, and non-blocking `Worker` | UI logic |
| `plugin` / `capabilities` | Policy-gated `MethodChannel`/`EventChannel` bridge + standard desktop/Android capability modules | Scripting VM internals |
| `bindings` | Flat C-ABI / language-neutral UI & plugin binding surface | Scripting VM internals |
| `luau` / `luau/analysis` | Sandboxed Luau 0.660 scripting runtime, state-preserving reload, remote step debugger, optional `--!strict` static analysis | Platform windowing |
| `hot` | DLL hot-reload host library (swap, keep-migration, IPC supervisor) | — |
| `inspect` / `inspect/remote` | Shared overlay/companion inspector UI, capture/pick/extensions, JSON-RPC remote server (`snapshot.get`, pick/capture, `script.reload`, `debug.*`) | — |
| `logging` | Thread-safe `Log_Ring` + UI snapshots usable in release builds without importing `inspect` | — |
| `dev` | Shared DX orchestration (devices, sessions, manifest, scaffolding, launcher, doctor, machine-local config) used by `chiib`, `chiib-rpc`, `chiib-dap`, and `chiib-inspect` | — |

Collections: build with `-collection:chiib=.`; import as `chiib:ui`.

## Frame flow

1. Shell polls platform events → queues them in per-window `UiState`
   (independent of render slots; discrete events preserved until consumed).
2. `ui.begin_frame` swaps `Frame_Tree` buffers (previous stays read-only),
   resolves the pointer claimant centrally, consumes queued Tab/arrows.
3. App declares the tree (cores + streams written in declaration order).
4. `ui.end_frame`: focus arbitration, IME resolve, four-pass layout,
   walk emits `render.Cmd` records + semantic entries.
5. Mailbox publishes the slot (weld copies by-value; slot free only after
   GPU fence — CPU completion ≠ GPU completion).
6. Backend paints (scene target → composite → present). Canvas producers
   record between library transitions on the shell thread.

Resource ownership across the build/backend boundary is normative:
every cross-boundary resource has one owner and a pinned minimum
lifetime; glyph/texture caches are generation-pinned while slots
reference them.

## Key design choices

- **32-byte `#align(8)` `ui.Node` + pass-major streams:** Only fields read for nearly every box live in the core node; rare and per-pass data sit in sparse/per-pass streams. Steady-state frames perform zero heap allocations, and idle windows drop to 0 Hz.
- **Physical pixels (`Px :: distinct f32`):** Used everywhere across `ui`, `widgets`, and `render` (no separate `Logical` type). Callers scale explicitly via `ui.dp(ctx, v)` / `ui.dp_inset(...)`, and widget `*_style_default(ctx)` constructors return pre-scaled `Px` structs.
- **Intentional flex sizing (`ui.grow(w, base)`):** `ui.grow()` defaults to `base = .Content` (preserves intrinsic content size inside `.Fit` containers like cards/graph nodes while stretching and clamping cleanly on both main and cross axes). Zero-base flex shares (`ui.grow(w, .Zero)` / `ui.fill(w)`) are reserved explicitly for equal-weight splits, scroll viewports, tables, and wrapping columns.
- **Static FreeType + HarfBuzz on Android:** Android's public NDK blocks private system `libfreetype.so`/`libharfbuzz.so`, and Java-side `StaticLayout` adds JNI and bitmap-upload overhead. Bundling minimal static FreeType + HarfBuzz paired with NDK `ASystemFontIterator` keeps shaping zero-JNI and cross-platform consistent.
- **Luau + language-agnostic `chiib:plugin`:** Luau provides fast sandboxed `--!strict` scripting with frame CPU/memory budgets and coroutines; native capabilities sit behind a tagged-value `MethodChannel`/`EventChannel` registry shared across Odin, Luau, and C-ABI (`chiib:bindings`).
- **Shared `chiib:dev` + ultra-thin IDE extensions:** Target discovery, session management, launching, explicit Luau push, and DAP debugging live in `chiib:dev` / `chiib` / `chiib-rpc` / `chiib-dap` so CLI, native `chiib-inspect`, VS Code, and Zed never diverge.
- **App-scoped runtime (`chiib:app`):** `app.Context` keeps long-lived services, typed state roots, and ordered lifecycle hooks out of app `State`; `ui.Context.host` links window frames back to it. Per-package installers (`inspect.install`, `remote.install`, `luau.install`, `logging.install`, ...) wire shell hooks, teardown, and dev-only bootstrap in one place. Odin projects own state in app roots; Luau projects own state in the script table behind a thin host (see `docs/app.md`).
