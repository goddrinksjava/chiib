# Decisions — chiib (Odin library)

Append-only. One decision per entry, written when made. Superseded
entries stay; read for the why.

## 2026-12 — Odin rebuild approved; Rust kept as reference

Rebuild chiib as a native Odin library in `odin/` (collection `chiib`),
fixing Rust defects rather than transliterating them. `provisioning-bench`
is not migrated; it is the completeness guideline (parity checklist in
`api-checklist-bench.md`). Rust crates stay untouched as behavioral
reference until the Odin slice replacing each is approved, then deleted
slice-by-slice. No string-class styling. No Rust-isms.

## 2026-12 — Backend order and custom-rendering shape

Vulkan + Wayland first (complete), DX12 + Win32 second (gated by spike
9b), macOS/Metal only after a separate approval gate. Custom rendering is
concrete per backend (producer proc with native handles, no abstraction
layer); canvases are textures with producers. Software backend is built
early (slice 3b) as the record-seam probe.

## 2026-12 — Text stack

Linux: HarfBuzz + FreeType via contained foreign imports against system
shared libraries (no dev headers required). Windows (slice 10):
DirectWrite behind the same operations+guarantees seam — never assumed
interchangeable internals; glyph IDs are face-relative and session-scoped.
Cross-backend corpus gate at slice 10.

## 2026-12 — Memory layout (measured)

32-byte entity core (`Node`) with whole `u64` key, `extra_idx`/`decor_idx`
direct indices, flags; dense packed-u32 backgrounds; split walk/pos decor
streams; sparse indexed extras. Chosen by three-layout bake-off on stress
workloads (merge-scan ECS won nothing; indexed random access 41× faster;
split decor 5.6–6×). Re-verified in Odin at the slice-1 freeze gate.
No app pointers in the node; arbitrary data associates by key in
app-owned memory.

## 2026-12 — Interaction model

Central mouse-claimant resolution (pre-build, `(z, level, preorder)`);
`signal()` is a non-consuming snapshot (peek/claim/drag separated).
Single-tier focus (`focus_id`, 0 or 1), snapshot+pending with write
stamps, framework-consumed Tab, opt-in `focus_remember`/`focus_restore`.
No layer registry, no focus stack, no automatic restore. Modal trapping
is a single dialog-owned scope. Input queues are independent of the
render mailbox permanently: dropped frames never drop discrete input.

## 2026-12 — Color contract

`render.Color` is straight-alpha scene-linear Rec.709. Texture uploads
declare `(format, primaries, trc, premultiplied)`; HDR and wide-gamut
SDR are first-class from slice 3. One conversion point at upload; mips
average in linear premultiplied light; scene target is linear f16;
display transfer happens exactly once, in composite.

## 2026-12 — Slice-0 spike outcomes (gate evidence)

- **Wayland:** hand-written bindings proven end-to-end against live KWin
  (connect/bind/configure/commit + Vulkan instance). Link via soname
  `foreign import "libwayland-client.so.0"`; no scanner dependency.
  Frame-callback intermittency noted — slice 3 needs `prepare_read` loop.
  Detail: `docs/design/wayland-bindings-spike.md`, `spikes/odin-wayland/`.
- **Text FFI:** system-lib linking without dev headers proven
  (shape + advances + glyph index). `FT_FaceRec` slot-offset mirroring
  is slice-2 work with exact upstream layouts — do not guess.
  Detail: `spikes/odin-textffi/REPORT.md`.
- **Hot reload:** dll swap with host-kept state proven mechanically
  (`core:dynlib` load/symbol/unload all work; missing lib handled).
  Keep-migration by type_info is slice-11 work with its test matrix.
  Detail: `spikes/odin-hotreload/REPORT.md`.

## 2026-12 — Scope tiers

Slices 0–12 are required for v1 (9b/10 are platform-extension gates).
Items 13–21 are deferred work with named triggers and dependencies —
deferred means deferred; v1 ships at slice 12 regardless.

## 2026-12 — Slice 1 landed; layout freeze from Odin bake-off

Minimal milestone done: tree + declaration + four-pass layout headless,
mock measure, no interaction/rendering contracts frozen. Odin three-layout
bake-off (`docs/design/node-layout.md`) confirms the C verdicts: merge-scan
binary search ~100 ns/node on random access (retired), indexed hybrid
32 B core frozen, AoS wins only build-heavy totals (recorded flip trigger
in slice-2 harness). Measured sizes recorded honestly (`Extra_Entry=96`,
union padding — plan estimate 64 superseded by measurement).

## 2026-12 — Slice 5 landed; selection areas are Rust-parity containers

buffer.Document (chunked, Fenwick rows in the editor map, versioned,
coalescing undo), ui.editor (visible rows, tab modes, Esc passthrough,
version-gated highlight spans + mark bands), ui.find streaming
searcher, and full-parity selection areas: `selection_area_begin/end`
containers resolved at end_frame before focus arbitration (unclaimed
press selects; claimed press waits for slop + unconsumed drag, then
steals the grab). This supersedes the plan §2.1 group-only reading —
group scalar stamping remains (`begin_selection`/`end_selection`).
Tabs expand to spaces in editor pieces (shaped tab glyphs deferred —
text-backend concern). Text_Extra grew 64→88 B for sel range/colors,
spans count, sep (plan extras were estimates; slice 3a already grew
it once). hb_glyph_info_t mirror corrected (mask/cluster were
swapped since slice 2 — clusters now byte offsets, regression-pinned).

## 2026-12 — Label string policy implemented (copy by default)

`ui.label` now copies text into the frame tree's `text_bytes` stream
(extra stores an off/len range, resolved via `extra_text`); the
editor's free-after-declare scratch pattern was use-after-free
under the old borrow-everything behavior (glyphs corrupted frame to
frame). `ui.label_ref` is the explicit borrowed variant (immutable,
alive until end_frame). This is plan §3's decided contract, finally
implemented where it belonged: at declaration, not per-widget.

## 2026-12 — Slice 6 wave 1: decor/floats/transforms + menu/tooltip/chip/modal

Typed Walk_Decor/Pos_Decor streams (lockstep under one decor_idx),
anchored floats placed post-flow from this-frame anchor rects
(keep-inside flips per Rust; missing/late anchor = typed error +
parent fallback). Paint transforms ride a CmdList side table
(FLAG_XFORM + packed 23-bit index) — Cmd stays 32 B; walk composes
squish-outer/rotation-inner per node preorder. Both backends:
software inverse-maps per pixel (paths forward-map), Vulkan adds
xf0/xf1 instance attributes (rect.frag evaluates SDF in local
space; clips stay screen-space; path points bake transformed).
Menu outcome gates at anim k==0; tooltip 400 ms rest + instant
switch + press-mute; modal = bench-shaped float scrim+card owning
the scope and conditional focus restore. Palette+combo are wave 2.

## 2026-12 — Physical Px everywhere; default-value styles (no Logical, no zero-sentinels)

`ui.Logical` is retired: every length in `ui` and `widgets` (including
`Options.font_size` and `Context.measure_font_size`) is physical `Px`,
and `ui.label` no longer multiplies `font_size` by `ctx.scale`. Callers
scale explicitly via `ui.dp(ctx, v)` / `ui.dp_inset(...)`, and widget
`*_style_default(ctx)` constructors return pre-scaled physical `Px`
value structs. Zero-sentinel fallback checks in style structs and
`Texture_Params.tint` are removed (no `Maybe` wrapping): start from
`*_style_default(ctx)` and mutate fields directly, so explicit `0`
(transparent bg, square corners, zero border/offset) is always valid.

## 2026-12 — sRGB 2.4 + 203-nit HDR white point

`render.srgb_to_linear` / `linear_to_srgb` and `comp.frag` use true
IEC 61966-2-1 sRGB (`2.4` / `1/2.4`, `0.04045` / `0.0031308`, clamped
non-negative), with a 256-entry `[256]f32` LUT on CPU for `u8` decode.
Scene-linear `1.0` equals **203 nits** SDR reference white (ITU-R
BT.2408) for PQ texture decode (`images.pq_to_linear`) and PQ composite
encode (`comp.frag`).

## 2026-12 — FFI ABI discipline & canonical Vulkan shader toolchain

Wayland bindings use `wl_proxy_marshal_array_flags` + explicit
`wl_argument` unions (no `#c_vararg` register assumptions). FreeType and
HarfBuzz use exact `c.long`/48 B/5-arg mirrors (retiring `slot_discover`
pointer probing), verified with zero runtime cost by a C
`_Static_assert(sizeof/offsetof)` program run in `scripts/check.sh` when
system headers are present.

Vulkan shaders compile offline with `glslc -O --target-env=vulkan1.2`
(plus optional `spirv-val`), retiring `odin/tools/shaderbuild` and its
`libshaderc_shared` FFI. DX12 (slice 10) keeps HLSL + `dxc`; Slang is
deferred unless dual-backend shader maintenance becomes costly at slice
8b/10 (app custom shaders consume precompiled `.spv`/`.dxil` bytecode
and are compiler-agnostic regardless).

## 2026-12 — Core performance & API ergonomics refinements

- **Frame scratch arena** on `ui.Context` (reset at `begin_frame`) owns
  all per-frame temporary slices (`walk.emit_bands`, `area_items_list`,
  `editor_draw` row temporaries) to enforce zero steady-state heap
  allocations.
- **Single source of truth for decor:** dense `Frame_Tree.radii` and
  `Frame_Tree.fixed` are deleted; `Walk_Decor.radii` and
  `Pos_Decor.fixed_pos` are the sole storage.
- **O(1) stores & shaping reuse:** `text.Cache` (`shaped`, `glyphs`),
  `ui.anim`, `ctx.ix`, and `walk.intern_xform` use O(1) hash tables with
  full key equality; `Text_Extra.shaped` caches the shaped slot across
  measure → height → walk; color glyph atlas plane allocates lazily on
  first color glyph (alpha starts 1024², grows to 2048² if needed);
  Vulkan batches staging uploads into the frame command buffer via a
  persistent staging ring (no per-upload `vkAllocateMemory`/
  `vkQueueWaitIdle`).
- **Composable keys & ambient text style:** `Open_Frame` carries
  `key_scope` (nearest keyed ancestor + `push_key`/`pop_key`) and
  resolved text style (`font`, `font_size`, `text_color`). Pure
  `ui.key_from(base, ..parts)` / `ui.key_from_i` + tree-scoped
  `ui.key(ctx, ..parts)` / `ui.key_i` replace magic hex key constants.
  Containers and labels default `o: Options = {}`, expose `ui.overlay`,
  concise sizing/pad/color shorthands, and optional `@(deferred_in=end)`
  `*_scope` helpers.

## 2026-12 — Slice 7 GPU path rendering direction (supersedes slice-3 per-pixel loop)

For slice 7 (`graph` ribbons and stroked paths), GPU path rendering
moves off `path.frag`'s O(pixels × edges) per-pixel segment loop to CPU
tessellation (fills + AA fringe) and quad-strip stroke expansion at weld
(O(edges) vertices on GPU), eliminating fragment-loop blowups on large
curved paths and unifying miter/bevel/round join semantics with the
software backend.

## 2026-12 — Forward-compatibility seams (video, Photoshop/CAD, Android, external CEF)

Contracts kept open so slices 8–10 and external libraries (such as a
separate `chiib-cef` package) slot in without breaking core types:

- **Wide-gamut & HDR video colorimetry:** linear Rec.709 working values
  may be negative (out-of-gamut P3/BT.2020) and are never clamped before
  final SDR display encode (`comp.frag` `SPACE == 0`). `comp.frag`
  converts Rec.709 → BT.2020 before BT.2390 EETF + ST 2084 PQ encode.
  `images.Tex_Desc` reserves `Trc.Hlg` and `Color_Range` (`.Full`/
  `.Limited`).
- **External GPU textures & YCbCr slots (slices 8/21):** `ui.Texture_Id`
  stays opaque. GPU backends will allow registering external GPU-resident
  handles (Linux DMABUF, Windows DXGI shared handle, Android
  `AHardwareBuffer`) alongside CPU uploads, and distinguish standard
  bindless sampled textures from external/YCbCr textures that require an
  immutable `VkSamplerYcbcrConversion` combined sampler (own draw run).
- **Device vs recreatable Surface + non-blocking shell step (slices 8/9):**
  GPU backends split app-lifetime `Device` state from recreatable
  `Window_Surface`/swapchain state (required by both desktop multi-window
  and Android pause/resume where `ANativeWindow`/`VkSurfaceKHR` dies
  while `VkDevice` and `ui.Context` survive). `shell` exposes a
  non-blocking `step_frame()` so OS-owned loops (Android `ALooper`,
  Win32 modal resize, embedded hosts) can drive frames directly. Shared
  packages (`ui`, `widgets`, `text/cache.odin`) carry zero OS/FreeType
  FFI calls.
- **Input vocabulary for mobile, stylus & embedded browsers:** `ui.Event`
  carries key release (`Event_Kind.Key_Up`, keeping `.Key` as press with
  zero-value ergonomics) and wheel unit (`wheel_pixels: bool`, default
  `false` = lines) now; `platform` vocabulary reserves `pointer_id`,
  `Pointer_Kind` (`Mouse`/`Touch`/`Pen`), stylus `pressure`/`tilt_x`/
  `tilt_y`, coalesced sub-frame pointer history (for high-Hz
  Photoshop/CAD strokes), `Pointer_Cancel` (mobile OS gesture steal),
  and `Context.safe_insets` (mobile cutouts/bars).
- **External CEF / WebView integration contract:** An out-of-tree
  browser library integrates over standard seams without forking `ui`:
  external GPU texture import for OSR (so modals/menus/clips compose over
  the browser via `ui.texture`), a `Node_Flag.Raw_Input` focus-capture
  mode passing all keys (incl. Tab/Escape/chords/key-up), IME, and wheel
  through unmodified while focused, custom RGBA cursor support, and a
  read-only `native_window_handle()` escape hatch for native child
  hosting or video subsurfaces.

## Slice 6 Wave 2 — Theme & Combo API shape

- **`Theme` lives in `chiib:widgets`:** Core `chiib:ui` remains free of
  palette and design-token opinions. `widgets.Theme` carries color roles
  (`ui.Packed_Color`), font roles, and scale-independent unscaled `f32`
  (dp) length tokens; `*_style_themed(ctx, theme)` scales lengths with
  `ui.dp(ctx, ...)` into physical `ui.Px` style structs (including
  `widgets.text_input_opts_themed` and `widgets.editor_opts_themed`).
- **Index-based `widgets.combo`:** `Combo_Option` carries
  `{label, detail, keywords}` without a generic `$V` parameter, and
  `Combo_Choice` reports `{kind: .None | .Option | .Custom, index: i32,
  custom: string}` (matching `Menu_Outcome` and `Palette_Outcome`). Avoids
  monomorphization bloat and value-ownership/cloning issues in Odin.

## Slice 7 — `Draw_List` primitives & gradient sequencing

- **`Draw_List` text & vector helpers:** Nothing prevents emitting
  single-line text in `Draw_Proc` — `ctx.text_cache` is already live
  during walk (`emit_text` shapes/rasterizes through it in O(1) on cache
  hit). `Draw_List` therefore provides `dl_text` (single-line, no layout
  feedback) and `dl_measure_text` alongside `dl_text_run`, plus zero-wire
  vector helpers (`dl_arc`, `dl_circle_stroke`, `dl_triangle`,
  `dl_polyline`, `dl_bezier_cubic`/`quad`) and `ui.custom_draw_val`
  (clones small user values into `frame_allocator(ctx)` to prevent
  dangling stack pointers when `Draw_Proc` runs at `end_frame`).
- **Gradients deferred to Slice 8b:** Linear/radial/4-corner gradients
  are sequenced into Slice 8b (alongside scene effects and custom
  records) rather than widening `Rect_Payload` in Slice 7.

## 2026-12 — Event-driven idle shell scheduling & blocking poll timeout

- **Dirty/wake gating in `chiib:shell`:** `shell::run` only executes
  `begin_frame -> build -> end_frame -> render_frame -> present` when at
  least one trigger holds: initial configured frame not yet presented,
  `win.resized`/configure/scale change, translated window/input events or
  pending `ctx.events`, a due published wake deadline
  (`ui.wake_due(ctx, now_ms)`), or a swapchain `Out_Of_Date` retry.
  An unchanged idle window performs zero builds, tessellation, uploads,
  or presents.
- **Blocking poll timeout (supersedes slice-4 `[0, 16]` idle cadence):**
  `ui.poll_timeout_ms_at(ctx, now_ms)` returns `-1` when no wake is
  pending (`ctx.wake_at_ms < 0`) and unclamped `max(wake_at_ms - now_ms, 0)`
  when a wake is scheduled, eliminating idle poll wakeups. Cross-thread
  `Shell_Handle.request_frame()` will wake `poll()` via an `eventfd`/pipe
  in Slice 9; hidden-window render parking (`VisibilityChanged`) is also
  deferred to Slice 9.
- **Event preservation across skipped builds:** `translate_events` frees
  `Platform_Event` text and clears `win.events` immediately after pushing
  into `ctx.events` (which owns its own text copies via `ui.push_event`),
  so discrete input survives skipped builds without duplication.
- **No dirty quads; `CmdList` hash-skip deferred:** Opt-in dirty quads /
  partial-redraw subtrees are not adopted (swapchain buffer-age, overlap/
  effect, and caller-invalidation hazards; static heavy canvases should
  use explicit app-owned `ui.texture`). Automatic whole-frame `CmdList`
  content-hash skipping (skipping `render_frame` + present when an OS
  event produces an identical `CmdList`, including a backend
  texture-mutation counter for in-place texture updates) is deferred to
  re-evaluate in a future slice once post-pass measurements are in.

## 2026-12 — Packed two-binding path pipeline & cross-frame tessellation cache

- **`Path_Vert` (12 B) + `Path_Batch` (64 B):** Per-path state (`color`,
  `clip0`, `clip1`, `ctype`, `offset`) moves to Vulkan vertex binding 1
  (`VK_VERTEX_INPUT_RATE_INSTANCE`), shrinking binding 0 (`VERTEX` rate)
  `Path_Vert` from 64 B to 12 B (`pos: [2]f32`, `cov: f32`) with no SSBOs.
  `path.vert` applies `in_pos + in_offset`, making local-space tessellation
  translation-, color-, and clip-invariant.
- **Zero-alloc backend scratch & bounded tessellation cache:** The Vulkan
  backend retains reusable scratch buffers for path tessellation and
  `submit_frame` layer-clear flags, and maintains an open-addressing,
  content-hash-keyed (with exact key-points verification) cross-frame
  tessellation cache capped by vertex and entry limits with
  frame-generation compaction.

## 2026-12 — Slice 8: Offscreen `Gpu_Canvas` & flexible Vulkan version/feature negotiation

- **Offscreen canvas targets for CAD/3D/custom GPU viewports (not subsurfaces):**
  Custom GPU viewports render into library-owned offscreen targets exposed via
  `vk_backend.Gpu_Canvas` and composite as ordinary `ui.texture` leaves inside
  the linear scene pass — avoiding Wayland `wl_subsurface` airspace/clipping
  limits and resize sync jitter. Subsurfaces remain reserved for hardware-decoded
  video (`Video_Surface`, deferred #21) and external-process hosting
  (`native_window_handle()`).
- **Flexible Vulkan device negotiation (`Device_Config`):** `device_create_with_config`
  / `shell_init_with_config` negotiate up to the highest Vulkan API version
  supported by both loader and physical device (1.2 floor; 1.3/1.4 when
  available), auto-enable Vulkan 1.3 `dynamicRendering` and `synchronization2`
  when supported, and allow apps to pass extra instance/device extensions,
  core 1.0 features, and a `pNext` feature chain so `chiib` never restricts
  app-authored Vulkan pipelines.

## 2026-12 — Slice 8b: Multi-stop gradients, backdrop blur & `Cmd_Tag.Custom`

- **Multi-stop linear/radial + 4-corner gradients (`Effect_Kind.Gradient`):**
  Gradients ride `Cmd_Tag.Effect` (with `CmdList.grad_stops` side table, up to
  16 stops per gradient interpolated in linear Rec.709, plus 4-corner bilinear)
  using a 256-byte-aligned `UNIFORM_BUFFER_DYNAMIC` (no SSBOs). Gradients do
  not read the backdrop and cause zero render-pass breaks or snapshots.
- **Tier-2 library effects (`Cmd_Tag.Effect`):**
  Scoped strictly to `.Gradient` and `.Backdrop_Blur` (separable two-pass
  Gaussian over bounds-scoped scene snapshot + tint + rounded radii), both
  with exact CPU twins in `backends/software`. Accessibility color filters
  (invert, CVD) are left to the OS/compositor (or app-level `Cmd_Tag.Custom`
  if a tool explicitly wants a simulator) to avoid double-application and
  wire bloat.
- **Tier-3 scene-pass custom shaders (`Cmd_Tag.Custom`):**
  Apps register precompiled SPIR-V fragment shaders (plus optional vertex
  shader) with a manifest (`data_size`, `reads_backdrop`). Uniform blobs ride
  `CmdList.custom_data` (256-byte-aligned) and bind via
  `UNIFORM_BUFFER_DYNAMIC` with total host-side validation (bad id, bounds, or
  size mismatch skips and increments `b.errors`). `backends/software` skips
  `.Custom` records under its capability gate without crashing.
- **Window-level transparency / OS backdrops deferred to Slice 9/10:**
  Behind-window transparency (`VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR`,
  `wl_surface` opaque region) and OS/compositor backdrop materials (Windows 11
  DWM Mica/Acrylic; Wayland `ext-background-effect-v1` only — no legacy
  `org_kde_kwin_blur_manager` fallback) belong in the platform/shell layer
  (Slices 9/10), not in Slice 8b's in-window scene effects. Typed
  `Window_Backdrop` enum + optional `regions` struct + capability query
  returning the effective applied mode.

## 2026-12 — Windows (Slices 9b & 10) deferred to on-demand

- **Win32/DX12/DirectWrite/UIA deferred:** Slices 9b (Win32 dispatch + IME
  spike) and 10 (`platform/win32`, `backends/dx12`, DirectWrite, UIA) are moved
  from the mandatory v1 sequence to on-demand (pulled in when a Windows
  consumer is needed, matching macOS/Metal). The Linux v1 sequence after Slice 9
  proceeds directly to Slice 11 (Hot reload) → Slice 12 (Parity audit).

## 2026-12 — Slice 11 hot reload: `chiib-ctl reload`-only (no host file watcher)

- **No built-in file watcher in `chiib-hot`:** Reloads are triggered explicitly
  via `chiib-ctl reload` (over a local Unix socket), keeping `chiib-hot` at
  true 0% idle CPU with no background polling thread. Users/editors wanting
  auto-reload on save can wrap `chiib-ctl reload` externally (or add an
  optional `chiib-ctl watch` subcommand later).
- **Structural RTTI layout check & migration:** `ui.Context` ABI mismatches
  are detected via a recursive structural schema hash over `^runtime.Type_Info`
  (resetting `ui.Context` in-place inside the same window on mismatch). App
  `hot.keep` globals migrate recursively field-by-name across old/new DLL
  `Type_Info`s; incompatible type changes preserve the new field's default
  initializer and report `fields_reset`.

## 2026-12 — Modern Wayland integration: `libdecor`, `wp-cursor-shape-v1`, `libxkbcommon` & `timerfd` repeat

- **Fallback window decorations on SSD-less compositors (Mutter):** Use
  dynamically loaded `libdecor-0.so.0` (`core:dynlib`) only when the compositor
  does not advertise `zxdg_decoration_manager_v1`. Compositors with SSD
  (KWin, Sway, Hyprland, etc.) stay on direct `xdg-shell` without touching
  `libdecor`. Because `libdecor` draws chrome via Wayland subsurfaces, the
  Vulkan swapchain stays pure app content with zero coordinate offset;
  `libdecor_frame_set_visibility` toggles native vs borderless/CSD mode.
- **Cursors:** Use `wp_cursor_shape_manager_v1` (`cursor-shape-v1`) as primary
  for crisp compositor-rendered HiDPI/fractional-scale cursors, always
  re-applying on `wl_pointer.enter` with the fresh enter serial. Keep
  `libwayland-cursor` as fallback with `wl_surface_set_buffer_scale` and
  scaled hotspots.
- **Keyboard & repeat:** Use dynamically loaded `libxkbcommon.so.0` for real
  compositor keymaps (`wl_keyboard.keymap` + `modifiers`) and Linux `timerfd`
  driven by `wl_keyboard.repeat_info` inside `pump()`'s `poll()` set, disarmed
  on release or focus loss. No legacy pre-v3 IME or obsolete protocols.

## 2026-12 — Slice 9 Wave 1: multi-window targets, 2-slot ring, Wayland core protocols

- **Vulkan frame ring & targets:** `MAX_IN_FLIGHT = 2` command pools/fences
  (fences created SIGNALED, waited at `render_frame_to` start, reset right
  before `vkQueueSubmit`); the staging ring is partitioned per slot (8 MiB
  each); synchronous uploads/readbacks keep a separate temp pool; the shared
  scene target is drained across slots before a cross-window extent resize;
  composite render passes live per `Swapchain_Target`; descriptor writes drain
  in-flight fences first. Contract:
  `docs/design/slice-9-wave1-wayland-shell.md`.
- **Wayland core protocols:** eventfd cross-thread wake in `pump()`;
  `xdg_toplevel.configure` suspended/activated states; decorations via
  `zxdg_decoration_manager_v1` (SSD default); blur via
  `ext-background-effect-v1` only with typed `Window_Backdrop` capabilities and
  effective-mode return; clipboard/primary selection via
  `wl_data_device_manager`/`zwp_primary_selection_device_manager_v1` with
  distinct `Unsupported`/`Not_Available`, a 250 ms bounded read, and no
  empty-primary publish; `zwp_text_input_v3` batching on `done` and
  change-only enable/caret commits. `chiib:ui` gains `.Ime_Preedit` preedit
  state (`ime_preedit`), cleared on owner change/unfocus, rendered by
  `text_input`.
- **Multi-window shell:** `Window_Key`, `Close_Action`, `Multi_Build_Proc`,
  `Close_Proc`, thread-safe `Shell_Handle.request_frame`, per-window
  `ui.Context`/Vulkan target, GPU-before-OS teardown, close veto, hidden-window
  parking, minimum poll-timeout aggregation, and per-focused-window
  clipboard/IME sync. Acceptance app: `examples/multiwindow`.

## 2026-12 — Wayland `pump` resilience & lazy swapchain creation

- **Single `wayland.pump` with immediate pre-poll return:** Keep `pump` as a
  single entry point rather than splitting `dispatch_pending` and
  `poll_and_dispatch`. When the `prepare_read` loop dispatches pending events
  (e.g. queued while Mesa WSI touched the shared Wayland socket), `pump`
  flushes, cancels the read, drains `libdecor` if active, and returns
  immediately instead of blocking on a stale timeout. `wl_display_flush`
  `EAGAIN`/`EWOULDBLOCK` adds `POLLOUT` to the display pollfd rather than
  reporting `.Display_Lost`; `poll` `EINTR` cancels the read and returns `0`
  (clipboard read loops also retry on `EINTR`).
- **Lazy Vulkan swapchain creation after initial configure:** `target_attach`
  creates the Wayland `VkSurfaceKHR` and per-slot semaphores only, deferring
  `vkCreateSwapchainKHR` to the first configured frame via `!target_ready` ->
  `target_recreate` (and guarding `shell_set_window_backdrop` with
  `target_ready`). Avoids building a throwaway swapchain before the compositor
  delivers initial `xdg_toplevel.configure` dimensions and fractional scale.

## 2026-12 — Two-slot focus contract, pointer-leave/window-blur and caret blink

- **Two-slot focus:** `ctx.focus_id_prev` is the immutable effective focus
  for the whole build; it governs `key_press`, `key_press_mods`, `text_take`,
  `Signal.activated`, widget focused state and the semantic `.Focused` state.
  `ctx.focus_id` is the mutable pending focus for the next frame, seeded from
  `focus_id_prev` in `begin_frame`. `set_focus` wakes the next frame when the
  pending value changes; widgets relinquish focus on a press outside their
  subtree with `clear_focus_if(ctx, self)`, which respects `focus_written`,
  does not stamp it, and wakes the next frame. `arbitrate_focus` wakes the next
  frame when the final pending value differs from `focus_id_prev`.
- **Pointer leave & window blur:** Wayland emits `Pointer_Leave` on pointer
  leave, `Focus_In`/`Focus_Out` on keyboard enter/leave; shell translates them
  to `ui.Event_Kind` `.Pointer_Left`/`.Focus_Gained`/`.Focus_Lost`.
  `resolve_claimants` treats `.Pointer_Left` and `.Focus_Lost` as a button
  release for any active grab (`released_this_frame`, release seq/pos) and
  clears `mouse_down`; `.Focus_Lost` also clears IME preedit.
- **Caret blink:** `caret_blink_on` schedules a wake at the next 530 ms toggle;
  `resolve_ime` resets the blink stamp on owner change; text fields restart the
  blink on focus gain, click/drag placement and edits. Caret draw is gated on
  the blink phase, while IME caret readbacks still publish every frame.

## 2026-12 — Wayland clipboard/D&D I/O safety, teardown, Vulkan pacing and input fidelity

- **Clipboard/D&D I/O is non-blocking and lazy:** ignore `SIGPIPE` in
  `display_connect`; source `send` writes go through a display-owned
  `Pending_Write` queue (`PIPE_BUF` chunks, `O_NONBLOCK`, 5 s deadline,
  EPIPE closes immediately) multiplexed into `pump`'s poll set. No eager
  offer read: `text_input`/`editor` set `clipboard_paste_req` or
  `primary_paste_req`; the shell reads lazily after the frame and delivers
  the bytes as a `Text` event next frame. `clipboard_read` returns owned
  `clip_source`/`primary_source` bytes directly. `offer_read_text` pumps the
  display socket and pending writes inside its 250 ms loop; `on_dd_drop`
  records `pending_drop` and is serviced after `pump()` returns, guarding
  post-drop leave. Cancelled sources clear only their own slot, unadopted
  offers are tracked and destroyed, and `UTF8_STRING`/`TEXT` are accepted.
- **D&D responses and lifecycle:** incoming `enter`/`motion` no longer
  auto-accept; `dnd_answer(disp, take)` applies the app/shell hit-test
  answer. Drag icons commit after `start_drag` with a viewporter destination,
  and `cancelled`/`dnd_finished` emit typed `Drag_Out_Ended{accepted}`.
- **Teardown and seat/scale/geometry:** `window_destroy` clears
  `ime_focused`, drag state, pointer/keyboard focus (disarming repeat); the
  registry stays alive until disconnect; seat capability loss releases
  pointer/keyboard/cursor-shape proxies; `on_surface_pref_scale` applies only
  without fractional-scale; `marshal_pending_geometry` emits window geometry
  and integer buffer scale when no viewport exists.
- **Vulkan pacing:** bounded 100 ms acquire (`TIMEOUT`/`NOT_READY` ->
  `.Skipped`, never `.Device_Lost`), `SUBOPTIMAL_KHR` present is `.Ok`; the
  shell treats `.Skipped` as a non-fatal skipped frame.
- **Input fidelity:** `Platform_Event.repeat` + repeat catch-up capped at one
  per poll; seat-global `disp.mods` on pointer/axis; per-`wl_pointer.frame`
  discrete axis tracking with continuous deltas as `wheel_pixels`; XKB
  keysym named-key mapping (`ISO_Left_Tab`, `Insert`, `Menu`, `F13..F24`)
  and dynamic compose/dead-key support; hidden windows get one build before
  parking while preserving non-zero resizes; single-window `run` shares
  visibility/IME/clipboard/focus-event parity with `shell_run_multi`.

## 2026-12 — Hit-test occlusion, drag slop, chords and selection areas

- **Drag slop:** a press is not a drag until pointer travel reaches
  `4 * scale`; `Signal.dragging` is `grab_active && grab_dragged` and
  left/middle clicks require no drag and release inside the node rect.
- **Occlusion hit test:** `point_hits_prev_node` checks rect, ancestor
  clips (float `stamp_clip`), `Hit_Mode` Ignore/Pass and path polygons;
  `press_shadowed` rejects a node covered by a higher `(z, depth, preorder)`
  clickable/Stop box or a clickable `signal_in` defended region. `hovered`
  and `signal` (and `signal_in`) use both; `hovered_in` stays grab-blind.
- **Selection areas:** unclaimed presses read `ctx.press_pos/button/mods`
  (never stale claimant state); `area_point` and `area_close_cursor` gate
  items through the shared hit/occlusion helpers; single-line text hit
  clamps out-of-row y to row 0 and still computes the horizontal byte.
- **Chords:** `F1..F24` (plus Insert/Menu) are non-typing chords; `chord()`
  uses `key_letter`/`chord_letter` C0 and base fallbacks; `is_command_chord`
  distinguishes Alt/Super layout typing; text_input/editor/area Ctrl
  letter chords require exact `Mods_Ctrl` (Ctrl+Shift+* reaches app chords).

## 2026-12 — IME arbitration, text_input/editor fidelity

- **IME ownership tiers:** separate press-seq claim (higher seq wins) and
  restore claim (current owner beats other restorers), first claim as
  default; `ime_unfocus` stamps `ime_unfocus_frame` which blocks a
  same-frame restore. Ownership resolution clears preedit/caret and resets
  the blink on owner change; `ime_caret` requests buffer during build and
  commit after `resolve_ime` in `end_frame` (same-frame caret on focus
  arrival). Preedit state carries `ime_preedit_begin`/`ime_preedit_end`
  (negative = hidden caret); Wayland sends `set_content_type(0,0)` on
  enable, passes `(cursor_begin, cursor_end)` through, treats null
  `commit_string` as composition cancel, and clamps the IME rect to at
  least 1x1.
- **text_input:** normalize at entry; events applied in single-pass arrival
  order; grapheme stepping and Unicode word segmentation
  (Ctrl+Left/Right, Ctrl+Backspace/Delete); control-character stripping and
  `max_len` (rune-boundary safe); middle-click primary paste with local
  shortcut else request; focused-only selection highlight; follow-scroll
  reclamps after deletions with scaled right margin, content cap and
  character-boundary snap; single shaped-run `byte_at_x`. Inactive fields
  shape one full-text run; active preedit splits prefix | preedit | suffix
  with dashed underline, solid target clause `[begin..end]`, preedit width
  advance, hidden placeholder and ignored pointer placement mid-composition.
- **editor:** press count from `ctx.press_count_this` (now_ms == 0 and
  distant clicks correct); right-press focuses without moving selection;
  reveal keeps pending while moved, tall whole-selection reveals its start,
  horizontal margin scales; middle-click primary paste filtered through
  `editor_filter` and only pasted once; one `expand_tabs` per visible row
  with segment-level shaping; binary-searched marks/highlights.

## 2026-12 — Scrollbar overhaul, offset memory and vlist hardening

- **Scroll extents and memory:** measured content extents are stored
  unshifted (fixing runaway growth); `want_x/want_y` keep the chosen offset
  while shown `scroll_x/y` clamp to current extents, and direct app writes
  re-choose the offset. Wrapper defaults to flow layout (Column for Y, Row
  for X); Shift+wheel rotates on any X-capable scroller; containment is
  per-axis (`contain_x`/`contain_y`); `ui.reveal(scroller, target, st)`
  performs minimum-move reveal.
- **Interactive thumbs:** `scrollbar_thumb` requests a thumb emitted by
  `scroll_end` as a sibling of the wrap inside the panel (no content
  inflation, no wheel wobble); geometry derives from outer/viewport extents
  with two-axis yield and optional `gutter`; widened `signal_in` grab pad,
  slop-rebased drag consuming the gesture, hover/press tint, Arrow cursor.
- **vlist:** ping-pong map eviction on model remap; scale-stamp height
  rescale; previous-frame height feedback applied at the start of
  `vlist_begin` with 0.01 px epsilon (feedback then rescale); hover-aware
  `wheel_peek` sums pending wheel events in physical px and the window is
  computed by clamped/binary-searched `cum`; leading-header
  `content_offset` and `vlist_row_key` scoped keys (raw-id fallback kept).

## 2026-12 — Layout solver completeness and rich spans

- **Cross-axis `Stretch`:** `Align_Self.Stretch` (decl header bit 20, so the
  2-bit field keeps its values) pins `Fit` children to the container's
  inner cross size; `Grow`/`Fill`/`Fixed` keep their own sizing. Wrap rows
  stretch `Fit` children per line after `align_content` Stretch grows the
  line.
- **Wrap layout:** `Wrap_X`/`Wrap_Y` break lines through one shared
  `wrap_break` rule (an oversized child starts its own line), apply
  `gap_lines`, per-line `justify` and cross `align_content` (Start, Center,
  End, Between, Around, Evenly, Stretch). `Wrap_Y` main-axis heights are
  the break axis: no global `distribute_main`; `Fill` takes the viewport,
  others keep measured heights; `Fit` height falls back to one column.
- **Main-axis plan:** `shrink` donors give up space by `factor x
  hypothetical` down to their floor, freezing at the floor and
  re-dividing the remainder; `Fill`/`Grow` shares iteratively freeze at
  `min`/`max` and re-divide among the rest. `Grow` bases are clamped to
  `min`/`max` before the share is added.
- **Justify / sticky / overlap:** `Justify` covers Between/Around/Evenly
  (same distribution helper for Flow and Wrap); `sticky_top`/`sticky_bottom`
  pin within a Y-scroll panel's viewport clamped to the parent content box
  (floats never pin); `overlap.lead/trail` shift placement and cursor by
  named offsets. Negative leftovers use CSS unsafe alignment (End/Center
  hang before the content).
- **Text wrapping/ellipsis:** wrapped text resolves against
  `soft_wrap_w = max(avail_w, 1e-6)` so a zero-width box wraps instead of
  taking the unwrapped path. `max_lines` still caps lines; the `...`
  trailer draws only when `Options.ellipsize` is set, and the last kept
  line backs off to leave trailer room (single- and multi-line).
- **Rich spans:** `Text_Span` carries optional `font`/`font_size` geometry
  overrides plus weight/slant metadata (Odin's text seam has no weight or
  slant face resolution; the fields are carried, not resolved). Spans that
  differ from the box style shape as segments via `text.shape_spans_slot`
  (clusters rebased absolute, per-glyph `size_px`); color-only spans keep
  the box's single shaped run and its cache entry, so recoloring never
  re-shapes. The walk resolves span colors with a forward cursor
  (O(glyphs + spans)). `text.shape_from` adds tab-stop-aware shaping
  (`shape_from(..., origin_x)`), tab columns default to 4 and live in the
  shaping key.

## 2026-12 — Widget polish (Step 7)

- **menu:** rows are `Fit` inside a `cross = .Stretch` column so a long
  label widens the popup past `min_width`; row corner radius comes from
  theme `radius_s`; closing rows are not clickable and the fading body
  `hit = .Ignore` (a fading menu never intercepts clicks).
- **combo:** `combo_fit_row` measures label/detail and ellipsizes only the
  overflowing piece, dropping the detail when the label alone overflows;
  click-to-open selects all when the field was focused; the row window is
  predicted from `wheel_peek` clamped to the reach; typing into a closed
  async combo reports the query immediately; free-mode empty prompt is
  `No match — Enter uses “<query>”`.
- **palette / fuzzy:** text submissions trim Unicode whitespace and
  whitespace-only submits are rejected; the trimmed answer is copied into
  the state for the closing fade. `fuzzy_match` folds Unicode case and
  common Latin diacritics, strips whitespace from the query, and trims the
  target while keeping spans absolute in the original text; exact option
  matching uses trimmed folded comparison.
- **sash:** 1 px physical hairline box (layout width 1 px, `z = 100`); the
  widened grab region is a manual `signal_in` around the previous frame's
  rect (no layout width); `sash` returns `Sash_Result{changed, offset,
  started, ended, hovering}` (callers reading bool use `.changed`).
- **tooltip:** the frame a tooltip starts holds `k = 0` and resets the
  anim entry, so a nonzero `dt_ms` does not jump it partway open.
- **chip / toggle:** `chip_signal` returns the full `ui.Signal` (`chip`
  wraps `.left_clicked`), honours `scope_disabled`, and merges per-state
  layers (background, text, border, border width, radius); `toggle` blends
  its track with the shared premultiplied-linear `blend_packed`.

## 2026-12 — Automatic settle-frame `wake_next_frame` on discrete interactions & delayed widget outcomes

In an event-driven idle shell (`poll_timeout_ms == -1`), immediate-mode
state mutations made during `build()` after dependent boxes were declared
otherwise stall in memory until the next external input event. Rather than
requiring manual `ui.wake_next_frame(ctx)` calls at every handler or adding
opt-out boolean knobs to input queries, `ui` and `widgets` schedule one
settle frame automatically on discrete handled edges (the follow-up frame
has no events and returns to `-1` blocking idle):

- **Scheduled automatically:**
  - `ui.signal` / `ui.signal_in`: any discrete action edge is true
    (`left_clicked`, `middle_clicked`, `right_pressed`, `double_clicked`,
    `activated`, `released`).
  - `ui.press_outside`: returns `true`.
  - Consumed discrete events: `ui.key_press`, `ui.key_press_exact`,
    `ui.key_press_mods`, `ui.key_take`, `ui.key_take_exact`, `ui.chord`,
    `ui.text_take`, `ui.wheel_take` (when `claimed`), plus `ui.text_input`
    and `ui.editor` internal `.Key`/`.Text` consumption (all routed
    through an exhaustive `ui.consume_event` switch over `Event_Kind`)
    and `text_input` `committed == true`.
  - Focus and scroll (unchanged): `set_focus`, `clear_focus_if`,
    `arbitrate_focus` (on focus change), `scroll`/`vlist` (on offset move).
  - Delayed widget outcomes (fire on timer/fade frames with no input
    event): `widgets.menu` and `widgets.palette` returning a terminal
    outcome at `k == 0`, and `widgets.combo` emitting `search_due` on
    debounce expiry (`changed` paths already wake).
- **Never scheduled automatically:** pointer motion (`hovering`,
  `mouse_over`), active drags (`dragging`), bare left-button press down
  (unless focus changes or `press_outside` triggers), clicks on background
  or unqueried claimants, `key_peek`/`wheel_peek`, unconsumed events, and
  `begin_frame` bookkeeping (`consume_tab_navigation` delegates to
  `arbitrate_focus`; `apply_ime_preedit_events` renders same-frame).

## 2026-12 — Per-`Backend` Vulkan dispatch table (no `vendor:vulkan` globals)

`vk_backend` no longer populates or reads `vendor:vulkan`'s process-global
proc pointers (`vk.load_proc_addresses_*`). Each `Backend` owns its own
`Vk_Dispatch` (`odin/backends/vulkan/dispatch.odin`), loaded directly via
`vkGetInstanceProcAddr` and `vkGetDeviceProcAddr` for that instance and
device. `Gpu_Canvas` exposes `get_instance_proc_addr` and
`get_device_proc_addr` so custom canvas producers can resolve their own
device procs without cross-backend races (previously a concurrent Vulkan
1.2 device in `odin test` overwrote global `vk.CmdBeginRendering` with
`nil` while a 1.3 test was executing).

## 2026-12 — Pure-Odin UAX #14 wrapping, opt-out label wrap, editor `Wrap_Mode`, and own-shadow clip fix

- **Pure-Odin Unicode 18.0.0 UAX #14 line breaker (`chiib:text`):**
  `odin/scripts/gen_uax14.py` generates a ~18.4 KB 3-stage static lookup
  table (`odin/text/uax14_tables.odin`) from Unicode 18.0.0 UCD
  (`LineBreak.txt`, `EastAsianWidth.txt`, `DerivedGeneralCategory.txt`,
  `emoji-data.txt`). `odin/text/uax14.odin` implements LB1–LB31 (zero
  FFI, zero heap allocations, bit-identical across Linux/Windows/Android,
  validated against all 19,376 cases of `LineBreakTest.txt`).
  `text.break_lines_each` is the single line-breaking engine shared by
  `text.measure_run`, `text.break_lines`, `ui/walk.odin` glyph emission,
  and `ui/walk.odin` `text_segments` (selection areas and editor):
  `.Word` breaks at UAX #14 opportunities (hanging break spaces, honoring
  hard breaks, cluster fallback for overlong tokens), `.Char` breaks by
  cluster, and `.None` disables soft wrapping.
- **Opt-out `wrap` on `ui.label` (`chiib:ui`, `chiib:widgets`):**
  `ui.Options.wrap` is `Wrap_Mode` (zero value `.Word`), so labels wrap
  by default and single-line chrome (`chip`, `toggle`, `menu`, `palette`,
  `combo`, `tooltip`, `text_input`, editor row pieces, tabs, pills)
  opts out with `wrap = .None`. `ellipsize = true` with `max_lines == 0`
  defaults `max_lines` to `1`. `assign_widths` clamps `.Fit` wrapped
  text leaves to parent `inner` width in `.Flow_Y`, `.Wrap_Y`, and
  `.Overlay` (leaving `.Absolute` unclamped).
- **Editor `Wrap_Mode`:** `Editor_State.wrap`, `Editor_Geo.wrap`, and
  `Editor_Map_Key.wrap` use `Wrap_Mode` (`.None`, `.Char`, `.Word`);
  `editor_state_new` defaults to `.None`.
- **`clip` stays opt-in + own-shadow clipping fix:** `walk_resolve_state`
  records `walk_outer_clip` (pre-own-clip, post-float-stamp) alongside
  `walk_clip`. In `emit_node`, a node's own decor `.Rect` with a shadow
  uses `walk_outer_clip` so its own `clip = .Local/.Bound` never slices
  its drop shadow while still clipping its extras and descendants.
  `widgets.modal_begin` sets `clip = .Local` on the dialog card.

## 2026-12 — Channel-based inert scope (`push_inert`), `box_hits`, `Signal.drag_started`, and Wayland DnD fixes

- **Replace `modal_scope` with `push_inert` (`chiib:ui`, `chiib:widgets`):**
  Removed `modal_scope_key`, `modal_focus_key`, `set_modal_scope`,
  `modal_prev_node`, `wheel_blocked_by_modal`, and
  `tooltip_blocked_by_modal`. Replaced them with a general
  channel-bitset input suppression scope:
  `Input_Channel :: enum u8 { Pointer, Keyboard, Wheel }`,
  `Input_Channels :: bit_set[Input_Channel; u8]`, `INPUT_ALL`,
  `push_inert(ctx, on: bool, channels := INPUT_ALL)`, `pop_inert(ctx)`,
  `scope_inert(ctx) -> Input_Channels`, and `inert_has(ctx, ch)`.
  Declared nodes snapshot `Inert_Pointer`, `Inert_Keyboard`, and
  `Inert_Wheel` in `Node.flags` without altering visuals or semantic
  `.Disabled`. Pointer/keyboard/wheel queries and widgets respect the
  active inert channels; `hit_claimant`, `tab_target`, and
  `focus_is_text` skip inert nodes while `arbitrate_focus` preserves
  `focus_id` across temporary inertness. Multi-popup overlap policy
  belongs to the application layer; `widgets.modal` remains in
  `chiib:widgets` without a core modal scope.
- **Inbound DnD & procedural hit-testing (`chiib:shell`, `chiib:ui`, `chiib:platform/wayland`):**
  Exposed `shell.shell_window_ctx(s, key) -> ^ui.Context`, whole-box
  `ui.box_hits` (surface) / `ui.subtree_hits` (includes non-floating
  descendants), box-local rect `ui.box_rect_contains` (no occlusion) /
  `ui.box_rect_hits` (surface) / `ui.subtree_rect_hits` (subtree), and
  window-local rect `ui.rect_hits(ctx, rect, pos, z := 0)` (occlusion
  aware, pairing with `ui.point_in_rect`). All `ctx` hit-tests query
  `prev_tree` during build and the freshly solved `cur_tree` between
  `end_frame` and `begin_frame`. Fixed `dnd_answer(disp, false)` on
  Wayland v3+ offers to also clear actions with
  `wl_data_offer_set_actions(..., DRAG_ACTION_NONE, DRAG_ACTION_NONE)`.
- **Outgoing drag (`chiib:ui`, `chiib:platform/wayland`):**
  Added one-shot `Signal.drag_started: bool` (true on the single frame
  drag slop is crossed; schedules `wake_next_frame`). Fixed Wayland
  `window_start_drag` to require an active held pointer button
  (`pointer_buttons_down > 0`) and use dedicated
  `last_pointer_press_serial` rather than `last_input_serial`.

## 2026-12 — 1-based `Font_Id`/`Face_Id`, multi-face fallback, Linux Fontconfig, color emoji strikes, and linear-light text contrast

- **Separate 1-based `Font_Id` (role) and `Face_Id` (concrete face):**
  `FONT_NONE :: Font_Id(0)` and `FACE_NONE :: Face_Id(0)` are strictly
  unset/inherit sentinels (`ui.resolve_font` falls back through explicit
  override → open-frame ambient font → `ctx.default_font` → first
  declared role). Valid `Font_Id`s (`1..=len(specs)`) name font roles
  (`Font_Spec`: family chain + weight + slant); valid `Face_Id`s
  (`1..=len(faces)`) name concrete loaded faces (`Glyph.face` and
  `rasterize_glyph` take `Face_Id`). Fixes the `Font_Id(0)` inheritance
  collision where overriding back to `body` inside a `mono` container or
  span was ignored. `Shell` resolves `font_body` (`sans-serif`) and
  `font_mono` (`monospace`) at startup and seeds `ctx.default_font`.
- **Multi-face `.notdef`-span fallback + Linux Fontconfig (`chiib:text`):**
  `impl_shape` runs a recursive `.notdef`-cluster fallback walk over
  `[primary, role.chain...]` → loaded face pool (`FT_Get_Char_Index`) →
  OS discovery (`odin/text/fontconfig_linux.odin`, dynamic
  `libfontconfig.so.1` bindings using `FC_CHARSET` + `FcFontMatch`, no
  background disk scan; disabled in tests via `disable_system_fonts`).
  System fonts load lazily via `FT_New_Face` with `.ttc` `face_index`
  and deduplication by `(path, face_index)`. Loading a face bumps
  `face_epoch` and clears the 64-entry negative-miss ring so cached tofu
  runs automatically re-shape.
- **Color emoji & fixed-size bitmap strikes:** `backend_harfbuzz.odin`
  detects `FT_FACE_FLAG_FIXED_SIZES` / `FT_FACE_FLAG_COLOR`, selects the
  closest strike via `FT_Select_Size`, passes `FT_LOAD_COLOR`,
  un-premultiplies `FT_PIXEL_MODE_BGRA` for straight sRGB atlas storage,
  and box-downscales strikes to requested `size_px`. Color glyphs are
  modulated only by run opacity `a` (not tinted by foreground RGB).
- **Linear-light text crispness (no subpixel positioning):** Enabled
  FreeType stem darkening (`FT_Property_Set` on `autofitter` and `cff`,
  `no-stem-darkening = 0`) and added a matching luminance-aware coverage
  contrast curve (`mix(0.68, 1.18, sqrt(luma))`) in both
  `odin/backends/vulkan/shaders/text.frag` (recompiled `text.frag.spv`)
  and `odin/backends/software/paint.odin`.


## 2026-12 — Part I Regression Hardening (Slices A, C, D)

- **Core UI, layout, scroll & animation (Slice A):**
  - Wired `Node_Flag.Level_Lift` (removing unused `Layer_Set`): sticky
    headers and overlay scrollbar thumbs stamp `Level_Lift` down their
    subtrees; `walk()` and hit/shadowing priority rank by
    `(z, level, preorder)`.
  - `scroll_begin` reserves `gutter` via panel padding and sizes
    single-axis wrappers with `sizing_fill(1)` on the cross axis so
    `fill()` children and wrapping text do not collapse to `0`;
    Shift+wheel rotation no longer mutates `ev.delta` on declined
    remainders.
  - `Wrap_X`/`Wrap_Y` place floats after non-floating siblings (keeping
    non-deferred `(z, level, preorder)` walk order); root `.Pct` resolves
    against `ctx.avail`; `Wrap_Y` `.Stretch` stretches to column width;
    custom-layout `Space` uses per-axis `has_forced_x`/`has_forced_y`
    clamped to `min`/`max`; `emit_custom_draw` leaves `dl.layer = 0`;
    `clip_intersect` preserves smaller inner `Rect` bounds inside
    `RRect`; `walk` performs CPU-side AABB clip culling; `flatten_path_subpaths`
    and `point_in_polygon` preserve multi-subpath boundaries (`starts`).
  - `ui.anim`/`ui.anim_from` automatically schedule `wake_next_frame`
    while `current != target`, snap when `half_life_ms <= 0` or post-step
    within `eps`, guard against same-frame double-stepping, and cap
    active `dt_ms` at `50 ms`. Removed unused animation fields from
    `Ix_State` (widgets use `ui.anim`).
- **Text, glyph atlas, images & buffer (Slice C):**
  - `text.Cache` splits alpha and color atlas packing cursors, grows
    `1024 -> 2048 -> 4096` (attempting growth before rejecting wide
    glyphs), and on full at `4096²` clears and resets the full plane,
    purging its glyph entries and bumping `alpha_reset_gen`/`color_reset_gen`
    so GPU backends re-upload cleanly instead of permanent `.Atlas_Full`.
  - Cache `size_px` quantizes to 1/4 px (`quantize_size_px`), `declare_font`
    is idempotent, `evict_shaped` uses a running `shaped_bytes` total with
    O(N log N) cold sorting, and `adjust_hinted_advances` memoizes
    `(face, size, gid)` advance deltas.
  - `wrap = .None` with `!ellipsize` preserves hard `\n` breaks and no
    longer trims overflowing glyphs in `walk.odin`; `ellipsize` trims on
    cluster boundaries.
  - `buffer.Document` maintains 1-indexed byte and line Fenwick trees
    (`byte_bit`, `line_bit`) for O(log C) lookups, splits oversized merged
    chunks after deletions, exposes `document_each_line` for O(N) editor
    `line_map_sync`, treats `_` as a word rune, fixes punctuation deletion
    in `del_word_back`/`fwd`, and expands `is_extended_pictographic`.
  - `images.decode_png` accepts 1/2-channel grayscale PNGs, `convert`
    honors `Color_Range.Limited`, and `Texture_Fit.Native` clamps `dst`
    to box bounds with centered UV cropping.
- **Vulkan synchronization, clipping & shaders (Slice D):**
  - Per-slot dynamic buffers (`inst_bufs[MAX_IN_FLIGHT]`,
    `path_batch_buf[MAX_IN_FLIGHT]`, `effect_ubo_buf[MAX_IN_FLIGHT]`,
    `grad_ubo_buf[MAX_IN_FLIGHT]`, `custom_ubo_buf[MAX_IN_FLIGHT]`,
    `clip_path_buf[MAX_IN_FLIGHT]`, `clip_batch_buf[MAX_IN_FLIGHT]`) and
    per-slot effect/custom descriptor sets eliminate `MAX_IN_FLIGHT = 2`
    cross-frame GPU races.
  - Each `Swapchain_Target` owns its own `scene`/`scene_fb`/`comp_set`
    and per-swapchain-image `sem_render_done` (`swap_idx`), eliminating
    multi-window scene thrashing and `VUID-vkQueueSubmit-pSignalSemaphores-00067`.
  - Deferred `retire_queue` replaces immediate `buffer_free`/`wait_all_fences`
    on buffer growth and `texture_unregister`; CPU `Tex_Entry.chain.data`
    is freed immediately after GPU upload; descriptor pools grow on demand;
    `MAX_LAYERS :: 16` caps offscreen layers; physical device selection
    filters by required features before scoring.
  - Path clips rasterize inside the frame command buffer (zero per-clip
    `vkQueueWaitIdle`) and fail closed (0 coverage) on atlas overflow.
  - Recompiled shaders fix transparent `PRE_MULTIPLIED` swapchain
    premultiplication (`comp.frag`), `.Copy` blend `srcRGB = .ONE`,
    thick borders (`2 * bw >= min(w, h)`), smoothstep drop shadows
    (`rect.frag`), L2 `textureGrad` + `samplerAnisotropy` (`image.frag`),
    and paired bilinear-tap Gaussian blur (`blur.frag`).
  - `upload_glyphs` tracks each plane's active row top (`glyph_alpha_row_y`,
    `glyph_color_row_y`) so glyphs packed into the remainder of a
    partially-uploaded row before wrapping to a new row upload from the
    top of the old row rather than clipping their upper pixels.

## 2026-12 — Part I Regression Hardening (Slices B & E)

- **Breaking `widgets.sash` contract:** `sash(ctx, opts, st)` no longer
  mutates an app offset pointer; `Sash_State` keeps only `active`, and
  `Sash_Result.offset` is signed cumulative travel since press in
  physical px (`+` right/down, `-` left/up). Callers latch their pane
  base on `started` and apply `base + offset` (left/top panes) or
  `base - offset` (right/bottom panes); the sash box carries
  `Sem_Opts{role = .Slider, label = "Splitter"}`.
- **Editor/text-input (Slice B):** `Ctrl+Shift+Z` redoes; Navigate-mode
  Tab handles only unmodified/Shift chords (Ctrl/Alt Tab pass through)
  and Shift cycles backward; `editor_reveal` uses `eo.caret_w`;
  `Text_Input_Opts.placeholder_color` styles the empty hint (default
  sRGB8 130/134/144, themed `on_surface_faint`); caret navigation
  restarts blink; internal labels are `no_select`; preedit target
  clauses draw 2 px solid with 1 px dashes clipped around them; word
  deletion treats `_` as word and eats punctuation/word segments
  adjacent to whitespace like `buffer`.
- **Widgets (Slice B):** combo debounce 0 reports immediately under
  `Filter.Local`, trims Unicode whitespace via `ui.trim_space`,
  resyncs closed+unfocused text from `shown`, and restricts fuzzy prefix
  bonuses to labels; tooltip rest delay uses a deadline `ui.wake`
  instead of spinning; `Tooltip_Style.body_border_w` and
  `Modal_Style.border_w` replace hardcoded 1 dp borders.
- **Wayland/D-Bus/Shell (Slice E):** pointer buttons and releases carry
  modifiers and `ui_code`; `xkb_key_base` rejects controls/named
  non-printables; IME `delete_surrounding_text` forwards UTF-8 byte
  lengths as `Ime_Delete_Surrounding` (widgets clamp to rune
  boundaries), and redundant empty `Ime_Preedit` clears are suppressed
  in single-window `run`; libdecor windows skip
  `xdg_surface_set_window_geometry`; integer scale fallback tracks
  per-output scales and per-surface entered outputs until
  `preferred_buffer_scale` arrives; `ui.Context.clipboard_dirty` is a
  one-shot publish trigger so identical text re-publishes after an
  external overwrite; clipboard/drop reads are bounded at 1 s/5 s;
  DnD records acceptance and app-chosen MIME, skips rejected drops,
  finishes only after a successful read, and records the drag source's
  accepted action; tray emits `NewIcon`, resets `Pending` when the
  watcher disappears, and serves dbusmenu `GetProperty` /
  `GetGroupProperties` per item id; portal shortcuts reuse the live
  session (closing it with `Session.Close` when dropped) and mark
  unreturned shortcuts `.Denied`, while unrelated portal signals pass
  through; shell frame-error diagnostics log on the rising edge and
  every 60th consecutive frame.

## 2026-12 — Part I Vulkan Quality Follow-ups (Slice D polish)

- **Path AA + shared-vertex strokes:** `tess_fill` analytic edges are a
  smooth 1 -> 0 ramp across ±0.5 px (core inset 0.5, fringe band spanning
  inner cov 1 to outer cov 0; thin tips split the ramps at their coverage
  intersection; horizontal edges multi-sample along the edge for concave
  orientation). `tess_stroke` shares per-vertex offsets: inner sides trim
  to the offset-line intersection and outer miter/bevel/round wedges are
  filled once, removing overlapping segment/join triangles that
  double-blended translucent strokes.
- **Color emoji atlas (supersedes the straight-sRGB storage note):**
  `FT_PIXEL_MODE_BGRA` premultiplied sRGB bytes are stored premultiplied
  (repacked BGRA -> RGBA) in an `R8G8B8A8_UNORM` atlas; box downscaling
  averages channels and alpha independently. `text.frag` and the software
  twin un-premultiply in the encoded domain, decode sRGB to linear, and
  multiply by the run tint (RGB and alpha), eliminating bilinear dark
  fringes around transparent emoji edges.
- **Custom shader clip exposure:** custom shader sets bind `clip_atlas_img`
  (binding 0) and `Effect_Head_UBO` containing the full `Clip_Bake`
  (binding 2) alongside the bounding scissor; `custom_test.frag` applies
  rounded-rect SDF / path-mask coverage and `effect_test` pins both clip
  kinds.

## 2026-12 — Generic Composited Subsurfaces & Video Architecture

- **Content-agnostic core `Subsurface` (`odin/docs/design/subsurfaces-and-video.md`):**
  supersedes the video-specific Rust `DESIGN-video.md`. Core supports
  generic OS-composited child surfaces (`Subsurface_Layer :: enum u8 {
  Underlay, Overlay }`, `Subsurface_Input_Mode :: enum u8 { Pass_Through,
  Native }`) usable by video, CEF OSR, and independent-cadence viewports.
  No `.Inline` subsurface mode (main-swapchain rendering stays
  `ui.texture()` / `Canvas`) and no speculative core `Subsurface_Caps`
  struct (`subsurface_create` returns typed `Subsurface_Error` on
  unsupported environments).
- **Hole-punching (`Blend_Mode.Erase`) & Vulkan `.Copy` fix:**
  add `Blend_Mode.Erase` (Porter-Duff `Destination-Out`: `ZERO,
  ONE_MINUS_SRC_ALPHA, ZERO, ONE_MINUS_SRC_ALPHA`) to `render.Blend_Mode`
  (`Cmd` stays 32 B) so `.Underlay` boxes erase prior paint to
  `(0, 0, 0, 0)` with rounded-corner SDF AA while subsequent borders,
  controls, and popups paint cleanly on top. Fix the existing Vulkan
  `Blend_Mode.Copy` alpha divergence across `{rect,path,image,text,grad}.frag`
  via `dualSrcBlend` (`ONE, ONE_MINUS_SRC1_ALPHA`).
- **Always-`PRE_MULTIPLIED` main swapchain:** main window targets always
  request `PRE_MULTIPLIED` composite alpha when supported (eliminating
  mid-session swapchain-recreate stutters on backdrop changes or first
  underlay attach), keeping opaque scene clear + Wayland opaque-region
  subtraction around underlay holes on `.Opaque` windows. If a surface
  truly lacks `PRE_MULTIPLIED`, `.Underlay` returns `.No_Alpha`.
- **Presentation threading:** shell thread owns subsurface lifecycle and
  per-frame geometry/clip/z-order commits (`desync`↔`sync` handshake on
  Wayland); producer threads (or shell thread) call `subsurface_present`
  directly on their own cadence with narrow queue/handshake locking so
  slow UI builds never stall subsurface presentation.
- **Scene conflicts & optional `chiib:video`:** core does not attempt
  automatic fallback on rotation/skew or `Backdrop_Blur` over underlays;
  an O(1) `has_non_aligned` flag emits a rising-edge diagnostic warning
  via `shell_report`. Video playback (`chiib:video`, `Trc.Bt1886`/`Hlg`,
  `Primaries.Bt601`, YUV) stays an optional later slice (S5); core
  subsurface slices validate with lightweight synthetic content.

## 2026-12 — Video & Audio Support (S5a & S5b)

- **No link-time media dependencies (`odin/docs/design/subsurfaces-and-video.md`
  §4):** FFmpeg 9.x tuple (`libavutil.so.61`, `libswresample.so.7`,
  `libswscale.so.10`, `libavcodec.so.63`, `libavformat.so.63`) and PipeWire
  (`libpipewire-0.3.so.0`) are loaded at run time via `core:dynlib`; no
  `-dev` packages and no link-time libraries. Missing/incompatible libraries
  return typed errors with diagnostics naming the failed library/directory/
  symbol. FFmpeg loads in strict reverse-dependency order from one candidate
  directory (or all from the system loader); both loaders keep successful
  libraries process-resident (FFmpeg tuple cached once; PipeWire `pw_init`
  once).
- **Codec/platform isolation:** `chiib:video` and `chiib:audio` stay pure
  safe Odin with no `foreign`, platform, or backend imports. Contained FFI
  lives only in `chiib:video/ffmpeg` and `chiib:audio/pipewire`; every
  mirrored C struct is offset-checked in tests and in `scripts/verify-abi.c`.
- **Colorimetry and YUV math (`chiib:images`):** `Trc.Bt1886` is pure 2.4
  gamma; `Trc.Hlg` applies inverse OETF plus BT.2100/BT.2408 OOTF on the RGB
  triple (1.0 == 203 nits). `Primaries` adds `Bt601_Ntsc`/`Bt601_Pal`; a
  separate `Yuv_Matrix` (`Bt709`/`Bt601`/`Bt2020_Ncl`) keeps matrix and
  primaries independent. `YUV_Frame` supports `Yuv420p`, `Nv12`, `P010`,
  `Yuv420p10` with signed linesizes, odd dimensions, bit-depth-accurate
  limited/full range, clamp-before-TRC, and no post-gamut clamp; output is
  linear premultiplied Rec.709 RGBA16F via `convert_yuv_to_linear[_into]`
  (LUT-accelerated, `_into` zero-allocation).
- **Unified decoder seam & timeline (`chiib:video`):** one synchronous
  `Frame_Source.decode_step` yields `Video`, `Audio`, or `Eof` with borrowed
  views valid until the next call; `Timeline` presents the latest frame
  `<= now`, counts drops without catch-up seeking, and holds the last frame
  at EOS. `Media_Clock` derives from the audio sink position with a seamless
  monotonic fallback (pause, mute, no audio, audio EOS), rebased on open and
  seek with backward-jitter clamping.
- **Audio core + PipeWire:** `chiib:audio` defines the `Sink` proc-table and
  a lock-free SPSC `Sample_Ring` (power-of-two frame capacity, monotonic
  acquire/release counters, producer `discard_until` flush leaving
  `read_idx` consumer-only, silence fill + underrun counting).
  `chiib:audio/pipewire` owns a `proc "c"` RT callback with zero Odin
  context/alloc/locks/syscalls, a pure SPA POD builder, lock-safe teardown
  (destroy stream under lock, unlock, stop thread loop, free ring), and an
  interpolated clock guarded against zero denom/now and underrun.
- **Streaming texture upload (`backends/vulkan` + software):**
  `texture_create_streaming` allocates one reusable 1-mip RGBA16F image and
  pending host slice (one descriptor refresh at creation);
  `texture_update_linear` copies into pending pixels with no allocation and
  no `desc_dirty`; `render_frame_to` uploads dirty entries in-frame through
  the staging ring with READ_ONLY→TRANSFER_DST→READ_ONLY barriers (no
  per-frame `vkAllocateMemory`, `vkQueueWaitIdle`, `wait_all_fences`, or
  descriptor rewrite). Software uses the 1-level `Mip_Chain` directly.
- **FFmpeg 9.x decoder (`chiib:video/ffmpeg`):** minimal exact-offset ABI
  mirrors with opaque `AVCodecContext`/`SwsContext`/`SwrContext`; `Decoder`
  implements `Frame_Source`, opens video/audio streams independently
  (missing decoder -> `Unsupported_Codec`), resamples audio to interleaved
  F32 target via swresample, passes Yuv420p/Nv12/P010/Yuv420p10 zero-copy,
  repacks other formats via cached SwsContext, maps color tags with SDR
  BT.709 fallbacks, seeks with decoder flush/swr reset/bounded preroll, and
  drains flush + swr delay before Eof.
- **Player example (`examples/video`):** 3-thread decode/PipeWire-RT/UI
  pipeline with a 3-slot video ring, condvar waits bounded at 5 ms, seek
  serial handshake, first-post-seek rebase, streaming texture recreation on
  dimension change, keyboard controls, and HUD; S5c (GPU YUV shaders and
  child-swapchain video path) remains deferred.

## 2026-12 — Android Platform Architecture (Spike A0 outcomes, D1–D7 locked)

Source evidence: `spikes/odin-android/REPORT.md` and
`odin/docs/design/android-spike-report.md` (probed on Odin
`dev-2026-12-nightly` `-subtarget:android`, NDK r30, x86_64 API 37 emulator;
physical mobile GPU validation remains a Slice A3/A4 gate).

- **D1 — Minimum Android API 34:** matches Odin's `-minimum-os-version:34`
  default and provides `ASystemFontIterator`, `ASurfaceControl` +
  `setPosition`, `WindowInsetsAnimation`, `OnBackInvokedCallback`, `AAudio`,
  and `AMediaCodec` natively (use `AMediaCodec_createDecoderByType` rather
  than API 36 `AMediaCodecStore`). Keep API 30–34 calls isolated inside
  `platform/android` so lowering to API 29 later remains localized.
- **D2 — Thin Java `Activity` + `SurfaceView` + JNI host:** plain Java
  compiled with `javac --release 11` + `d8` + `aapt2` + `apksigner` (no
  Gradle, Kotlin, or AndroidX dependency). Gives one clean owner of
  `ANativeWindow` (`SurfaceHolder.Callback2`), batched `MotionEvent`,
  `InputConnection` software IME, UI-thread `Choreographer`, live
  `WindowInsetsAnimation`, and `OnBackInvokedCallback` predictive back,
  avoiding `NativeActivity`'s competing `AInputQueue`/`NativeContentView`
  input and IME conflicts.
- **D3 — Target ABIs:** `arm64-v8a` (devices) + `x86_64` (KVM emulator); no
  32-bit `armeabi-v7a`/`x86`.
- **D4 — Text stack:** static cross-compiled **FreeType + HarfBuzz**
  (~2 MB stripped/ABI) paired with NDK **`ASystemFontIterator`** (replacing
  Fontconfig on Android, handling `.ttc` collection indices and
  `/android_asset` embedded fallback). Keeps 100% of `chiib:text` shaping,
  UAX #14 wrapping, and color-emoji atlas behavior shared with Linux.
- **D5 — Mobile Vulkan floor & limit-aware caps:** Android targets **Vulkan
  1.3** (desktop Linux keeps its existing Vulkan 1.2 floor + optional 1.3).
  Even on Vulkan 1.3, mobile drivers do not guarantee `dualSrcBlend` or
  4096 non-update-after-bind sampled image descriptors, so `vk_backend`
  negotiates `max_textures` against device limits (using
  `UPDATE_AFTER_BIND` where supported), degrades `Blend_Mode.Copy` cleanly
  when `dualSrcBlend == false`, keeps `samplerAnisotropy` optional, applies
  `preTransform = currentTransform` with 90°/270° extent swap and composite
  UV rotation, chooses `compositeAlpha` from `supportedCompositeAlpha`
  (handling `INHERIT`-only surfaces), destroys the old swapchain before
  `vkCreateSwapchainKHR`, and loads `"libvulkan.so"` on Android.
- **D6 — Audio backend:** `chiib:audio/aaudio` (dynamically loaded
  `libaaudio.so`, `AAudioStream_getTimestamp` mapped onto `chiib:audio.Sink`
  and `video.Media_Clock`).
- **D7 — Video backend:** `chiib:video/android` (`AMediaCodec` +
  `AHardwareBuffer` -> `VK_ANDROID_external_memory_android_hardware_buffer`
  zero-copy + CPU fallback mapped onto `chiib:video.Frame_Source`).

## 2026-12 — Slice A3: COLR v1 rasterizer and mobile gesture physics

- **COLR v1 (`text/colrv1.odin` + `backend_harfbuzz.odin`):** OpenType
  COLR v1 color glyphs are rasterized in-library on CPU from FreeType's
  paint graph (`FT_Get_Color_Glyph_Paint` / `FT_Get_Paint` /
  `FT_Get_Paint_Layers` / `FT_Get_Colorline_Stops` + `FT_Palette_Select`)
  into premultiplied-sRGB RGBA for the existing color atlas. This keeps
  `chiib:text` cross-platform (Android + Linux desktop) instead of an
  Android-only Skia/Canvas JNI path. FreeType's `FT_Render_Glyph` renders
  `PaintGlyph` outlines under a 2x3 affine stack; gradients, transforms,
  composite modes, clip boxes, and depth/node caps live in the library.
  ABI mirrors are verified against host and 2.13.3 headers by
  `scripts/verify-abi.c`; the standard BGRA bitmap path (CBDT/sbix) stays
  first, and `sys_face_supports_codepoint` accepts COLR v1 faces.
- **Touch scroll (`ui/scroll.odin`):** touch drag records a 6-sample
  velocity ring, launches exponential fling (`FLING_FRICTION 3.2`,
  threshold/clamp 120..6000 dp), rubber-bands edge drags into a bounded
  overscroll, returns it with `exp(-14*dt)`, snaps strictly to rest with
  no wake at 0% idle, and treats a touch press during fling as tap-to-halt
  (suppresses the lift click). Mouse/wheel paths stay exact and immediate.
- **Gestures (`ui/interaction.odin`):** `ui.long_press` is timer-based with
  one exact deadline wake, 8 dp touch / 4 dp mouse-pen slop cancellation,
  focus-loss/Pointer_Cancel cancellation, one-shot fire, and click
  suppression on lift. `ui.Context` carries a fixed `MAX_POINTERS = 8`
  zero-alloc pointer table; primary pointer drives existing mouse/claimant
  behavior, secondary pointers update the table without clicks. `ui.pinch_pan`
  is Bucket B while moving and Bucket A on start/end/cancel; multi-touch
  suppresses single-pointer clicks and touch scrolling. Android forwards
  `ACTION_POINTER_DOWN/UP` and packed multi-pointer `ACTION_MOVE` through
  `ChiibView.java` + JNI.



## 2026-12 — Slice A4a: Android audio, hardware video & cross-thread wake

- **Cross-thread wake & lifecycle:** `platform/android/jni.odin` registers a
  non-blocking `eventfd` on the UI thread's `ALooper` (`ALooper_addFd`);
  `android_request_frame_any_thread()` atomically sets a wake flag and writes
  one eventfd token without JNI attachment. The callback drains the fd first,
  then clears the wake flag with `atomic_exchange` (re-draining if a producer
  set the flag during the drain) so a concurrent wake cannot be dropped, and
  invokes the Android shell host wake hook (marks the entry dirty and
  schedules a Choreographer frame when resumed/attached).
  `shell_handle`/`handle_request_frame` use this path on Android. The Android
  app config adds optional `on_pause`/`on_resume` (plus
  `on_surface_destroyed` for producer teardown ordering) lifecycle hooks.
- **`chiib:images` `YUV_Format.Nv21`:** 2-plane Y + interleaved VU (v at
  even byte, u at odd) with conversion parity pinned against Nv12 with
  swapped chroma bytes.
- **`chiib:audio/aaudio`:** dynamically loaded `libaaudio.so` output sink
  (shared, usages MEDIA/MOVIE, 48 kHz stereo f32, 1.0 s `Sample_Ring`).
  Opens with `AAUDIO_PERFORMANCE_MODE_LOW_LATENCY` and retries with
  `AAUDIO_PERFORMANCE_MODE_NONE` if the MMAP path fails to open/start
  (`sink_low_latency` exposes which mode opened). RT callback touches only
  the ring/atomics; error callback only latches `AAUDIO_ERROR_DISCONNECTED`
  -> `Device_Lost`; flush is ring discard + `requestFlush` while paused;
  close stops/closes the stream off the callback thread.
  `compute_aaudio_clock` uses `AAudioStream_getTimestamp` with queued-frame
  latency and monotonic interpolation over elapsed time since the timestamp
  (not clamped to one burst; phones can update timestamps ~100 ms apart, and
  clamping froze media time then jumped, dropping video frames), capped at a
  500 ms safety limit and disabled while paused or underrunning so a stalled
  driver timestamp cannot drift unboundedly; invalid timestamp ->
  `valid=false`.
- **`chiib:video/android`:** dynamic `libmediandk.so` loader; exact
  `AMediaCodecBufferInfo` mirror verified against NDK r30 headers by
  `verify-abi.c`; `AHardwareBuffer` usage bits fixed to
  `GPU_SAMPLED_IMAGE = 1<<8` and `COMPOSER_OVERLAY = 1<<11` (asserted in
  `verify-abi.c`). CPU video decodes to `AMediaCodec` ByteBuffers
  (`color-format` 19 planar I420 or 21 semi-planar NV12) mapped by
  `classify_yuv420_bytebuffer` with stride/slice-height/crop and even-chroma
  snapping; `AMediaCodecBufferInfo.offset` is applied to video and audio
  output slices. The originally planned NDK `AImageReader` `YUV_420_888`
  path was a library defect on physical Samsung/Qualcomm hardware: the codec
  delivered `VENUS_NV12_UBWC` (`0x7FA30C06`) buffers whose `AImage` plane 0
  worked but U/V pointers were null; AHB mode still uses a `PRIVATE`
  `AImageReader`. The unused AImage plane/crop/timestamp classifier and
  loader symbols were removed. Color keys map to SDR BT.709/Limited defaults
  (SD height -> BT.601 matrix) from the extractor track format; decoder
  output-format color-standard guesses are ignored so CPU and AHB paths
  stay consistent. Audio PCM16/F32 folds 1/2/6 channels to stereo f32 and
  resamples fractionally in pure Odin (reusable scratch). Synchronous
  `Frame_Source` supports extractor fd/offset/length
  (`AAsset_openFileDescriptor64` for uncompressed APK assets),
  format-change handling, bounded preroll seek, and EOS drain. AHB output
  transfers ownership of the acquired `AImage` to the caller as a distinct
  `Ahb_Image` handle (`Ahb_Output.image`, released with
  `ahb_image_release`) so the codec cannot reuse an AHardwareBuffer while
  it is queued or displayed (`AImageReader` max images 8); the acceptance
  app detaches slot images under `st.mutex` and calls `AImage_delete`
  outside the lock.
- **Packaging/demo:** `build-android-apk.sh` stores `.webm/.mp4/.mkv`
  assets uncompressed under `assets/`; `examples/android_video` is the
  3-thread acceptance player (CPU YUV/streaming texture, AAudio clock,
  Play/Pause, ±5 s seek, Restart, Mute, Loop, modal HUD, lifecycle parking,
  periodic idle check). Emulator telemetry (API 37 x86_64 llvmpipe):
  AAudio opens with valid timestamps (~141 ms emulator pipeline latency),
  both decoders open the 4 s 480x270 VP9+Opus asset; Auto selects Subsurface
  Underlay; CPU uses planar ByteBuffer `color-format=19`; AHB Tex succeeds
  through llvmpipe external-YCbCr import and plays the full clip; rapid
  path switching and rotation (`preTransform=ROTATE_90`) work; playback
  advances to EOS/idle.

## 2026-12 — Slice A4b: Android subsurfaces, zero-copy AHB -> Vulkan & spike retirement

- **Android composited subsurfaces:** NDK `ASurfaceControl` /
  `ASurfaceTransaction` dynamically bound from `libandroid.so`;
  `platform/android/subsurface.odin` owns controls/transactions,
  AHardwareBuffer refcounts and acquire-fence ownership; completion
  callbacks carry only a heap `Pending_Release`, releasing the previous
  buffer safely off any thread. `subsurface_geom.odin` maps placements to
  `z = -(1+z_order)` underlay / `+(1+z_order)` overlay, proportional source
  crop in child buffer pixels, destination inverse-mapped into the parent
  pre-rotated buffer coordinates, and an inverse child buffer transform
  (identity/270/180/90 for parent pre-rot 0/1/2/3). `ChiibView` sets
  `PixelFormat.TRANSLUCENT`. `plat.Native_Surface.translucent` is set from
  `ANativeWindow_getFormat == RGBA_8888`; Android main targets prefer
  `PRE_MULTIPLIED` when supported and `composite_alpha_is_transparent`
  treats `INHERIT` as premultiplied alpha only for translucent windows, so
  `.Underlay` works with `INHERIT` on the translucent SurfaceView while
  opaque windows still return `.No_Alpha`. Presentation accepts an optional
  release token per buffer (`Buffer_Release_Proc`) so an owned AImage outlives
  the SurfaceFlinger transaction; the shell batches one
  transaction per frame,
  hides absent subsurfaces, warns on non-aligned transforms, and tears all
  children down (`reparent(nil)` + apply + release) before `ANativeWindow`
  release and app surface-destroyed callbacks.
- **Zero-copy AHB -> Vulkan:** device creation enables
  `VK_ANDROID_external_memory_android_hardware_buffer` +
  `samplerYcbcrConversion` when present, and `VK_EXT_queue_family_foreign`
  when available. `ahb_android.odin` queries
  `vkGetAndroidHardwareBufferPropertiesANDROID` (external format + suggested
  model/range/chroma/components), caches a conversion + immutable combined
  sampler + per-signature descriptor set layout (binding 1 carries the
  immutable `pImmutableSamplers` conversion sampler, required by Vulkan;
  a dynamic sampler left Adreno uncompiled for range expansion and washed
  out colors) + pipeline layout + lazy pipelines per external format
  signature, uses `props.allocationSize` for dedicated AHB memory import,
  gates `chromaFilter` on `SAMPLED_IMAGE_YCBCR_CONVERSION_LINEAR_FILTER`,
  acquires the image from `VK_QUEUE_FAMILY_FOREIGN_EXT` to the graphics
  family when the extension is present, and retires replaced images
  through the retire queue. External formats (`externalFormat != 0`) create
  conversion/image/view with `VK_FORMAT_UNDEFINED` plus
  `VkExternalFormatANDROID`/conversion pNext as required by the spec (using
  the equivalent format sampled black on Adreno). External textures own
  `MAX_IN_FLIGHT` descriptor sets (`ext_desc`/`ext_pool`) refreshed for the
  active slot before baking each frame, so `texture_update_ahb` swaps the
  imported image without draining GPU fences; the old `AImage` release
  callback runs when the retired `VkImage` is destroyed after its frame
  fences complete. `texture_unregister` still drains the GPU and frees
  retired external images before returning so callers can release their
  AImage; the acceptance app tracks the current AHB texture AImage and its
  old AImages through the retire queue.
  `weld.odin` flushes external-YCbCr image records into dedicated runs
  binding the conversion sampler and `image_ycbcr.frag` (YCbCr -> encoded RGB
  in sampler, then TRC decode + primaries matrix to linear Rec.709 matching
  `chiib:images`, packed dims/trc/primaries in `Image_Inst.meta`); the
  compiled `image_ycbcr.frag.spv` is checked by the shader diff gate.
  Unsupported devices/buffers fall back to the CPU ByteBuffer path.
- **Demo paths & spike retirement:** `examples/android_video` adds a Path
  Mode selector (`Auto` / `Subsurface` / `AHB Tex` / `CPU`) over a rounded
  video surface with overlay controls and a modal, switching CPU/AHB
  decoders via seek-resync; queued-slot counting includes AHB slots so the
  first post-seek/path-switch frame wakes the UI, and `.Subsurface` uses the
  centered aspect-fit rect of the video area (matching `ui.texture` Fit)
  instead of stretching to the whole box. On the API 37 emulator
  (`INHERIT` composite alpha + `translucent=true`, llvmpipe): Auto selects
  Subsurface Underlay; AHB decoder negotiates PRIVATE `AImageReader`;
  AHB Zero-Copy Texture imports through llvmpipe external YCbCr and plays
  the full clip; CPU texture uses planar ByteBuffer `color-format=19`;
  rapid path switching works; AAudio opens low-latency with valid
  timestamps (~141 ms emulator latency); rotation keeps
  `preTransform=ROTATE_90` and playback reaches EOS/idle. On physical
  SM-S911U1 (Adreno 740, API 37): `translucent=true` with `INHERIT`
  yields `transparent=true`; all three paths (Subsurface Underlay, AHB
  Zero-Copy Texture via Adreno AHB->Vulkan YCbCr import, CPU Texture via
  semi-planar ByteBuffer `color-format=21`) switch live, are smooth, and
  show matching colors/aspect; AAudio opens low-latency; pause/mute/loop,
  Home/resume, and rotation (`preTransform=ROTATE_90`) work and EOS parks
  idle. Visual and audio validation was performed by the user. The
  throwaway `spikes/odin-android/` directory is retired; durable findings
  live in `docs/design/android-spike-report.md` and this log. Deferred
  follow-ups: shared post-solve aspect-fit helper, opt-in translucent
  surface config, and shader/CPU color-math parity plus optional device
  validation layers.


## 2026-12 — Slice A4 follow-ups: translucent default policy, shared subsurface fit, AHB cache, parity/validation seams

- **Translucent surface policy:** PixelFormat.TRANSLUCENT remains the default
  for the Android primary SurfaceView (required by `.Underlay` hole-punching
  with `INHERIT` composite alpha). `Android_App_Config` / `android_register_app`
  gain `opaque_surface: bool` (default false): opaque-only apps opt out to
  `PixelFormat.OPAQUE` to avoid surface alpha-blend composition cost. The
  Java host queries `nativeSurfaceTranslucent()` before constructing
  `ChiibView`; `android_surface_translucent()` exposes the policy to the
  bridge.
- **Shared aspect-fit subsurface helper:** `ui.subsurface_fit(ctx, id,
  nat_w, nat_h, opts)` records a fit request on the subsurface declaration;
  the post-solve pass `subsurface_update_fit` (called from `end_frame` before
  walk, like `scroll_update_thumbs`) rewrites the leaf box's resolved rect
  using `ui.texture_fit_rect(..., .Fit)`. First frame and resizes are
  same-frame exact (no previous-frame `ui.last_rect` readback); the fit box
  is expected to fill its parent and have no children. `examples/android_video`
  uses it for centered aspect-fit subsurface placement.
- **AHB import cache and release tokens:** external textures cache imported
  `VkImage`/device-memory pairs by `AHardwareBuffer` pointer (max 8, matching
  AImageReader's recycled PRIVATE buffer pool) with LRU eviction through the
  retire queue, so `texture_update_ahb` no longer allocates/imports a new
  image every frame. Replaced `AImage` handles are released through a
  `Retire_Kind.User` release token queued at the current frame serial, so the
  callback runs after the GPU completes the last frame using that buffer; a
  format-signature change still drains GPU fences, frees old cache images and
  descriptor sets, then rebuilds. `texture_unregister`/backend teardown retire
  or free the whole cache.
- **Hardware system keys:** `ChiibView.onKeyDown` does not consume hardware
  volume keys (`KEYCODE_VOLUME_UP/DOWN/MUTE`); they return to the default
  system dispatch so volume control works while the app is focused (verified
  via adb `STREAM_MUSIC` changes on emulator and SM-S911U1). Automated
  instrumentation coverage for system-key passthrough and an optional
  `setVolumeControlStream(STREAM_MUSIC)` media-app policy remain follow-ups.
- **Validation and test seams:** `image_ycbcr.frag` color constants/formulas
  and primaries matrices are guarded against `chiib:images` by a headless
  parity test. `build-android-apk.sh --validation` enables
  `CHIIB_ANDROID_VALIDATION` (`device_create(..., enable_validation=true)`)
  and bundles a Bionic `libVkLayer_khronos_validation.so` supplied via
  `ODIN_ANDROID_VK_VALIDATION_LAYER` (rejecting host/glibc layers); no layer
  binary ships in the NDK/SDK for Android. AAudio `sink_open_with_api` is a
  test seam exercised by a mock API covering low-latency→mixer fallback and
  `AAUDIO_ERROR_DISCONNECTED` latches; `AMediaCodecBufferInfo.offset/size`
  slicing is factored into tested `output_buffer_slice`.


## 2026-12 — SVG pipeline: resvg static shim, shell Svg_Cache, trim and dynamic texture capacity

- **resvg static C-ABI shim:** SVG parsing/rasterization uses resvg 0.48.1
  (`svgz`, `text`, `system-fonts`, `raster-images`; no `memmap-fonts`) behind
  a small pure-Rust `staticlib` shim (`odin/images/svg_shim`, `panic=abort`,
  `opt-level=s`, LTO, strip) exporting `chiib_svg_parse`/`size`/`render`/
  `destroy`. It rasterizes on CPU into an Odin-owned RGBA8 buffer, so no
  C++ runtime (`libstdc++`/`libc++`) is linked and no pixel allocation crosses
  the boundary. The public `chiib:images` API stays pure/safe; FFI is confined
  to `svg_ffi.odin`. Linux desktop is built/verified now via
  `scripts/build-svg-shim.sh`; other targets compile `.Unsupported` stubs
  until the shim is cross-built. System fonts load lazily only for gzip or
  `<text`, and `<image>` external string hrefs are rejected (data URLs only).
- **Shell Svg_Cache and trim:** SVG texture lifetime is shell-owned and lazy
  (`Svg_Cache` starts with zero entries/textures; no entry budget, hard entry
  cap or idle TTL). Cache key is `(svg id, w_px, h_px, mode)`; tint is applied
  at draw time via `Texture_Params.tint` and is never part of the key or
  raster. Rasterization is at the rounded physical pixel size with uniform
  fit + center, matching the Rust contract. Eviction eligibility is one frame:
  `last_used_frame + 1 < current_frame`; pressure eviction retries once after
  draining/freeing retired slots, and `shell_trim_caches` (Android
  `onTrimMemory` or explicit desktop call between frames) protects entries
  used in the last completed frame. Shell teardown unregisters cached SVG
  textures before backend destruction. No texture atlas and no registry
  defragmentation.
- **Dynamic Vulkan texture capacity:** the artificial `MAX_TEXTURES = 4096`
  cap is removed. `tex_limit` is the device's sampled-image limit minus the
  one sampled-image slot reserved for the combined clip/dummy sampler (capped
  by both per-stage and descriptor-set limits); `tex_capacity` starts at 2
  (dummy + one user slot) and grows geometrically on demand up to `tex_limit`.
  UAB devices with `descriptorBindingVariableDescriptorCount` use a dedicated
  `UPDATE_AFTER_BIND` image descriptor pool with a variable-count allocation;
  the image array is the highest binding number (binding 2, with sampler
  variants on binding 1) because Vulkan requires the variable-count binding
  to be highest (VUID-VkDescriptorSetLayoutBindingFlagsCreateInfo-
  pBindingFlags-03004). Growth waits all fences, allocates the next set,
  rewrites live textures + dummy slots, swaps `inst_sets[2]` and destroys the
  old pool; `desc_layouts[2]` and pipelines stay stable. Non-variable-count
  devices allocate at the device limit instead of silently capping.

## 2026-12 — Text options and visible tab marks

- **Per-box text options:** `ui.Options` gains `letter_spacing` (physical
  px), `line_height` (physical px; 0 keeps face metrics), `text_align`
  (`Align2` with `Text_Align` Start/Center/End), and `hinting`
  (`Hinting_Mode` Default/Off/On; Default and On hint, Off disables both
  hinted advance adjustment and hinted glyph rasterization). The new fields
  are per-box only and never inherit through container `Open_Frame`s; font,
  font size and text color inheritance are unchanged. Text shaping cache
  entries key on `hinted` for every run.
- **Sparse text style stream:** per-box typography is stored in
  `Frame_Tree.text_styles` via `Text_Extra.style_idx` (reusing the unused
  `lines_off` slot), preserving `Text_Extra` at 88 bytes and `Extra_Entry`
  at 104 bytes with zero steady-state allocation. Effective line height is
  explicit `line_height` when >0, else `ascent + descent + line_gap`; the
  baseline centers the ascent/descent box in the line. Walk, bands and
  `text_hit_prev` share wrapped-line geometry with horizontal/vertical
  alignment so bands and glyphs cannot drift.
- **Per-call shaping parameters and tabs:** `text.Shape_Params` carries
  letter spacing, hinted flag, origin, tab columns and `show_tabs`. Existing
  shape wrappers stay source-compatible (hinted, cache tab columns, no
  arrow). Tab-bearing cache keys include effective tab columns, origin and
  `show_tabs`; tab-free runs still share entries regardless of origin/tab
  settings. `show_tabs` swaps each tab glyph for the face's U+2192 glyph
  when present while keeping tab advance/cluster/width, and falls back to
  the space glyph when absent. `text.measure_run` takes an optional explicit
  line height (0 = metrics).
- **Per-editor visible tab marks:** `Editor_State.show_tabs` is per-editor
  (no global cache toggle); `Editor_Opts.tab_mark` colors arrows (theme:
  `on_surface_faint` at 0.45 alpha). On the real text cache the editor shapes
  direct document-byte slices with real tab-stop glyphs and no expansion
  map; only the no-cache mock path keeps tab-to-space expansion. Row labels
  use the package-private styled-label path with editor `tab_columns`/
  `show_tabs`; `dim_tabs` colors tab bytes and splits overlapping highlights
  into sorted non-overlapping color-only spans. Demo: `examples/workbench`
  (palette "Toggle visible tabs", typography showcase).
- **Text helpers and rich text API:**
  - **No `StandaloneText`:** Odin's persistent `text.Cache` already owns
    fonts, shaping cache, atlas and eviction; measurement/hit helpers take
    `^text.Cache`, and `text.for_tests()` remains the test fixture. There is
    no frame-generation `Shaper` split or `StandaloneText` alias.
  - **App-owned `Rich_Text` only:** rich text is an app-owned object owning
    concatenated bytes and byte-range pieces, with
    `rich_text_init/destroy/clear/add` and
    `label_rich(ctx, &rt, opts)`. No transient piece-slice declaration API
    and no chained builder. `label_rich` resolves piece overrides against the
    box base style, drops base-equivalent pieces, emits sorted absolute
    `Text_Span`s, and copies text/spans into the frame tree so the object can
    be reused next frame.
  - **Slant override representation:** `Span_Style.slant` is
    `Maybe(t.Font_Slant)` (`nil` = inherit; explicit `.Upright`, `.Italic`,
    `.Oblique` override), never a numeric or `0` sentinel; no numeric
    slant/angle until the backend actually models oblique angles.
    `Span_Style.weight: u16` keeps `0` = inherit and `100..900` override. Raw
    `Text_Span.slant` changes from `u8` to `Maybe(t.Font_Slant)`; `Rich_Text`
    carries piece weight/slant as span metadata while resolving the actual
    derived face into `Text_Span.font`.
  - **Dynamic weight/slant resolution in the same slice:** `text.Font_Role`
    stores the declared family chain and `text.resolve_font(cache, role,
    weight, slant)` interns derived roles by `(role, effective weight,
    effective slant)` through the existing backend `discover_family`,
    falling back to the original role when the family cannot resolve. A
    public `ui.resolve_font(ctx, role, weight, slant)` exposes it; per-box
    `Options.weight`/`Options.slant` are per-box-only overrides, and
    `label_rich` resolves each piece's weight/slant into `Text_Span.font`, so
    shaping uses the actual derived face. `Font_Spec.width`/stretch and
    `ShellConfig.fonts` remain separate gaps.
  - **Measurement and approximation:** `ui.measure_text_metrics` takes
    `Text_Constraints` and returns `Text_Metrics` (`width` is the widest
    drawn line, not Rust's wrapped constraint fill; `line_heights`/`lines`
    ride the frame arena; `trailer` is empty unless truncation fired), with
    `text_metrics_caret_x_at` / `_byte_at_x` / `_byte_at_line_x` /
    `_boundary_xs`. `ui.text_hit` reads the current tree's text/style/spans
    and the previous rect, sharing line layout with `text_hit_prev` and the
    walk. `text.approx_width` / `approx_glyphs` memoize per-(font, quantized
    size) single-character advances with bounded tables/non-ASCII maps,
    refuse controls/fallback/tofu, and are used by the editor wrap/width
    path only where shaping has zero letter spacing and default hinting
    (and tabs agree with cache columns).
  - **Inline links split:** engine geometry stays procedural (`text_span_hit`,
    `text_span_rects`); no engine-level link/region declarations. `Rich_Text`
    may be declarative at widget level (`Rich_Piece.link`,
    `rich_text_add_link`) and `rich_text_view` wires hover/click through
    transparent clickable overlay boxes over link fragments, preserving the
    single shaped label and selection-area drag-steal behavior. Link overlay
    boxes are pointer-only (not focusable) so they do not disturb text
    selection/focus shortcuts.

## 2026-12 — Deferred scope helpers are the example/doc form

- **Keep low-level open/close and push/pop APIs public; examples/docs use
  deferred scoped helpers everywhere.** The low-level primitives
  (`row`/`end`, `push_alpha`/`pop_alpha`, `push_disabled`/`pop_disabled`,
  `push_inert`/`pop_inert`, `scroll_begin`/`scroll_end`,
  `vlist_begin`/`vlist_end`, `selection_area_begin`/`selection_area_end`,
  `modal_begin`/`modal_end`, etc.) remain public for the rare cases that
  cannot be lexically scoped (the fuzz oracle deliberately drives unbalanced
  streams). Normal app code and all examples use the scoped form so a block
  exit or early return cannot leave a declaration stack unbalanced.
- **Scoped helpers added:** `inline_scope` (with the inline slice) and the
  missing container forms `wrap_row_scope`, `wrap_column_scope`,
  `custom_layout_scope`; `selection_area_scope`,
  `selection_group_scope`; `alpha_scope`, `disabled_scope`,
  `inert_scope`; `scroll_scope` (`deferred_in_out` carrying the panel index);
  `vlist_scope` (`deferred_in_out` carrying first/last/ok); and
  `widgets.modal_scope` (`deferred_in_out` writing the close outcome through
  an out-pointer). Container helpers use `@(deferred_in=end_scope)`; stack
  scopes match their primitive's input signature exactly.
- **Example migration:** every example except the fuzz oracle now uses the
  scoped helpers for containers, scopes, selection areas, scroll/vlist and
  modals; no manual `ui.end` / pop / `scroll_end` / `vlist_end` /
  `selection_area_end` / `modal_end` remains in examples. Current docs show
  the scoped form.

## 2026-12 — Inline layout, fragments, links, underline and `Sem_Role.Link`

- **One inline formatting context, no proxy boxes:** `ui.inline` adds
  `Layout_Kind.Inline`; `inline_scope` is the deferred form. Direct text
  leaves (`label`/`label_ref`/`label_rich`) become fragmentable inline
  runs with box-only options stripped; direct normal box containers are atomic
  inline boxes with normal inner layout; direct nested `inline` containers are
  flattened inline-level groups with interaction/grouping options only.
  No `inline_text`/`inline_rich`, no `inline_block` constructor, no new
  `Node_Flag`. Container `wrap`/`text_align` live in `Container_Params`.
- **Engine-native vertical model:** text runs share a baseline from face
  metrics + explicit line height; atomic boxes are centered in the line box,
  which grows to the tallest item; no CSS `vertical-align` enum. Atomic width
  Fill/Pct resolves against inline content width; height Fill/Pct behaves as
  Fit.
- **Segment-aware line breaking:** `text.break_inline` accepts explicit
  `Inline_Segment` text/atom entries; UAX #14 runs over maximal adjacent real
  text bytes, atoms are unbreakable with breaks before/after. No U+FFFC or
  sentinel characters. Results are line records plus per-segment fragments;
  existing `break_lines` stays the single-run wrapper path.
- **Fragments are the solved inline geometry:** `Frame_Tree.inline_frags`
  stores text and nested-group fragments; atomic boxes have no record and keep
  their exact `Node.rect`. `Node.rect` on fragmented nodes is the bounding
  box; paint, hit, selection, focus and semantics use fragments.
  `inline_rects` exposes fragment rects for app-drawn focus/hover.
- **Interaction/selection:** hit tests, `hit_claimant`, `press_shadowed`,
  `signal` release containment, `area_point`, `text_hit`,
  `text_span_hit`/`text_span_rects` are fragment-aware. Wrapped links are
  ordinary keyed nodes with `clickable`, `focusable`, `sem.role = .Link`;
  no overlay boxes. Selection/find excludes text inside atomic inline boxes and
  joins adjacent inline runs in the same outermost inline container with an
  empty separator (explicit `text_sep` wins; block boundaries keep
  `LINE_SEP`).
- **Underline and semantics:** `underline: bool` on `Options`, `Text_Style`,
  `Span_Style` and `Text_Span` is general additive decoration (1 px at
  `baseline + 0.5 * resolved face descent`), never automatic link styling;
  `Text_Style` remains 16 B. `Sem_Role.Link` maps to AT-SPI role 88 with
  Press action/focusable state; `Sem_Entry.rect` stays the bounding box and
  `sem_rects` returns fragment rects. `Rich_Text` is content-only;
  `rich_text_view`, `Rich_Link_Box`, `Rich_Piece.link` and
  `rich_text_add_link` are removed. Demo: `odin/examples/inline_flow`;
  workbench typography uses inline flow.

## 2026-12 — Inline vertical alignment and max_lines/ellipsize

- **Compose-style vertical alignment:** added `Inline_Align` as
  `Text_Center` (zero/default), `Baseline`, `Text_Top`, `Text_Bottom`,
  `Line_Top`, `Line_Center`, `Line_Bottom`, stored in 3 spare bits of
  `Decl.header` (bits 21..23). Atomic inline items honor it; text runs stay
  on the shared baseline. Text-relative/Baseline items establish the content
  box from `A_text`/`D_text`; line-relative items can grow the final line box
  and center the content box in the extra space.
- **Inline max_lines/ellipsize:** inline containers store `max_lines` and
  `ellipsize` in `Container_Params`. The breaker honors the line cap; when
  truncating with ellipsize, trailing clusters/atoms on the last kept line are
  trimmed to reserve room for `…` styled from the last kept text run (none for
  atom-only content). Ellipses ride `Frame_Tree.inline_ellipses` and are not
  selectable/copyable.
- **Hidden overflow:** added resolved `Node_Flag.Hidden` (no Options field)
  for nodes/subtrees omitted by truncation. Walk, hit/claimant/press, Tab,
  semantics, selection and find skip hidden nodes; partially truncated inline
  text runs clamp selection/copy/find to visible fragment bytes. Block label
  truncation behavior is unchanged.

## 2026-12 — Ellipsized text remains copyable and findable

- **Visual truncation hides paint/interaction, not content:** `Node_Flag.Hidden`
  still removes overflow from walk, hit/claimant/press, Tab/focus and
  semantics, and drag selection still resolves only visible fragments. But
  `select_all`/area copy and `find_in_area` now read the full text of every
  text run in the area, including inline text clipped by ellipsis or
  `max_lines` and fully hidden overflow text runs; block labels with ellipsis
  behave the same. Text inside atomic box/chip subtrees remains excluded from
  selection/find.

- **Drag-to-ellipsis:** pointer positions at/after an inline ellipsis on the
  truncated last line map through `area_truncated_end_point` to the end of the
  last selectable text run in that inline container (including hidden
  overflow). Forward and reverse drags onto the ellipsis therefore copy the
  full truncated text; ordinary drags still resolve only visible fragments.

## 2026-12 — Text input style fields and unhinted mask glyphs

- **Text input styling:** `Text_Input_Opts` adds `border_hover`,
  `caret_color`, `sel_text_color` and `mask_glyph`. Hover applies only while
  unfocused; zero colors fall back to the existing colors (border, text,
  keep-text) and a zero glyph falls back to U+2022. Selected glyph tint
  reuses the internal label's selection range. `widgets.text_input_opts_themed`
  supplies the theme roles.
- **Mask glyphs are unhinted:** password display glyphs shape and rasterize
  with hinting off, so each rune maps to one unhinted display glyph and the
  caret/selection/follow arithmetic uses the same geometry. Mask byte offsets
  scale by the glyph's UTF-8 byte length, so multi-byte custom glyphs keep
  click, caret and selection mapping exact.

## 2026-12 — Text input clip inset

- **Text input clip inset:** `Text_Input_Opts.clip_inset: Maybe(Px)` sets the
  horizontal text-clip inset per side in physical px; nil = 10 logical px and
  an explicit `Px(0)` disables the inset. `text_input` adds the inset to the
  field's horizontal padding and puts its text, selection and caret children
  in an anonymous plain-rect `.Local` clipped window, so scroll-follow width,
  click mapping, IME caret geometry and label placement all use the inset.
  `Theme.shapes.input_clip_inset` holds the logical-px token (default 10);
  `widgets.text_input_opts_themed(ctx, theme)` scales it with `ui.dp`.

## 2026-12 — Combo filter helper, callback and info report

- **Public combo filtering:** `widgets.filter_options(query, options,
  match_color, allocator)` returns a `Combo_Filter_Result` (`hits` ordered best
  first plus the `spans` backing they index) with the same ranking the widget
  uses; `combo_hit_spans` resolves a hit's label spans and
  `combo_filter_result_destroy` frees a heap-allocated result.
  `Combo_Hit.score` records the ranking score.
- **Optional filter callback:** `Combo_Opts.filter_proc` / `filter_user` override
  local filtering when set (`Combo_Filter.Local`); the callback receives the raw
  query, options, style match color and frame-scoped allocator, and returns a
  `Combo_Filter_Result` whose hit indices must address `options`.
  `Combo_Filter.None` keeps passing the app's list through unchanged.
- **Combo report fields:** `Combo_Info` adds the field node `key`, current-tree
  `idx`, and `focus_gained` / `focus_lost` edges alongside the existing
  changed/choice/search_due/search_query/open fields.

## 2026-12 — Declarative drag-and-drop helpers and URI lists

- **Drop targets:** `Options.drop_target` sets `Node_Flag.Drop_Target`.
  `drop_target_at(ctx, x, y)` queries the last solved tree (previous during
  build) for the topmost flagged target under a window-local physical point:
  highest `(z, level)`, then smallest area, skipping disabled/inert/hidden
  nodes and respecting clips/path silhouettes. `Context.drop_hover` holds the
  accepted target key; `Signal.drop_hover` reports `ctx.drop_hover == key`.
  The shell sets `drop_hover` to the looked-up target when the app's drag
  answer is `.Take` and clears it on `.Reject`, leave and drop.
- **Drag sources:** `drag_source(ctx, key, sig, token)` consumes a left-button
  drag past slop from selection areas, clears the grab/claimant so no click or
  release fires, and records `token`; `take_drag_start(ctx)` returns it once.
  An untaken token expires at the next `begin_frame`. `Options.drop_target`
  is stripped on inline text runs like other box-only interaction options.
- **URI helpers (`chiib:ui`):** `uri_list_paths(payload, allocator)` decodes
  local `file://`/`file://localhost` lines from a `text/uri-list` payload
  (CR stripped, comments/non-file/remote hosts skipped, percent escapes
  decoded with invalid escapes literal, Windows drive slash normalized under
  `ODIN_OS == .Windows`); `uri_list_paths_destroy` frees its paths.
  `path_to_uri` percent-encodes Unix paths and delegates to
  `windows_path_to_uri` on Windows. Workbench now declares its drop zone with
  `drop_target`, reads `Signal.drop_hover`, and pulls its drag-out chip via
  `drag_source`/`take_drag_start`.

## 2026-12 — Widget style/theme scopes, text widgets, and widget text surfaces

See `odin/docs/design/widget-style-scopes.md` for the full reference.

- **Widget-only scopes:** style scopes apply only to shipped widgets and
  third-party widgets that query them; raw `ui.box`/`ui.label` never consult
  them, and core ambient font/size/color inheritance is unchanged. Resolution
  is explicit widget style/params > nearest property scope > nearest theme
  scope > `theme_dark()`.
- **Frame-local, per-context storage:** `ui.Context` gained opaque
  `Context_Extension_Slot` entries (`CONTEXT_EXTENSION_SLOTS`, reset at
  `begin_frame`) with public `ui.context_ext_get/set`. Widgets store scope
  stacks there using frame-arena nodes; there is no TLS, global state, or
  `ui` → `widgets` dependency. Property and theme stacks are separate so a
  property override beats a theme scope regardless of nesting order.
- **Scopes and query helpers:** `widgets.theme_scope(ctx, &theme)` borrows
  the theme for lexical scope; `style_scope(ctx, Style_Overrides)` and the
  single-property scope wrappers cover text font/size/color/weight/slant/
  letter-spacing/line-height/hinting, selection colors, background, border,
  border width, radius, and caret color. Public `current_theme(ctx)` /
  `theme_default()` return `Theme` by value (logical lengths) and
  `style_scope_*` getters return the nearest `(value, found)` property
  override. `*_style_themed(ctx, theme)` constructors stay pure explicit
  theme; `*_style_default(ctx)` resolves active scopes/theme, and zero-value
  widget styles resolve through `*_style_default(ctx)`.
- **Semantic text widgets:** `widgets.text_title/text_body/text_small/
  text_caption/text_field` plus role-taking `widgets.text` (`Text_Role`) wrap
  `ui.label` with theme-role sizes/fonts/colors and explicit `Text_Opts`
  overrides. Caption uses `on_surface_dim`; the other roles use
  `on_surface`. Layout/selection/spans/ellipsis/semantics pass through to
  `ui.label`.
- **`text_input` and `editor` moved to `chiib:widgets`:** `text_input` splits
  behavior (`Text_Input_Opts`) from look (`Text_Input_Style`) and participates
  in generic scopes/theme through `text_input_style_default`; its existing
  `Options` fields remain explicit overrides. `editor` uses `Editor_Style`
  (including `font_size`), a dedicated `editor_style_scope` stack and
  `editor_style_default/themed/get`, and deliberately ignores generic widget
  scopes. Legacy `Options.font`/`Options.font_size` remain explicit overrides.
  `ui` no longer exports either widget; clipboard helpers and
  `allocator_can_free` live in `ui/types.odin`. Examples, software tests, and
  combo/palette styles were migrated accordingly.

## 2026-12 — Pinned shader compiler toolchain outside git

- **Reproducible SPIR-V:** `odin/scripts/fetch-glslc.sh` downloads the pinned
  Ubuntu 24.04 `shaderc 2023.8-1build1` packages (`glslc` and
  `libshaderc1`; glslang 14.0.0-2, spirv-tools 2023.6~rc1-2), verifies their
  SHA-256 sums, and extracts them into the gitignored `odin/.tools/` cache.
  `odin/scripts/compile-vulkan-shaders.sh` invokes that wrapper by default;
  `GLSLC=...` overrides it for a compatible external compiler. All committed
  `.spv` artifacts were regenerated with the pinned compiler so byte
  comparison is stable across hosts. `odin/.tools/` is ignored in `.gitignore`.

## 2026-12 — Cached rendering: CmdList hash skip, spatial hash grid, and partial present

- **Shared `render.Dirty_Grid`:** 64-bit spatial cell hashing (64×64 px cells,
  max 4 merged disjoint dirty rects, >55% dirty fallback to full redraw) lives
  in `chiib:render` and feeds both `backends/vulkan` and `backends/software`.
  Enabled by default with debug toggles (`hash_skip_disabled`,
  `partial_redraw_disabled`) and `frames_skipped`/`frames_partial`/`frames_full`
  counters.
- **Vulkan persistent scene + swapchain `buffer_age`:** `target.scene` is
  already persistent per window, so partial scene updates clear only dirty
  `renderArea` rects via `scene_pass_partial_clear` (`initialLayout =
  .SHADER_READ_ONLY_OPTIMAL`, `loadOp = .CLEAR`). Swapchain compositing tracks
  per-image `swap_last_seq` (`buffer_age`), unions dirty rects since that
  image's last present, and composites only those `renderArea` rects via
  `comp_pass_partial` (`initialLayout = .PRESENT_SRC_KHR`, `loadOp =
  .DONT_CARE`) so TBDR GPUs avoid loading untouched tiles from DDR.
- **`VK_KHR_incremental_present`:** auto-enabled when advertised by the device
  with `pre_rotate_rect` transforming dirty rects through `target.pre_transform`
  for `VkPresentRegionsKHR`. Live Android device / SurfaceFlinger validation
  and TBDR power profiling are tracked in a separate follow-up plan
  (`odin/docs/design/plan-android-partial-present.md`).

## 2026-12 — Shell backend selection and Wayland `wl_shm` software presenter

- **`Shell_Config` & `Backend_Preference`:** `shell_init_with_config` takes
  `Shell_Config{backend = Backend_Preference, vk_config = Device_Config}` with
  `.Auto` as the zero-value default (try Vulkan first; fall back to
  `backends/software` on `.No_Instance` / `.No_Device`). Explicit `.Vulkan`
  fails without fallback; `.Software` skips Vulkan initialization entirely.
  `shell_active_backend(s)` exposes `.Vulkan` / `.Software`.
- **No implicit `getenv` in `odin/shell`:** backend selection is explicit via
  `Shell_Config`; `shell.backend_from_args(args)` parses
  `--backend=auto|vulkan|software` for examples and CLI apps.
- **Wayland `wl_shm` presenter:** per-window double-buffered `wl_shm` pools
  with `wl_buffer.release` tracking, per-window `software.Backend` (`Dirty_Grid`
  + `Pixmap`), partial BGRA8 conversion via `dirty_grid_union_since`,
  `wl_surface_damage_buffer` per dirty rect, and zero commits on `.Skip`.
  `shell_texture_*` routes texture registration/streaming to either Vulkan or
  the shell's software texture table so `svg_cache` and image/video examples
  work on both backends.

## 2026-12 — Motion scale (`motion_scale`), OS reduced-motion, and software default

- **`ui.Context.motion_scale: f32`:** duration multiplier (`effective_half_life =
  half_life_ms * motion_scale`, initialized to `1.0` in `ui.init`), matching
  Android's `ANIMATOR_DURATION_SCALE`. Values `<= 0` snap `anim`/`anim_from`
  and `scroll_step_motion` immediately to `target` with zero `wake_next_frame`;
  text caret blinking is unaffected.
- **`Shell_Config.motion_scale: Maybe(f32)`:** zero value (`nil`) is Auto:
  resolves to `0.0` on `.Software` backend (zero intermediate CPU animation
  frames by default) and to the OS motion scale on `.Vulkan`. Any non-nil value
  (`0`, `1`, `0.5`, `2.0`, ...) overrides both backend and OS defaults;
  `shell_set_motion_scale` updates it at runtime.
- **OS integration:** Linux queries the official XDG Desktop Portal key
  `("org.freedesktop.appearance", "reduced-motion")` over the existing
  `org.freedesktop.portal.Settings` D-Bus client (no legacy GNOME-specific
  fallback); Android reads `Settings.Global.ANIMATOR_DURATION_SCALE` in
  `onCreate`/`onResume` and forwards it over JNI.

## 2026-12 — Vulkan power & DDR bandwidth optimization (Slice 1)

- **Merged clear + draw scene pass:** draw directly inside `scene_pass_clear`
  (`.Full`) and `scene_pass_partial_clear` (`.Partial`) instead of running an
  empty clear pass followed by a `LOAD` pass, avoiding an extra full-scene
  `RGBA16F` DDR write+read round-trip on TBDR GPUs. `scene_pass` (`LOAD`) is
  only entered when resuming after a `Backdrop_Blur`, backdrop-reading custom
  shader, or layer switch.
- **Configurable `Present_Mode_Preference` + Wayland `wl_surface.frame` pacing:**
  `Device_Config.present_mode` defaults to `.Fifo` on all platforms (Android
  and desktop) for optimal power and frame pacing; `.Mailbox` is opt-in (with
  `.FIFO` fallback). On Wayland, `.Fifo` and Software (`wl_shm`) windows gate
  presentation with per-window `wl_surface.frame` (`wl_callback.done`),
  canceling uncommitted callbacks on `.Skipped`/`.Out_Of_Date` and bypassing
  on resize/un-suspend so occluded windows never block `AcquireNextImageKHR`
  or stall sibling windows.
- **Lazy `snapshot` / `blur_tmp` scratch:** full-resolution `RGBA16F` backdrop
  scratch images are allocated lazily only when a frame actually uses
  `Backdrop_Blur` or a `reads_backdrop` custom shader, and are released in
  `backend_trim_caches` (`onTrimMemory`).

## 2026-12 — Android LTPO / Variable Refresh Rate (`Surface.setFrameRate`, Slice 2)

- **`Frame_Rate_Hint` & `shell_set_frame_rate_hint`:** cross-platform shell API
  (`{hz: f32, fixed_source: bool}`, no-op on Wayland). `hz == 0` is Auto:
  votes `0 Hz` (no preference) when idle or waiting on slow timers like 500 ms
  caret blink so LTPO panels drop to minimum refresh rate, and votes the active
  display refresh rate during continuous animations/flings (`timeout_ms == 0`).
  `hz > 0` votes an exact cadence (e.g. `fixed_source = true` for video).
- **Java `Surface.setFrameRate` bridge:** `ChiibActivity.setFrameRate` /
  `ChiibView.applyFrameRate` uses `CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS` on
  Android 12+ (API 31+), the 2-arg overload on Android 11 (API 30), deduplicates
  unchanged votes, reapplies on `surfaceCreated`, and clears to `0f` on
  `onPause`.

## 2026-12 — SDR 4 B/px scene format (`R8G8B8A8_SRGB`, Slice 3)

- **`Device_Config.scene_format: Scene_Format`:** `.Auto` (zero-value default)
  selects `VK_FORMAT_R8G8B8A8_SRGB` (4 B/px) for windowed targets (`for_surface
  == true`), halving VRAM and DDR bandwidth for `target.scene`, `layers`,
  `snapshot`, and `blur_tmp` while preserving linear blending via hardware sRGB
  ROP/sampling with zero shader changes. Headless targets (`for_surface ==
  false`) keep `R16G16B16A16_SFLOAT` (8 B/px), and apps needing HDR / wide
  gamut opt in via `Scene_Format.Rgba16_Float`.


## 2026-12 — Pin shader toolchain to LunarG Vulkan SDK tarball

- **LunarG Vulkan SDK `1.4.370.0` (`shaderc v2026.5-rc1`, `spirv-tools v2026.5`):**
  `scripts/fetch-glslc.sh` now downloads the official Linux x86_64 Vulkan SDK
  tarball (`sdk.lunarg.com`), verifies its SHA-256, extracts only `bin/glslc`
  and `bin/spirv-val` into `.tools/vulkansdk-1.4.370.0-linux-x86_64/bin/`, and
  removes the downloaded archive once extracted. Both binaries are self-contained
  (standard `libc`/`libstdc++` only, no Ubuntu archive dependency or
  `LD_LIBRARY_PATH` wrapper). `scripts/compile-vulkan-shaders.sh` automatically
  runs the sibling `spirv-val` against every compiled `.spv`, and all committed
  `.spv` artifacts were regenerated with this toolchain.

- **Bindless texture descriptor layout cap (`MAX_TEX_DESCRIPTORS = 65536`):**
  `tex_array_limit_for_device` now clamps the bindless sampled-image array
  ceiling to `65536` (superseding the uncapped device-limit ceiling). Desktop
  drivers such as Intel ANV advertise `201,326,592` sampled-image descriptors,
  and passing that raw value into `VkDescriptorSetLayoutBinding.descriptorCount`
  triggers multi-GB allocation / OOM during uncached pipeline compilation.
  Variable-count devices still start at `tex_capacity = 2` and grow
  geometrically on demand up to `min(device_limit - 1, 65536)`.


## 2026-12 — Composed interface scale (`ui_scale`) on `Shell_Config` / `Shell`

- **`Shell_Config.ui_scale` & `shell_set_ui_scale`:** user interface zoom
  multiplier (zero / `<= 0` = `1.0`, clamped to `[0.25, 4.0]`), composed on top
  of the OS/compositor DPI scale inside `step_frame` (`effective_scale =
  os_scale * ui_scale`). Physical framebuffer dimensions, pointer logical→physical
  scaling, IME cursor rectangles, and subsurface positions continue to use the
  raw OS DPI scale so only UI density (`ui.Context.scale`) scales.
  `Shell_Config.vk_config` remains the single source of truth for
  `present_mode` (`.Fifo` default) and `scene_format` (`.Auto` = 4 B/px SDR).


## 2026-12 — Window_Spec, per-window setters, CSD primitives, and optional titlebar widget (Slice B)

- **`platform/wayland` & `shell` (pure primitives, no chrome):**
  - `Window_Spec` + `shell_open_window_spec` (`title`, `app_id`, `w`/`h`,
    `min_w`/`min_h`, `max_w`/`max_h`, `decorations`, `backdrop`, initial icon,
    transient `parent`). `Decoration_Mode.Client` skips `libdecor` creation
    entirely.
  - Per-window setters by `Window_Key`: `shell_window_set_{title,min_size,max_size,minimized,maximized,fullscreen,decorations,icon}`.
  - CSD interactive ops: `shell_window_start_move`, `shell_window_start_resize`,
    `shell_window_show_menu`, `shell_window_state` (reporting `active`,
    `maximized`, `fullscreen`, `resizing`, `tiled`, `decorations`, and
    `wm_capabilities` from `xdg_toplevel.wm_capabilities`), and
    `shell_window_csd_resize_border` (8-way edge/corner hit-test + resize
    cursors + resize initiation in `shell`, no-op on server-decorated,
    maximized, or fullscreen windows).
- **`widgets` (optional themeable titlebar):** `Theme.titlebar`
  (`Titlebar_Defaults`: height, left/right `button_side`, `buttons` bit_set)
  plus `widgets.titlebar` and `widgets.titlebar_begin`/`titlebar_end` returning
  `Titlebar_Result` (`.Drag_Move`, `.Minimize`, `.Toggle_Maximize`, `.Close`,
  `.Show_Menu`) without importing `shell`.


## 2026-12 — Close-to-tray, `shell_quit`, `Shell_Handle` control, and tray polish (Slice C)

- **Close-to-tray & quit:** `Shell_Config.keep_alive_without_windows` (default
  `false`, runtime toggle `shell_set_keep_alive_without_windows`) keeps
  `shell_run_multi` alive pumping D-Bus and cross-thread wakeups after the
  last window closes until `shell_quit(s)` or `handle_quit(h)` is called.
- **Unified `Shell_Handle`:** extended with lock-free `handle_quit`,
  `handle_tray_active`, and `handle_window_count` (no separate `Shell_Ctl`
  type).
- **Tray completeness (`platform/wayland/tray.odin`):** `Tray_Wish` gains
  stable SNI `id` (defaults to `"chiib"` when empty), `tooltip` (SNI `ToolTip`
  + `NewToolTip`), and `visibility: Tray_Visibility` (`.Active`/`.Passive`/
  `.Attention` + `NewStatus`), plus `shell_clear_tray`, `tray_wish_validate`
  (rejecting duplicate non-zero IDs or non-separator `id <= 0` with
  `Tray_Status.Invalid`), and `App_Event_Kind.Tray_Menu_Requested` fired on
  `com.canonical.dbusmenu.AboutToShow`.


## 2026-12 — In-app `ui.chord_parse` and DnD event completeness (Slice E)

- **In-app chord parsing (`ui/chord.odin`):** `ui.chord_parse(text, exact_mods)`
  and `ui.chord_valid(spec)` parse human-readable shortcut strings
  (`"Ctrl+Shift+K"`, `"Alt+F4"`, `"Ctrl++"`) into validated `ui.Chord_Spec`
  values with zero heap allocations. (Global shortcuts / XDG portal trigger
  formatting deferred per user decision.)
- **DnD event completeness:** `pl.dnd_offered_mimes` fills a caller-owned
  stack buffer with the active offer's supported MIME types in preference order;
  `shell.App_Event` now exposes `mimes` (on `Drag_Enter`/`Drag_Motion`),
  `mime` (negotiated MIME on `Drag_Drop`/`Drag_Drop_Failed`), `drop_target`
  (hit-tested `ui.drop_target_at` key), and a distinct
  `App_Event_Kind.Drag_Drop_Failed` when the drop payload pipe read fails
  instead of silently emitting an empty `Drag_Drop`.


## 2026-12 — JS bindings & mobile OTA updates recorded as future Slice 12 (instead of WASM)

- **Decision:** Keep native `.so`/`.dylib` hot reload (Slice 11) for desktop
  and iOS Simulator Odin iteration, and record **Slice 12 (`chiib:js` +
  `chiib:ota`)** in `docs/design/plan-slice-12-js-ota.md` as the future path
  for Expo-Updates-style mobile OTA updates and on-device hot reload on stock
  Android (API 29+ SELinux W^X) and real iOS devices (codesigning + W^X).
- **Engine choice:** `JavaScriptCore.framework` on iOS (explicitly within
  Apple App Store Guideline 3.3.2 for interpreted JS OTA) and embedded QuickJS
  (or optional Hermes later) on Android and Linux desktop. WASM is excluded
  from the OTA/mobile-reload plan due to 32-bit linear-memory marshaling cost,
  iOS interpreter overhead, and App Review ambiguity compared to JS.
- **Architecture:** Immediate-mode bindings over the stable `ui`/`widgets`/
  `charts` surface (no retained JS view tree or reconciler), hybrid native+JS
  screens supported, Ed25519-signed two-slot atomic OTA bundles with
  first-frame crash rollback and ABI version gating. Deferred until the core
  widget/chart API settles.


## 2026-12 — Merge `charts` into `widgets`, reusable diagnostics panel, and Slice 11 desktop hot reload (`chiib:hot`, `chiib-hot`, `chiib-ctl`)

- **Charts merged into `widgets`:** Moved `charts/*.odin` (~1.5k LOC) into
  `widgets/chart_*.odin` so `chiib:widgets` is a single batteries-included UI
  package and `widgets.diagnostics_panel` / `widgets.diagnostics_begin` can
  render built-in frame-time `sparkline` charts and `log_view` without
  circular imports.
- **Desktop hot reload (`hot/`, `tools/chiib-hot/`, `tools/chiib-ctl/`):**
  - Host built at `-o:speed` owns `shell.Shell`, swapchains, GPU device, and
    `host_allocator`; app `.so` builds at `-o:minimal` by default
    (`-build-mode:dll -define:CHIIB_HOT=true`), overridable via `-- <flags>`.
  - ABI compatibility guarded by `hot.HOT_ABI_VERSION` + `size_of(ui.Context)`
    instead of hashing `ui.Context` RTTI; `hot.migrate_value` uses structural
    `^runtime.Type_Info` for field-by-name migration of `hot.keep` app globals
    (resetting `proc`/`^T` pointers to `nil`).
  - `hot.fail(msg)` is cooperative and returning (does not override Odin's
    diverging `context.assertion_failure_proc`), triggering rollback to
    `previous-good` and displaying the error in `widgets.diagnostics_panel` via
    `shell_tick_multi`'s `on_overlay` hook.
  - IPC follows Blick Editor's pattern: `127.0.0.1:0` ephemeral loopback TCP +
    per-session random hex token written to `<runtime_dir>/chiib-hot-<pid>.json`
    (`0600`), framed by a 16-byte little-endian header (`CHOT` magic + version
    + `body_len`) + UTF-8 JSON body; wakes the main Wayland loop via
    `shell.handle_request_frame` (0% idle CPU).



## 2026-12 — Language-binding string & buffer strategy (UTF-8 core, boundary seam)

- **UTF-8 only inside core packages:** `chiib:ui`, `chiib:text`, and
  `chiib:widgets` remain strictly UTF-8 (no dual UTF-8/UTF-16 shaping, UAX#14,
  or cache paths). `ui.label` stays copy-by-default into `tree.text_bytes`
  (removing stack-buffer dangling pointers) with `ui.label_ref` as explicit
  zero-copy opt-in.
- **Binding boundary contract (Slice 12 and other UTF-16 host languages):**
  - Host `string` values transcode UTF-16 → UTF-8 directly into `tree.text_bytes`
    in a single pass with zero heap allocations (or copy directly for 1-byte
    QuickJS strings); unpaired surrogates become `U+FFFD`.
  - UTF-8 byte buffers (`Uint8Array` / `ByteBuffer` / `ReadOnlySpan<byte>`, with
    optional `(offset, len)` sub-slice) pass directly with zero transcoding —
    making a separate read-only `Text_Handle` unnecessary.
  - Large editable/streaming text uses `buffer.Document` exposed as a thin host
    class (`chiib.Document`) backed by a generational pool handle with explicit
    `.dispose()`, GC finalizer fallback, and bulk teardown on reload.
  - UTF-8 byte offset ↔ UTF-16 code-unit offset helpers live at the binding
    boundary for cursor/selection indices and `Rich_Text` span ranges.

## 2026-12 — Slice 12 JS/TS state-preserving hot reload (`hot.keep` + `TypeDesc` + `hot.keepResource`)

- **Fresh-context reload with automatic state migration:** JS dev reloads boot
  the new bundle in a fresh `Js_Runtime` context (no leaked closures/prototypes,
  exact rollback to the previous context if `init` or frame 1 throws) while
  preserving `ui.Context` natively and migrating registered app state via
  `hot.keep<T extends object>(name, defaults, typeDesc?)`.
- **Optional compile-time TypeScript `TypeDesc`:** A dev bundler transform using
  the TS type checker may inject a compact `TypeDesc` 3rd argument so empty
  arrays, initially `null`/`undefined` fields, and literal unions migrate with
  full RTTI fidelity; pure JS or zero-plugin TS omits `typeDesc` and falls back
  to `defaults`-guided runtime shape migration.
- **Host-owned resources (`hot.keepResource`):** Non-serializable native handles
  (sockets, WebSockets, `chiib.Document`, textures) survive JS context swaps by
  key on the Odin host, detaching old JS callbacks before teardown and re-binding
  fresh wrappers in the new context (`chiib-ctl reload --reset` clears both
  state and kept resources).

## 2026-12 — Dev diagnostics, freeze-inspect & compressed frame capture (`docs/design/plan-diagnostics-inspector.md`)

- **Zero-release-cost instrumentation (`CHIIB_INSPECT`):** `ui.Node` remains
  32 bytes (`#align(8)`). Debug metadata lives in a sparse `Frame_Tree.debug_nodes`
  side-table populated only when `CHIIB_INSPECT=true` and `inspect_enabled=true`.
  Naming APIs are explicit about lifetime (`ui.debug_name_static` vs
  `ui.debug_name_copy`), supplemented by automatic `#caller_location` in widgets.
- **Freeze + overlay hover-inspect:** Inspector UI and box-model highlights run
  in a separate overlay `ui.Context` in memory (`CmdList` drawn on top in the
  same render pass) so frozen app `Frame_Tree` / `CmdList` / `focus_id` /
  `hover_id` are never mutated or polluted while inspecting.
- **Structured logs for network & console:** Extend `widgets.Log_Line` with
  optional `level`, `tag`, and expandable `detail` payloads rather than building
  a separate HTTP-only inspector panel.
- **Configurable compressed Frame Capture (no stateful I/O replay):** Prefer a
  configurable LZ4-compressed ring buffer of `Frame_Tree` (pointer-free subset)
  + `CmdList` + timings + wake reason + per-frame `ui.Event`s + optional
  read-only `hot.keep` state dump (bounded by `max_bytes`, default 32 MB, and
  `window_ms`, default 30s) over stateful input-event/I/O replay — giving
  hundreds to thousands of scrubbable frames with zero app-state restoration,
  raw-pointer, or external-I/O hazards.

## 2026-12 — Vector pipeline: migrate SVG from resvg to ThorVG and add Lottie (JSON + `.lottie`)

- **Unified ThorVG v1.1.4 static C-ABI shim (`images/vector_shim`):** Replaces
  the Rust `resvg` shim (`images/svg_shim`, eliminating the Cargo/Rust build
  dependency) with a single static archive (`libchiib_vector.a`, built by
  `scripts/build-vector-shim.sh` via Meson/Ninja with CPU/AVX2 SIMD engine,
  `threads=false`, loaders `svg,lottie,png,jpg,webp`) behind `images/vector_ffi.odin`.
- **Format scope:** SVG (plus gzipped SVGZ decompressed in Odin via
  `core:compress/deflate`) and animated Lottie in **JSON** and **dotLottie
  (`.lottie` ZIP)** formats only (no `.tvg` or `.tgs`). dotLottie ZIP
  extraction and `manifest.json` animation selection live in pure Odin
  (`images/lottie.odin`).
- **Zero-steady-state-alloc Lottie playback (`shell.Lottie_Player` /
  `shell.shell_lottie`):** Rasterizes frames into a caller-owned RGBA8 buffer
  (`images.lottie_rasterize_into`), converts in-place to linear RGBA16F
  (`images.convert_rgba8_srgb_premul_to_linear_into`), and uploads through
  existing `shell_texture_create_streaming` / `shell_texture_update_linear`.
  Skips rasterization/upload when paused or frame is unchanged; schedules
  `ui.wake_next_frame` only while playing.

## 2026-12 — Library ergonomics: node-local `Draw_Proc` bounds, semantic `ui.Layer`, wall-clock deadlines, and `vlist` frame-1 width

- **`Draw_Proc` receives node-local `bounds` (`{0, 0, w, h}`):** All `ui.dl_*`
  primitives add `dl.rect.x, dl.rect.y` internally, so passing screen-space
  `rect` to `Draw_Proc` caused silent double-offset bugs whenever callers
  passed `rect` straight to `ui.dl_rect`. `emit_custom_draw` now passes
  `Rect{0, 0, rect.w, rect.h}`; callers that need screen-space target
  coordinates (e.g. `Clip_Path` or mouse delta conversion) read `dl.rect`.
- **Semantic `ui.Layer` enum packed into 8-bit `z`:** Replaces scattered magic
  `u8` Z constants (`200`, `215`, `220`, `245`) with `ui.Layer`
  (`.Base`, `.Raised`, `.Popover`, `.Modal`, `.Toast`, `.Inspector`,
  `.Tooltip`, `.System`) and `ui.layer_z(layer, sub_z)` (`(u8(layer) << 5) |
  (sub_z & 31)`), giving 32 sub-levels per tier with zero memory cost and
  ensuring tooltips always float above popovers, modals, and the inspector.
  `Options.layer` composes with `Options.z` as sub-order when non-`.Base`.
- **Wall-clock deadline helper (`ui.deadline_reached`):** `ctx.dt_ms` stays
  zeroed after `> 250 ms` idle gaps (correct for animations), so wall-clock
  delays (tooltips, toasts, debounce) must compare `ctx.now_ms` against a
  stored start timestamp. `ui.deadline_reached(ctx, &since_ms, active, delay_ms)`
  encapsulates this pattern and automatically schedules `ui.wake`.
- **`Signal.pressed` and `key_press` defaults:** Added `Signal.pressed`
  (pointer held down on claimant) and defaulted `base: rune = 0, mods: u32 = 0`
  on `ui.key_press` and `ui.key_press_exact`.
- **`ui.vlist` frame-1 width:** `vlist_begin`'s shifted wrapper column uses
  `sizing_fill(1)` instead of `sizing_fit()` so fill-width rows resolve cleanly
  on frame 1 without a 1-frame settle pop.

## 2026-12 — `ui.dl_push_clip` uses node-local coordinates

- **`ui.dl_push_clip` translates `Clip_Rect`, `Clip_RRect`, and `Clip_Path`
  from node-local space to target space:** Every other `ui.dl_*` primitive
  already takes node-local coordinates and translates by `dl.rect.x, dl.rect.y`.
  Leaving `dl_push_clip` in target space caused silent clipping-to-empty bugs
  whenever a `Draw_Proc` clipped to a sub-region using its node-local `bounds`
  (notably `widgets.flame_graph`, `inspect.timeline`, `widgets.chart_sparkline`,
  and `widgets.chart_line_plot` when positioned away from `(0, 0)`).
  `dl_push_clip` now translates all `Clip_Shape` variants by `dl.rect` so the
  entire `ui.dl_*` API is uniformly node-local.

## 2026-12 — `chiib:http`, Inspector Extension API, `Log_Ring`, and `chiib:http/inspect`

- **`chiib:http` core package:** Idiomatic Odin HTTP/1.1 + RFC 6455 WebSocket
  client (`http.send`, `get`/`post`/`put`/`patch`/`del`, `get_json`/`post_json`,
  async `call_start`/`call_poll`, OkHttp-style `Interceptor_Proc` chain,
  raw/text/JSON/form/multipart bodies, 3-level customizable JSON
  `Marshal_Proc`/`Unmarshal_Proc` overrides, pluggable `Transport`, and a
  zero-cost `Observer_Proc` seam). Pure Odin TCP transport by default;
  isolated Linux OpenSSL TLS transport in `http/tls_openssl.odin` (disableable
  via `-define:CHIIB_HTTP_TLS=false`). Core `chiib:http` never imports
  `chiib:inspect`.
- **`inspect.Log_Ring` + `core:log` sink + `wdg.Log_Ref`:** `inspect.Controller`
  owns a thread-safe bounded `Log_Ring` with `inspect_log_push` and
  `inspect_logger` (`core:log.Logger` adapter with optional console
  passthrough). `wdg.Log_Line.ref: Log_Ref{ext_id, item_id}` lets log entries
  cross-link to extension items (`"Inspect →"` in `log_detail_pane`).
- **`inspect.Extension` API + `chiib-hot` seam:** External packages register
  custom tabs (`Extension_Tab` with optional custom `draw_icon` and badge),
  Settings popover sections (`draw_settings`), `on_log` observers, and
  UI-thread `on_frame` drain hooks. `hot.Host_Api` (bumped to
  `HOT_ABI_VERSION = 4`) exposes `inspector` and `default_logger`; `chiib-hot`
  routes default `core:log` into the inspector Logs tab and auto-unregisters
  DLL extensions via `owner_gen` before unloading slots.
- **`chiib:http/inspect`:** Separate bridge package attaching a browser-style
  Network tab (filterable list, status badges, inline timing waterfall,
  Headers/Payload/Response/Timing drawer, `Log_Ref` jump-from-Logs, and a
  Settings popover toggle for detail retention vs simple 1-line logs only).

### 2026-12-26 — `tools/chiib-icons`, Lucide `chiib:icons`, and standalone chrome widgets

- **Decision:** Add a standalone SVG-to-`ui.dl_*` compiler CLI (`tools/chiib-icons`) that flattens SVG primitives and paths (`M/L/H/V/C/S/Q/T/A/Z`) at codegen time into zero-allocation static Odin tables (`chiib:icons`, curated from ISC-licensed Lucide icons via `icons/lucide.txt`).
- **Decision:** Promote general-purpose inspector chrome patterns into `chiib:widgets` — `wdg.icon_button` (overloaded for glyph strings and vector `Icon_Draw_Proc`), `wdg.segmented_control`, `wdg.kv_row` + `wdg.settings_row_label`, and `Tree_Node_View.draw_content` on `wdg.tree` — and migrate `chiib:inspect` and `chiib:http/inspect` onto them.
- **Decision:** When `CHIIB_INSPECT && ctx.inspect_enabled`, `ui.make_box` records caller `file:line` for every declared box (named and unnamed) via `debug_nodes_upsert`, compiling out completely when `CHIIB_INSPECT=false`.

### 2026-12-26 — Remove permanent `chiib-hot` diagnostics overlay

- **Decision:** Removed `chiib-hot`'s permanent top-right `wdg.diagnostics_panel` overlay (`host_overlay_trampoline`, `--overlay=0|1`, `CHIIB_HOT_OVERLAY`, `chiib-ctl overlay`, and `hot.Overlay_Mode` / `hot.set_overlay`, bumping `hot.HOT_ABI_VERSION` to `5`). Diagnostics and reload errors are now surfaced through the on-demand F12 inspector (`chiib:inspect`, `chiib-ctl inspect`) and `core:log` output (`log.errorf` / `log.infof`), while `wdg.diagnostics_panel` remains available in `chiib:widgets` for apps that want one.

### 2026-12-26 — Structural auto-lifting `ui.Layer` (remove all hardcoded widget `*_Z` constants)

- **Decision:** Simplified `ui.Layer` to `{Base, Raised, Popover, Modal, Toast, Tooltip, Overlay}` (removing app/tool-specific `Inspector` and `System` tiers from `chiib:ui`), made `Options.z` on `.Base` **relative to `parent_z`** (`min(parent_z + z, 255)` so local overlays like `chart_legend` and `log_view`'s `"Follow ↓"` pill just use `z = 1` without bleeding into global tiers), and made `ui.make_box` automatically lift any elevated layer (`o.layer != .Base`) above its enclosing parent when `parent_z >= layer_z(o.layer, o.z)` (capping non-`Tooltip` layers below `.Tooltip`).
- **Outcome:** Eliminated all hardcoded bit-shifted `*_Z` constants (`TOOLTIP_Z`, `MENU_Z`, `COMBO_Z`, `PALETTE_Z`, `MODAL_Z_SCRIM/BODY`, `TOAST_Z`, `SASH_Z`, `DIAGNOSTICS_Z`, `INSPECTOR_Z_*`), raw magic `z = 60` / `z = 120` in `chart_common` / `log_view`, and the `popup_z_above_parent` workaround. Every popup/menu/modal/tooltip now just sets `layer = .Popover` / `.Modal` / `.Tooltip` and automatically stacks properly even when nested.

### 2026-12-26 — Core `ui` & `widgets` API ergonomics pass

- **Partial `*_Style` merging (`merge_style`):** Replaced 41 `if sty == {} { sty = *_style_default(...) }` footguns across `chiib:widgets` with zero-alloc recursive `merge_style(style, default)` (fast-paths `style == {}`), so partial overrides like `Modal_Style{card_w = ui.dp(ctx, 500)}` preserve all unspecified theme/scope defaults.
- **Zero-value ready opts & `wdg.text`:** Flipped `Text_Input_Opts.esc_unfocus` → `no_esc_unfocus` so `{placeholder = "..."}` works directly without `text_input_default()`; replaced `Maybe(...)` wrappers on zero-inherits fields in `wdg.Text_Opts` (`font`, `font_size`, `text_color`, `weight`, `line_height`, `selection_color`, `selection_text_color`) with plain values; added `wdg.text_input_state_destroy`.
- **Ergonomic scopes & shorthands:** Simplified `ui.scroll_scope` to return `bool` + added `Scroll_Opts.thumbs: bit_set[Scroll_Axis]`; added `ui.key_scope` / `ui.key_scope_i`, `ui.dp_pad`, `ui.dp_pad_xy`, `ui.pct`, `wdg.card_scope`, `wdg.toolbar_scope`; reordered `wdg.modal_scope(ctx, key, st, out = nil, style = {})` so callers don't pass dummy `{}` before `&outcome`.

### 2026-12-27 — Scripting runtime (`chiib:luau`) and language-agnostic plugin bridge (`chiib:plugin`)

- **Decision (Luau over JS/QuickJS-NG):** Selected **Luau** as chiib's primary embedded scripting runtime (`chiib:luau`, C++17 static archive + `extern "C"` shim, matching `images/vector_shim/`). Luau provides native on-device compilation of `--!strict` typed source, optional in-process static type-checking via a separate `chiib:luau/analysis` package (`Luau.Analysis` against `chiib.d.luau`, keeping `chiib:luau` lean without build flags), first-class sandboxing (`luaL_sandboxthread`, memory & interrupt budgets), native coroutines for non-blocking `http`/`timers`/`plugin` calls, and low mobile CPU/GC overhead.
- **Decision (Error boundary & caller-chosen policy):** Added `ui.scope_mark`/`ui.scope_unwind` and `wdg.style_scope_mark`/`wdg.style_scope_unwind` (plus explicit `style_push`/`pop`, `theme_push`/`pop`, `editor_style_push`/`pop`). `chiib:luau` always unwinds leaked scopes and returns a structured error; callers choose strict/crash, OTA rollback, or isolated subtree fallback.
- **Decision (Language-agnostic `chiib:plugin`):** Native platform capabilities (Android/Play SDKs, intents, share, haptics, storage, etc.) sit behind a Flutter-style `MethodChannel` / `EventChannel` registry in Odin using a small tagged `Value` codec and per-module `Policy` grants, so plugins work identically across Odin, Luau, and any future bindings (JS, C#, etc.) without emulating React Native's bridge.
- **Phase order:** Desktop `chiib:luau` + `chiib:plugin` prototype first (`docs/design/plan-mobile-js-remote-inspect.md`), followed by Remote Inspector (`tools/chiib-inspect`), then Mobile Widgets + Android power-usage comparison.


### 2026-12-27 — DX & Tooling Overhaul (`chiib:dev`, `chiib-ctl`, `chiib-inspect`, thin IDE extensions)

- **Decision (`chiib:dev` library as single source of truth):** Extracted all developer orchestration — target discovery (desktop + `adb devices -l`), unified session discovery (`chiib-hot` + `chiib-inspect`), app launching (desktop `chiib-hot` / `odin run` + Android APK build/install/launch/`adb forward`), Luau live-push (`script.reload`), editor jumping (`code --goto` / `zed` / `$EDITOR`), and environment health checks (`doctor`) — into a reusable Odin package `chiib:dev` (`dev/`). Both `tools/chiib-ctl` and `tools/chiib-inspect` call `chiib:dev` directly so CLI, native companion UI, and IDE integrations never diverge.
- **Decision (Zero-ceremony discovery + `script.reload`):** `chiib:inspect/remote` writes a mode-`0600` discovery JSON (`<runtime_dir>/chiib-inspect-<pid>.json`, mirroring `hot/ipc.odin`) on `server_start` (opt-out via `no_discovery`) and removes it on `server_stop`, and adds a first-class `script.reload` RPC method + `server_set_script_reloader` callback for instant Luau hot-push over desktop loopback or `adb forward`.
- **Decision (Ultra-thin IDE layer):** Editor integrations (`editors/vscode/` and `.zed/tasks.json`) stay ultra-thin wrappers around `chiib-ctl --json` and `chiib-inspect`, plus automatic `luau-lsp` wiring to `luau/chiib.d.luau`.
