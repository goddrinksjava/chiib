# Future Plan: Dev Diagnostics, Freeze-Inspect & Compressed Frame Capture (`CHIIB_INSPECT`)

> **Status:** Future design — not implemented yet.
> **Dependencies:** `chiib:ui` (`Frame_Tree`, `Node`, `Event`, `Profile_Span`, profile-span API, overlay pointer hit query), `chiib:render` (`CmdList`), `chiib:widgets` (`diagnostics_begin`/`end`, `log_view`, `log_filter_bar`, `log_detail_pane`, `tree`, `sparkline`, `flame_graph`), `chiib:shell` (`Frame_Hook`, `shell_push_event`, non-stalling thumbnail capture seam, frame-step overlay/freeze hooks), `chiib:images` (`Tex_Desc`, `Pix_Format`).
> **Trigger:** When app/widget debugging needs live or frozen box-model inspection, per-pass performance/allocation profiling, structured/network log filtering, or frame-history scrubbing.

---

## 1. Goals, Package Boundaries & Non-Negotiable Invariants

1. **Zero release overhead:** All instrumentation (debug names, caller locations, per-pass timers, profile spans, frame capture/thumbnails) compiles down to no-ops via `when #config(CHIIB_INSPECT, false)` (same pattern as `CHIIB_HOT`) when `-define:CHIIB_INSPECT=true` is not set. Even when compiled in, runtime toggles (`inspect_enabled`, `profile_enabled`, capture/thumbnail enabled) guard every write so inactive dev frames pay at most a predicted branch. New `Context`/`Frame_Tree`/`Shell` fields change sizes, so the owning phase bumps `hot.HOT_ABI_VERSION`, records a `CHIIB_INSPECT` capability flag in `hot.Host_Api` (surfacing host/DLL config mismatches rather than silently producing empty profiles/names), and rebuilds the `chiib-hot` host together with app DLLs. Instrumentation state fields stay in the structs unconditionally (fixed layout across host/app configs); only function bodies/writes compile out.
2. **`ui.Node` stays 32 bytes, `#align(8)`:** No debug fields enter `ui.Node`, `Decl`, or hot layout/paint streams. Debug metadata lives exclusively in sparse side-tables on `Frame_Tree` (`debug_nodes`, `profile_spans`) / `Context`.
3. **Clean package ownership (no circular imports):**
   - `chiib:ui` — `Frame_Tree.debug_nodes`, `ui.debug_name_static` / `ui.debug_name_copy` (targeting open container or explicit node index, incl. leaves) / `ui.debug_name_last_static` / `ui.debug_name_last_copy` / `ui.debug_node_name`, `ui.inspect_hit_pick` (pure read-only box-geometry query over `Frame_Tree`); `Frame_Tree.profile_spans` + `ui.profile_scope` / `ui.profile_span_begin` / `ui.profile_span_end` / `ui.profile_span_name` + automatic pass spans; overlay hit query (`ui.overlay_pointer_hit`). Zero changes to `ui/interaction.odin` event consumption/compaction.
   - `chiib:render` — `render.cmdlist_append(dst, src)` for compositing CmdLists with zero backend changes.
   - `chiib:widgets` — structured `Log_Line` + lean `Log_Filter_State` (cached/incremental filtering) + `log_filter_bar` + `log_detail_pane`, `diagnostics_begin`/`end` telemetry fields, widget `#caller_location` wiring, and `flame_graph` (profile graph widget; consumes `ui.Frame_Tree.profile_spans`). All new widget styles follow the existing plain-struct + `*_style_themed` / `*_style_default` pattern.
   - `chiib:inspect` (new package, imports `ui`, `render`, `widgets`, `shell`) — pure-Odin LZ4 block codec, strict-$O(1)$ circular `Frame_Capture` byte ring + separate circular thumbnail ring, freeze/overlay `inspect_ctx` controller, single tabbed inspector panel (Right/Bottom/Left positions, configurable hotkeys), box-model highlight painter, `node_tree` / `node_details` / `input_monitor` / `profile_panel` / `state_dump_pane` panels, `timeline_scrubber`, `capture_scrubber`, recorded-input overlay, and `raddbg`-inspired composable state visualization registry/walker (hierarchical `State_Node` stream, struct tags, declarative `type_omit`/`type_only`/`type_field_fmt`, procedural `State_View_Proc` with recursive fallback). `shell` never imports `inspect`; hosts/inspect pass proc pointers + state through the public shell seam so there is no import cycle.
   - `chiib:shell` — unified `shell_push_event` funnel (used by Wayland/Android hosts), public `Frame_Hook` registration (`shell_set_frame_hook`) with compositor-style separate overlay/freeze hooks, exclusive pointer/focus routing, idle-preserving overlay-only re-compositing, platform poll/cursor/IME/clipboard precedence, configurable hotkeys (`Shell_Hotkey`), `on_frame` observation, and a non-stalling pre-overlay keyframe thumbnail seam (`shell_thumb_request` / `shell_thumb_poll`); shell calls registered proc pointers and never imports `inspect`.
   - `chiib:images` — add `Pix_Format.Rgba32_Float` so software's native premultiplied scene-linear f32 pixmap can be downsampled zero-copy via `img.Tex_Desc`.
4. **Always-safe on every app:** Works reliably on *any* app regardless of raw pointers, open sockets, or custom GPU resources — never snapshots or rewinds app memory or external I/O. State snapshots are read-only hierarchical `State_Node` records; default walking never dereferences raw/unknown pointers.
5. **Pure Odin, zero C deps:** LZ4 block compression lives inside `inspect/lz4.odin` (target ~120 LOC pure Odin, no `foreign import`, no `liblz4`; exact size/cost validated in Phase D).

---

## 2. Debug Naming & Source Locations (`ui/inspect.odin`)

### 2.1 Sparse side-table on `Frame_Tree` (reallocation-safe)

`tree.text_bytes` is a `[dynamic]u8` that may reallocate when subsequent `ui.label` calls append to it. Therefore `Debug_Node_Info` **must never** store a raw `string` slice pointing into `tree.text_bytes` — it stores an offset + length (same pattern as `Text_Extra`):

```odin
Debug_Node_Info :: struct {
	node:        i32,
	static_name: string,                       // non-empty when set via debug_name_*static
	text_off:    i32,                          // byte offset into tree.text_bytes (-1 if static)
	text_len:    i32,                          // byte length into tree.text_bytes
	loc:         runtime.Source_Code_Location, // captured automatically when available
}
```

Note `static_name` and `loc` (`file_path: string`, `procedure: string`) hold string headers, so the table is valid in-process only; §5.1 encodes its strings into the capture blob's byte arena rather than copying these headers.

Stored as `debug_nodes: [dynamic]Debug_Node_Info` on `Frame_Tree` (cleared in `reset_tree`, which `begin_frame` calls; capacity retained; zero allocations in steady state; never allocated when `CHIIB_INSPECT` is false or `ctx.inspect_enabled` is false). `Context` gains `inspect_enabled: bool`; `destroy_context` must free `debug_nodes` alongside the other tree streams.

Resolve the display name on demand via:
```odin
debug_node_name :: proc(tree: ^Frame_Tree, info: Debug_Node_Info) -> string {
	if info.text_off >= 0 && info.text_len > 0 {
		return string(tree.text_bytes[info.text_off : info.text_off + info.text_len])
	}
	return info.static_name
}
```

### 2.2 Explicit lifetime naming API & edge-case rules

To prevent dangling stack/temp string slices (mirroring `ui.label` vs `ui.label_ref`), both lifetime modes are explicit:

```odin
// debug_name_static attaches a compile-time/static name to `node` (when >= 0)
// or the currently open container (when node < 0) with zero copies.
// No-op unless CHIIB_INSPECT is enabled, ctx.inspect_enabled is true, and the
// resolved node index is valid.
debug_name_static :: proc(ctx: ^Context, name: string, node: i32 = -1, loc := #caller_location)

// debug_name_copy copies `name` into tree.text_bytes (stored by offset/len)
// and attaches it to `node` (when >= 0) or the currently open container
// (when node < 0). Safe for fmt.tprintf or stack-allocated strings.
// No-op unless CHIIB_INSPECT is enabled, ctx.inspect_enabled is true, and the
// resolved node index is valid.
debug_name_copy :: proc(ctx: ^Context, name: string, node: i32 = -1, loc := #caller_location)

// debug_name_last_static / debug_name_last_copy attach a name to the most
// recently declared node (`len(tree.nodes) - 1`), covering both containers
// and leaf declarations (ui.box, ui.label, ui.custom, ui.texture, ui.path).
// Leaf widgets call these internally right after declaring their leaf node.
debug_name_last_static :: proc(ctx: ^Context, name: string, loc := #caller_location)
debug_name_last_copy   :: proc(ctx: ^Context, name: string, loc := #caller_location)
```

Edge-case contracts:
- **`ctx == nil`, out-of-range `node`, or `node < 0 && len(ctx.open) == 0`:** silent no-op (never panics).
- **Containers and leaves both supported:** `ui.column`/`row`/`box`/`label`/`custom`/`texture`/`path` all return `i32` node indices; callers can pass that `node` directly, omit `node` inside an open container (targets top of `ctx.open`), or call `debug_name_last_*` right after declaring a leaf.
- **Duplicate and out-of-order naming:** last-write-wins. Fast path ($O(1)$) appends when `target > last.node` or overwrites in place when `target == last.node`. If `target < last.node` (e.g. naming an open parent after a child was already named), binary-search `tree.debug_nodes` and overwrite or sorted-insert in place so `tree.debug_nodes` stays strictly sorted and unique by `node: i32` without asserting/crashing (a prior `debug_name_copy` payload stays in `text_bytes` for the frame).
- **Automatic widget names & locations:** Widgets set their own names internally; app callers do not name built-in widgets. High-level container-rooted widgets (`widgets.button`, `widgets.card_begin`, `widgets.number_input*`, `widgets.text_input`, etc.) add a trailing `loc := #caller_location` parameter and call `ui.debug_name_static(ctx, "button", loc = loc)` while their root is open. Leaf widgets (`widgets.sparkline`, `widgets.divider`, leaf custom-draw/chart widgets, etc.) add the same trailing `loc := #caller_location` parameter and call `ui.debug_name_last_static(ctx, "sparkline", loc = loc)` immediately after declaring their leaf node; dynamic leaf names use `ui.debug_name_last_copy`. The public `debug_name_*` / `debug_name_last_*` APIs are also available to app-defined custom widgets and leaves. Unnamed app boxes still show up as `button @ settings.odin:84` (basename of `loc.file_path` + `loc.line`) instead of `box → box → box`. Adding a trailing default parameter is source-compatible for existing named/positional callers. Hot low-level `ui.box`/`ui.row`/`ui.column`/`ui.label` signatures intentionally do **not** add `loc := #caller_location` so release builds pay zero extra call-argument overhead.
- **Lookup:** Binary search $O(\log k)$ over `tree.debug_nodes` by `node: i32`, called only inside the inspector UI — never during layout or paint.

---

## 3. Freeze & Overlay Hover-Inspect

### 3.1 Separate overlay `ui.Context`, composite output, `render.cmdlist_append` & public shell seam

The inspector UI and highlight overlay run in their own lightweight `inspect_ctx: ui.Context` in memory (initialized lazily when the inspector is first opened, per window; shell exposes a helper/seeds measure_proc/text_cache/default_font/motion_scale like a window context).

- **Compositing without backend changes:** Rather than submitting a second Vulkan render pass (which risks `LOAD_OP_CLEAR` wiping the app), add `render.cmdlist_append(dst, src: ^CmdList)` in `render/wire.odin`. `dst` and `src` must not alias. It appends all side-table entries from `src` onto `dst` (`clips`, `rects`, `glyphs`, `runs`, `images`, `paths`, `path_pts`, `xforms`, `effects`, `grad_stops`, `customs`, `custom_data`, `subsurfaces`; `next_clip_gen` advances) and rebases:
  - `Cmd.payload`, `Cmd.clip_idx`, and the transform index packed in `Cmd.flags`/`Cmd.xform_lo` (decode with `cmd_xform_idx`, rewrite with `cmd_set_xform`; `NO_XFORM` = -1; preserve the other flag bits).
  - `Glyph_Run.inst_off/inst_cnt` into `glyphs`.
  - `Path_Payload.pts_off/pts_cnt` into `path_pts`.
  - `Effect_Payload.stop_off/stop_cnt` into `grad_stops`.
  - `ClipEntry.path_off/path_cnt` into `path_pts`; copied clip entries are re-stamped with fresh monotonic `dst.next_clip_gen` values (or pushed through `cmdlist_push_clip`) so clip caches keyed by generation stay unique; `next_clip_gen` is advanced past all copied entries.
  - `Custom_Payload.data_off/data_len` into `custom_data`: pad `dst.custom_data` to the next 256-byte boundary before appending `src.custom_data` and add that base delta to every `data_off` (the 256-byte alignment invariant is required by `bake_custom`).
  - All wire references are index ranges (no slices), so both `backends/vulkan` and `backends/software` work unchanged.
- **Presented output list is separate:** To keep the frozen app `CmdList` untouched, shell builds a separate per-window `present_cmds` (`render.cmdlist_reset`, append app `CmdList` when live or the preserved frozen app `CmdList` when frozen, then append `inspect_ctx.cmds`) and submits that; neither `app_ctx.cmds` nor its `Frame_Tree` is mutated by the inspector.
- **Public shell frame-hook seam (`chiib:shell`):** `shell` never imports `inspect`; apps/hosts/inspect register one generic hook on the `Shell` via `shell_set_frame_hook(s, hook)`. `shell_set_frame_hook(s, {})` clears it.

```odin
// chiib:shell
Frame_Observation :: struct {
	ctx:       ^ui.Context,
	cmds:      ^render.CmdList, // app frame only, before inspector overlay
	frame_seq: u64,             // monotonic app-frame id (matches async thumbnail completion)
	w, h:      i32,
	scale:     f32,
	now_ms:    i64,
	wake:      Wake_Reason,
	timings:   Pass_Timings_Us,
	arena:     Arena_Stats,
}
Frame_Hook_Proc :: #type proc(s: ^Shell, key: Window_Key, obs: Frame_Observation, user: rawptr)

Shell_Hotkey :: struct {
	chord:  ui.Chord_Spec,
	action: u32, // opaque to shell; passed back to on_hotkey
}
Frame_Hotkey_Proc :: #type proc(s: ^Shell, key: Window_Key, action: u32, user: rawptr)

Overlay_Hook :: struct {
	// Returns the hook-owned overlay ui.Context for `key`, or nil when the
	// inspector panel is closed (zero overhead: shell takes the normal path).
	context:     proc(s: ^Shell, key: Window_Key, user: rawptr) -> ^ui.Context,
	// True = freeze this window: shell skips app begin_frame/build/end_frame,
	// preserving app Context/Frame_Tree/CmdList/focus/claimants/queued events.
	frozen:      proc(s: ^Shell, key: Window_Key, user: rawptr) -> bool,
	// True while an explicit canvas pick tool (e.g. DevTools "Select element")
	// is armed: canvas pointer events route exclusively to overlay_ctx so a
	// click pins the target node without triggering app clicks.
	pick_armed:  proc(s: ^Shell, key: Window_Key, user: rawptr) -> bool,
	// Declares overlay UI between shell-owned begin_frame/end_frame on overlay_ctx.
	// app_ctx is read-only for hover-pick (current solved tree after app build
	// while live, or preserved tree while frozen).
	build:       proc(s: ^Shell, key: Window_Key, overlay_ctx: ^ui.Context, app_ctx: ^ui.Context, user: rawptr),
	// True while the overlay wants a frame even if app is parked/idle/frozen.
	wants_frame: proc(s: ^Shell, key: Window_Key, now_ms: i64, user: rawptr) -> bool,
}

Frame_Hook :: struct {
	overlay:   Overlay_Hook,
	on_frame:  Frame_Hook_Proc, // after present for app-built frames; capture seam
	hotkeys:   []Shell_Hotkey,  // borrowed; empty = no interception
	on_hotkey: Frame_Hotkey_Proc,
	user:      rawptr,
}
shell_set_frame_hook :: proc(s: ^Shell, hook: Frame_Hook)

// Unified event ingress used by all platform hosts (Wayland single/multi-window,
// Android) instead of calling ui.push_event directly on entry.ctx.
shell_push_event :: proc(s: ^Shell, key: Window_Key, ev: ui.Event)
```

  - **Compositor-style separate overlay (zero cross-context event transfer):** Rather than trying to make two `ui.Context`s cooperatively share one event stream, shell treats `overlay_ctx` as an independent top-level surface (identical to a floating OS window) with **exclusive event routing** in `shell_push_event`:
    1. **Global hotkeys (`Frame_Hook.hotkeys`):** Matched first inside `shell_push_event` (ignoring key repeats, honoring `Chord_Spec.exact_mods`), consumed immediately and dispatched to `on_hotkey` before either context sees them. When `overlay.context == nil`, all other events forward straight to `ui.push_event(&app_ctx, ev)` with zero overhead.
    2. **Frozen mode:** 100% of remaining events route exclusively to `overlay_ctx`. `app_ctx` receives nothing and nothing replays on unfreeze.
    3. **Live mode (exclusive pointer & window-style focus):**
       - **Pointer & wheel events (`Press`, `Move`, `Release`, `Wheel`, `Pointer_Cancel`, `Pointer_Left`):**
         - If `overlay_ctx.grab_active`, or `overlay.pick_armed` is true, or `ui.overlay_pointer_hit(overlay_ctx, ev.pos)` hits an opaque overlay box in `overlay_ctx`'s previous tree → route exclusively to `overlay_ctx` (synthesizing a single `Pointer_Left` to `app_ctx` on app→overlay transition so app hover state clears cleanly).
         - Otherwise (pointer over uncovered app canvas with Pick disarmed) → route exclusively to `app_ctx`. The user interacts with the live app completely normally right beside the open inspector panel. (If passive hover outline is enabled while Pick is off, `overlay.build` reads `app_ctx.mouse` directly without duplicating `Move` events.)
       - **Keyboard, text & IME events (`Key`, `Key_Up`, `Text`, `Ime_*`):** Governed by a single per-window `overlay_has_focus: bool` flag (set `true` on any press routed to `overlay_ctx` while panel is open, `false` on any press routed to `app_ctx` — identical to clicking between two windows):
         - `overlay_has_focus == true` → 100% of keyboard/text/IME events route to `overlay_ctx` (never transferred to `app_ctx`).
         - `overlay_has_focus == false` → 100% of keyboard/text/IME events route to `app_ctx`.
    - This requires **zero changes to `ui/interaction.odin`** event consumption/compaction and zero event copying/forwarding between contexts.
  - **Natural build order & idle-preserving re-compositing:** Because events are routed exclusively up front, `step_frame` keeps the natural order:
    1. Evaluate `app_needs_build` (normal `schedule_should_build` when not frozen) and `overlay_needs_build` (`overlay.wants_frame` or pending overlay events) independently.
    2. When `app_needs_build` is true, run `app.begin_frame` → `app.build` → `app.end_frame` first (producing a clean pre-overlay `Frame_Tree` and `CmdList` for both hover-pick and §5.4 pre-overlay thumbnail capture).
    3. When `overlay_needs_build || app_needs_build` (with `overlay_ctx != nil`), run `overlay.begin_frame` → `overlay.build` → `overlay.end_frame`, then composite `present_cmds = app_ctx.cmds + overlay_ctx.cmds`.
    4. When **only** `overlay_needs_build` is true while the app is idle (or frozen), skip `app.begin_frame/build/end_frame` and `on_frame`, rebuild only `overlay_ctx`, and re-composite `cached app_ctx.cmds + overlay_ctx.cmds`. Interacting with the inspector panel never triggers fake app wakes (`Wake_Reason`) or floods the capture ring with duplicate app frames.
  - **Ordering note:** `on_frame` (capture observation) fires only after a frame where the app actually built (not frozen or overlay-only re-composite frames), while `Frame_Tree`/`CmdList` are intact.
  - **Platform host integration (wake/poll, cursor, IME, clipboard):** `Frame_Hook` is consulted in both `step_frame` and the platform host loops (`shell_wayland.odin`, `shell_android.odin`):
    - Poll timeout (`schedule_poll_timeout_ms`) includes `overlay.wants_frame` and `overlay_ctx` wake deadlines (`Wake_Reason.Inspect_Overlay`); returning to Off returns to zero idle work.
    - Cursor shape requested by `overlay_ctx` takes precedence over `app_ctx` when the overlay owns the pointer; IME focus/caret/preedit and clipboard publication follow `overlay_has_focus`.
  - **Multi-window & pop-out scope:** `Frame_Hook` carries `key: Window_Key`, so each window can own an independent overlay context/freeze state; because the overlay already has window-like independent focus/pointer/build semantics and all tab panels are standalone procs (§3.4), hosting the inspector in a dedicated pop-out `Window_Key` requires zero event-model changes.
  - **Existing `on_overlay` hooks:** `shell_step_window(..., on_overlay)` remains an app composition hook into the same app `ui.Context` before `end_frame`; it is separate from the inspector's separate overlay context.
- **Zero tree pollution:** The inspector panel's own boxes never appear inside the inspected app's `Frame_Tree`.
- **Zero-copy freeze & intact app state:** Pausing `app_ctx` leaves its `Frame_Tree`, `CmdList`, `focus_id`/`focus_id_prev`, claimant/pointer state, and queued events completely untouched while you scroll the inspector tree, expand nodes, or hover boxes; unfreezing resumes from the exact pre-freeze state.

### 3.2 Modes

| Mode | App `build` | App input | What the user sees |
|---|---|---|---|
| **Off** | Normal | Normal | Normal app |
| **Live** (panel open, Pick disarmed) | Normal when app is dirty/woken; skipped (re-composited from cached `app_ctx.cmds`) when only the overlay updates | Exclusive compositor routing: pointer over panel/active panel drags → `overlay_ctx` (`Pointer_Left` to app); uncovered canvas pointer → `app_ctx`; keyboard/IME follows `overlay_has_focus` (click panel vs click app) | App runs normally when active and stays truly idle when idle; inspector panel live-updates beside it |
| **Live Pick** (Pick tool armed) | Same as Live | Canvas pointer hover/clicks route exclusively to `overlay_ctx` (click pins node and disarms Pick, preventing accidental app clicks); keyboard follows `overlay_has_focus` | Live app + hover box-model highlight; single click pins element cleanly |
| **Frozen Inspect** | **Paused** | App receives nothing; 100% of events route to `overlay_ctx` | Last `CmdList` stays painted on screen; transient popups, tooltips, dropdowns, and mid-animation frames stay frozen for hover-pick & tree inspection |

Triggering Freeze & Pick:
- Global hotkeys are configured via `inspect.Inspector_Hotkeys`, each a `Hotkey{chord: ui.Chord_Spec, disabled: bool}` where zero `Hotkey{}` = action default, `disabled = true` = no hotkey at all, and a valid chord = custom binding (invalid chords rejected in dev / ignored and reported in release). Defaults: `toggle_inspector = F12`, `toggle_pick = Ctrl+Shift+C`, `toggle_freeze = Ctrl+Shift+F`, `toggle_capture = unbound`. `Esc` remains a fixed inspector-local back/cancel key (disarms Pick / unpins / exits freeze). Shell intercepts configured hotkeys in `shell_push_event`; inspect actions toggle mode/panel and wake an overlay frame.
- An app/inspector API call (`inspect_set_capture_enabled`, panel buttons).
- `chiib-ctl inspect freeze` only for `chiib-hot` apps: it requires extending the `hot` IPC protocol and the `chiib-hot` host. Standalone apps have no control channel and use the hotkey/API.

### 3.3 Hover-pick algorithm & box-model overlay (`ui.inspect_hit_pick`)

- **Coordinate space:** `Frame_Tree.rects[i]` is already in final physical `Px` screen coordinates (including ancestor scroll offsets).
- **Box-pick rules (deliberate inspector adaptation of `ui/interaction.odin`):**
  1. Skip nodes with `Node_Flag.Hidden`.
  2. For layout inspection, include anonymous (`key == 0`), `Disabled`, `Inert_Pointer`, and `Hit_Mode.Ignore` boxes when `include_layout_boxes` is enabled (default `true`). Unlike `hit_claimant`, an `.Ignore` box is treated as a normal layout box and its subtree is still traversed.
  3. Geometry-only picking: do **not** apply path polygon silhouette tests (`point_in_polygon`), inline fragment tests (`inline_node_point_hit`), or `signal_in` regions. This is a documented deviation from input hit eligibility, not a bug; add them later only if exact input parity is required.
  4. Check ancestor clipping identically to `ui/interaction.odin`: normal nodes walk `n.parent` checking `Clip_Mode.Local` and `.Bound` against `pt.rects[anc]`; `Node_Flag.Floating` nodes jump to `Pos_Decor.stamp_clip` (escaping `Local` ancestry and clipping only to their nearest `Bound` ancestor).
  5. Tie-break winners by `(z, level, depth, node_index)` (highest wins), matching `ui/interaction.odin` exactly.
- **Box-model overlay:** Draw translucent rectangles over the picked/pinned node:
  - **Content box** (blue tint)
  - **Padding** (green tint, from `Container_Params` `pad_top/left/bottom/right` in `tree.containers`; non-containers have no padding)
  - **Border** (amber outline, from `Walk_Decor.border_w`)
  - **Overlap / insets** (orange tint, from `Pos_Decor.overlap_lead/overlap_trail` when `Node_Flag.Has_Overlap`; container `gap`/`gap_lines` shown separately if nonzero — there is no `Decl` margin field)
  - **Active clip rect** (dashed magenta outline when clipped)
  - Floating pill badge showing `name` (or `file:line`), `w × h` in both `Px` and `dp`, and `key`.
- Hover-pick only runs when pointer is over uncovered app canvas (not over the inspector panel); clicking pins the node in the inspector panel; `Esc` unpins or exits pick/freeze. Frozen mode applies a subtle scrim so highlights read clearly; Live Pick has no scrim.

### 3.4 Inspector panel views (single tabbed panel in `chiib:inspect`)

The inspector is a **single overlay panel** in `inspect_ctx`, not a multi-dock workspace, with configurable position and size:

```odin
Inspector_Position :: enum u8 {
	Right,  // default
	Bottom,
	Left,
}

Inspector_Panel_Config :: struct {
	position: Inspector_Position, // zero = .Right
	size:     ui.Px, // side width (0 = default ~420dp) or bottom height (0 = default ~380dp)
	margin:   ui.Px, // 0 = default (flush to edge)
}
```

- Panel overlays the app edge (app layout/`avail` unchanged); uncovered canvas keeps hover-pick/recorded-input overlays; panel is resizable (edge drag updates persisted `size`) and collapses to its header strip. `inspect_set_panel_config` can change position/size at runtime.
- **Header bar:** mode controls (`Live Pick` / `Freeze` / `Capture`), compact status pills (`wake`, frame ms, heap allocs, capture ring usage, frame index/total), collapse/close.
- **Tabs:** `Tree | Details | Profile | Input | State | Logs | Capture`; one tab content area fills the panel at a time using `widgets.tabs`. Selected frame/playhead in header stays visible across tabs; changing frame updates all tabs. All tab panels are exposed as standalone procs in `chiib:inspect` so callers can embed them in `widgets.diagnostics_begin/end` or their own dev window; the tabbed panel is the composition.
  - **Tree (`inspect.node_tree`):** built on `widgets.tree`, displays `name` + `file:line`, badges for `Floating`/`Hidden`/`Disabled`/`Focusable` (from `Node_Flag`) and `Clip` (derived from `Decl` `Clip_Mode != .None`; note `Clip` is not a `Node_Flag`), filter/search by name or key, include-layout-boxes toggle.
  - **Details (`inspect.node_details`):**
    - Box-model diagram (border / padding / content / overlap in `Px` and `dp`; padding from `Container_Params` when the node is a container).
    - Solved `Rect`, `Sizing_Kind` (`Fit`/`Fixed`/`Grow`/`Fill`/`Pct`), `Layout_Kind` (`Flow_X`/`Flow_Y`/`Wrap_*`/`Absolute`/`Inline`/`Custom`), `Align_Self`, `Hit_Mode`, `Clip_Mode`, `z`, `content_size` (`tree.content`), `Node_Flag` bitset, and `key` (`0x...`).
    - Container-only fields (`Justify`, `Align_Content`, `Wrap_Mode`, `gap`/`gap_lines`, `child_count`) from `Container_Params` when present.
    - `scroll_offset` is not stored on `Frame_Tree` (it lives in app/widget-owned `ui.Scroll_State`); show it only when the app supplies it via an inspect registration lookup, otherwise omit it.
    - Ancestor breadcrumb bar for one-click parent navigation.
  - **Profile (`inspect.profile_panel`):** frame summary (total/budget, pass legend from shared palette), `widgets.flame_graph` for selected frame/span, selected-span details, top-spans table sorted by self time (reusable `widgets.table`/rows; keyboard-accessible fallback to graph).
  - **Input (`inspect.input_monitor`):** live/captured focus/claimant/grab/pointer/cursor/wake monitor + rolling last-N events from §4.2.
  - **State (`inspect.state_dump_pane`):** collapsible `widgets.tree` view of the hierarchical `State_Node` snapshot (§4.5) with inline summaries, rich cells (`Color` swatches, `Table` grids, `Bytes` hex previews), `k` vs `k-1` diff highlighting (added/removed/changed old→new, with changed-subtree indicators rolled up onto collapsed parents), session-local format/omit/pin overrides, safe fallbacks, and hint when no state is registered.
  - **Logs:** `widgets.log_filter_bar` + `widgets.log_view` + `widgets.log_detail_pane` sharing a `widgets.Log_Filter_State`, composed in a column.
  - **Capture (`inspect.capture_scrubber`):** `inspect.timeline_scrubber` + transport row (`play/pause`, frame step, Prev/Next Event, speed `0.25×/0.5×/1×`), capture on/off/clear and usage, thumbnail filmstrip/hover preview, range selection/readout; timeline can use full tab height. Scrubbing pauses playback while dragging and resumes if it was playing.

Theming for inspector panels/widgets uses existing theme roles via plain `*_style_themed` / `*_style_default` style structs matching `widgets/` (no `Maybe(...)` style structs and no new global `Theme` roles needed).

---

## 4. Telemetry, Profiling, Focus/Input Monitor, Structured Logs & State Dump

### 4.1 Per-pass timing & wake-reason telemetry

Extend `Diagnostics_Stats` (or add a sibling `Frame_Telemetry` struct populated by `shell` + `ui` when enabled):

```odin
Wake_Reason :: enum u8 {
	None,
	Initial,
	Input,
	Resize,
	Anim_Wake,       // ui.wake_due(ctx, now_ms)
	Request_Frame,   // shell.handle_request_frame
	Swapchain_Retry,
	Inspect_Overlay,
}

Pass_Timings_Us :: struct {
	build_us:   u32, // app build callback (or JS frame)
	measure_us: u32,
	solve_us:   u32,
	emit_us:    u32, // walk -> CmdList
	render_us:  u32, // tessellate + upload + submit (plus present if not split)
	present_us: u32, // 0/combined unless a backend timing hook splits submit from present
}

Arena_Stats :: struct {
	node_count:        i32,
	cmd_count:         i32,
	text_bytes:        i32,
	transient_peak_kb: u32, // ui.frame_arena_used_bytes(ctx) (arena resets at begin_frame)
	retained_kb:       u32, // summed retained capacities of Frame_Tree/CmdList/context scratch
	frame_heap_allocs: u32, // populated only when a shell/host counting allocator is installed
}
```

- **Wake-reason capture:** shell records which schedule gate triggered the frame (`dirty`/`presented_once`/`resized`/`had_events`/`wake_due`/request-frame atomic/overlay). `ui` timers wrap `measure`, `solve`, and `walk` phases; shell timers wrap app `build` and render. Vulkan's `render_frame_to` currently wraps submit+present together, so either add a backend timing hook or report the combined time in `render_us` with `present_us = 0`.
- **Automatic pass spans:** when profile recording is enabled, the same pass timers emit top-level `Profile_Span`s tagged with `Profile_Pass` (§4.4); `Pass_Timings_Us` remains populated even when full span recording is off.
- **Wake-reason indicator** makes 0% idle CPU violations immediately visible (e.g. if `Anim_Wake` fires every frame when nothing is visibly animating).
- **Stacked pass bar + sparkline** isolates whether a frame spike came from app code, layout, text shaping, or GPU submission; timeline/flame graph expand this with per-frame history and hierarchy.
- **Per-frame heap alloc counter** catches regressions against the steady-state zero-alloc gate (`frame_heap_allocs` uses a compiled-in counting allocator hook wrapping `Shell.allocator` at init time — not only swapping `context.allocator` around `build` — so `[dynamic]` array growths whose `.allocator` was captured during `ui.init`/`shell_init` are counted accurately; compiled out completely when `CHIIB_INSPECT=false`).

### 4.2 Focus, hit-test & input monitor

Live read-only panel pulling directly from `ui.Context`:
- `focus_id` and `focus_id_prev` (resolved to `Debug_Node_Info` names via the tree lookup when inspecting), `claimant_key`/`claimant_seq`, `grab_active`/`grab_origin`/`grab_pos`/`grab_pointer_kind`, `pointers[]` and `primary_pointer_active`/`primary_pointer_id`.
- Hover is derived per key (`signal`/`hovered`; `pointer_hovered` bool and `hover_cleared`); there is no `hover_id` or `active_id` field on `Context` today. If single IDs are wanted for the monitor, Phase B adds derived `hover_id`/`active_id` fields updated by `signal`/`hovered`/claimant resolution; otherwise show the real claimant/pointer state.
- `pointer_locked`, `cursor_shape` (the frame's requested cursor; reset via `cursor_requested` each frame), `mods`/`pointer_mods`, `wake_at_ms` countdown.
- Rolling list of the last N `ui.Event`s (kind, pos/delta, key/mods, `now_ms`) — sampled from the early event snapshot for captured frames (capture snapshots events before `end_frame`'s `finish_events_frame` compacts/frees the queue), or from the live snapshot.

### 4.3 Structured filterable logs (covering HTTP / Network)

Extend `widgets.Log_Line` / `widgets.log_view` (backward-compatible zero defaults) and add two sibling widgets in `chiib:widgets` (`log_filter_bar.odin`, `log_detail.odin`):

```odin
Log_Line :: struct {
	text:        string,
	spans:       []ui.Text_Span,
	level_color: ui.Packed_Color,
	has_level:   bool,      // false = unset (legacy level_color-only lines)
	level:       log.Level, // core:log Level: Debug/Info/Warning/Error/Fatal (not Warn)
	tag:         string,    // e.g. "chiib/shell", "chiib/vulkan", "http", "app"
	detail:      string,    // optional detail payload (headers, body, stack, JSON)
}
```

- **Level semantics:** `log.Level` is `runtime.Logger_Level` whose variants are `Debug` (zero value), `Info`, `Warning`, `Error`, `Fatal` — not `Warn`. Because zero is `Debug`, `has_level` gates filtering: existing callers that only set `level_color` have `has_level == false` and always pass severity filters. Tag/search filtering still applies to them.
- **Decoupled filter/detail state (lean `Log_View_State`):** Keep plain `Log_View_State` lightweight for callers that don't use filtering or detail panes; put filter/search/detail state in a sibling `Log_Filter_State` shared between `log_filter_bar`, `log_view`, and `log_detail_pane`:

```odin
Log_Level_Mask :: bit_set[log.Level; u8]

Log_Filter_State :: struct {
	hidden_levels:  Log_Level_Mask,   // zero = all severities shown (chips are opt-out)
	tag_filter:     string,           // "" = all tags; borrowed caller-owned tag string
	search:         Text_Input_State, // reuses widgets.text_input
	visible:        [dynamic]i32,     // cached filtered source-line indices (capacity retained)
	filter_gen:     u64,              // bumped on any level/tag/search mutation
	cached_gen:     u64,              // filter_gen of `visible`
	cached_count:   i32,              // source len(lines) already scanned into `visible`
	detail_open:    bool,             // selected row's detail pane open
	detail_scroll:  ui.Scroll_State,
}

log_filter_state_init    :: proc(f: ^Log_Filter_State)
log_filter_state_destroy :: proc(f: ^Log_Filter_State)
```

`log_view` takes an optional trailing `filter: ^Log_Filter_State = nil` (backward-compatible default). When `filter == nil` or no filter is active, `log_view` uses identity mapping with zero overhead. When a filter is active:
  - If `filter.cached_gen == filter.filter_gen && len(lines) == int(filter.cached_count)`, `visible` is reused with **$O(1)$ cost** (zero per-frame scanning on large logs).
  - If `filter.cached_gen == filter.filter_gen && len(lines) > int(filter.cached_count)` (streaming append), only `lines[cached_count:]` are scanned and appended incrementally ($O(\Delta N)$).
  - Otherwise (filter changed or `lines` shrank/reset), `visible` is cleared and rebuilt in one $O(N)$ pass (capacity retained, zero steady-state heap).
  - Row height/selection contracts stay unchanged; `clicked_row`/`st.selected` always return source line indices into `lines`; clicking a row sets `filter.detail_open = true` when `filter != nil` and that line has non-empty `detail`.

- **Filter bar (`widgets.log_filter_bar`):**

```odin
Log_Filter_Opts :: struct {
	tags:        []string, // caller-owned tag pills after [all]; empty = only [all]
	show_search: bool,
}
Log_Filter_Bar_Style :: struct { /* plain value fields (colors, lengths, font/font_size) */ }
log_filter_bar_style_themed  :: proc(ctx: ^ui.Context, theme: ^Theme) -> Log_Filter_Bar_Style
log_filter_bar_style_default :: proc(ctx: ^ui.Context) -> Log_Filter_Bar_Style
log_filter_bar :: proc(
	ctx: ^ui.Context, key: u64, filter: ^Log_Filter_State,
	opts: Log_Filter_Opts = {}, style: Log_Filter_Bar_Style = {},
) -> (changed: bool)
```

  - **Severity chips:** `Debug`, `Info`, `Warn` (represents `.Warning`), `Error` (covers `.Error` and `.Fatal`). All shown by default; clicking a chip toggles off/on in `hidden_levels` and bumps `filter_gen`; legacy `has_level=false` lines ignore severity filtering.
  - **Tag pills:** `[all]` resets `tag_filter=""`; one chip per `opts.tags` selects that exact tag (single active tag; clicking active tag or `[all]` resets). Tags are borrowed, not copied/allocated.
  - **Search:** existing `widgets.text_input` bound to `filter.search`, placeholder `Filter logs…`; case-insensitive substring over `line.text`; empty = no filter.
  - **Layout:** severity + tag chips in a wrapping chip row, search field fills full row below (usable in 320dp diagnostics panel). Returns `changed=true` (and bumps `filter_gen`) on any filter/tag/search change. Filters AND-combine.
  - **Theming:** `Log_Filter_Bar_Style` follows the standard `widgets/` pattern: plain value fields with `log_filter_bar_style_themed` / `log_filter_bar_style_default` (`style == {}` resolves defaults from `widgets.current_theme(ctx)`); no style scope, no new `Theme` roles.
- **Detail display (respecting fixed-height `ui.vlist`):** Because `widgets.log_view` uses fixed-height `ui.vlist` rows (`sty.row_h`), do **not** attempt to render variable-height expanded rows inside `vlist`. Keep `log_view`'s row height and selection/`clicked_row` contract; expose the detail pane as a sibling widget (`widgets.log_detail_pane`) placed directly below `log_view` in the caller's column (e.g., `diagnostics_begin` / inspector Logs tab).

```odin
Log_Detail_Opts :: struct { show_close: bool, show_copy: bool }
Log_Detail_Outcome :: struct { closed: bool, copied: bool }
Log_Detail_Pane_Style :: struct { /* plain value fields (colors, lengths, font/font_size) */ }
log_detail_pane_style_themed  :: proc(ctx: ^ui.Context, theme: ^Theme) -> Log_Detail_Pane_Style
log_detail_pane_style_default :: proc(ctx: ^ui.Context) -> Log_Detail_Pane_Style
log_detail_visible :: proc(st: ^Log_View_State, filter: ^Log_Filter_State, lines: []Log_Line) -> bool
log_detail_pane :: proc(
	ctx: ^ui.Context, key: u64, st: ^Log_View_State, filter: ^Log_Filter_State, lines: []Log_Line,
	opts: Log_Detail_Opts = {}, style: Log_Detail_Pane_Style = {},
) -> (out: Log_Detail_Outcome)
```

  - Renders only when `filter.detail_open`, `st.selected` valid, and `len(lines[st.selected].detail) > 0`; otherwise emits zero height. Header: `#line`, severity badge, tag pill, spacer, optional `Copy` (`ui.clipboard_set(detail)`, `copied=true`) and `Close` (sets `filter.detail_open=false`, `closed=true`). Body: scrollable (`filter.detail_scroll`), wrapped monospace selectable text using `ui.selection_area_begin/end` + `ui.label` with detail-pane selection colors; shows headers/body/timing for HTTP entries.
  - `Log_Detail_Pane_Style` follows the standard `widgets/` plain-struct + `*_style_themed` / `*_style_default` pattern; no style scope. Existing `Log_View_Style` stays unchanged for the list itself.

### 4.4 Manual profile spans & flame graph

Recording lives in `chiib:ui` (`ui/profile.odin`), since `inspect` imports `ui`/`widgets`/`shell` and cannot be imported by them. `widgets`, `shell`, and app code already import `ui`, so all can emit spans; `inspect` reads/renders/serializes them.

#### 4.4.1 Span model & API

```odin
Profile_Pass :: enum u8 {
	User,     // manual app span (zero value)
	Build,    // shell wraps app build callback
	Measure,  // ui.end_frame
	Solve,    // ui.end_frame
	Emit,     // ui.end_frame walk -> CmdList
	Render,   // shell around render
	Present,  // shell around present (or merged into Render until backend splits)
}

Profile_Span :: struct {
	parent:   i32, // index into tree.profile_spans; -1 = top level
	depth:    u16,
	pass:     Profile_Pass,
	name_off: i32, // byte range into tree.text_bytes
	name_len: i32,
	start_us: u32, // relative to begin_frame
	dur_us:   u32,
	loc:      runtime.Source_Code_Location,
}

Profile_Span_Token :: struct {
	span: i32, // index into tree.profile_spans; -1 when not recording/dropped
}

// Auto-closing lexical span (mirrors ui.row_scope's @(deferred_in=...) pattern).
@(deferred_in = profile_scope_end)
profile_scope :: proc(ctx: ^Context, name: string, loc := #caller_location)

// Explicit token form for conditional blocks / dynamic names.
profile_span_begin :: proc(ctx: ^Context, name: string, loc := #caller_location) -> Profile_Span_Token
profile_span_end :: proc(ctx: ^Context, tok: Profile_Span_Token)

// Name lookup from the owning tree.
profile_span_name :: proc(tree: ^Frame_Tree, span: ^Profile_Span) -> string
```

Usage:
```odin
build :: proc(ctx: ^ui.Context, state: rawptr) {
	ui.profile_scope(ctx, "parse orders")

	tok := ui.profile_span_begin(ctx, fmt.tprintf("layout %s", tab_name))
	defer ui.profile_span_end(ctx, tok)
	// ...
}
```

Contracts:
- **Storage:** `Frame_Tree` gains `profile_spans: [dynamic]Profile_Span` and `profile_overflow: u32` (cleared in `reset_tree`, freed in `destroy_context`); `Context` gains `profile_enabled: bool`, frame start tick, and bounded open-span stack. Fields stay unconditional for fixed hot ABI; bodies/writes compile out under `CHIIB_INSPECT=false` and are runtime-gated by `ctx.profile_enabled` (separate from `inspect_enabled` because capture needs spans even with inspector closed). `inspect`/capture sets `profile_enabled` while profile view or capture is active.
- **Automatic spans:** shell wraps `build`/`render`/`present`; `ui.end_frame` wraps `measure`/`solve`/`emit`; they share pass-timer instrumentation; top-level spans carry matching `Profile_Pass`. `self_us` derived by subtracting direct child durations (not stored).
- **User spans:** `.User`, nested under current open span (inside `build` under build span), LIFO stack; siblings sequential.
- **Lifetime:** spans belong to current `Frame_Tree` from `begin_frame` until next `begin_frame` (matching `Frame_Tree`/`CmdList`), so shell can append `render`/`present` spans after `end_frame` and capture can encode complete profile after present. Calls outside that window are no-ops.
- **Bounds:** proposed defaults max depth 64, max 4096 spans/frame, `profile_overflow` counted; over-cap spans dropped without unbalancing depth (parent self time absorbs unrecorded work); overflow visible in inspector, never silent.
- **Names/locations:** names always copied into `tree.text_bytes` by offset/len (safe for formatted/stack strings); `loc` via `#caller_location` (automatic spans may leave empty). Both encoded into capture blob string arena.
- **Edge cases:** `ctx == nil` no-op; unmatched/out-of-order ends assert in dev and are ignored/dropped in release without corrupting parent chain; balanced begin-time gate even if runtime flag toggles mid-frame; single-threaded/UI-thread frame-local only (worker/async spans deferred with named trigger).
- **Capture:** profile spans are encoded into each captured frame blob (§5.1) with names/loc in blob arena; replay shows that frame's exact span tree.

#### 4.4.2 Flame graph widget (`chiib:widgets/flame_graph.odin`)

Reusable widget consuming `tree: ^ui.Frame_Tree` (`tree.profile_spans` + `ui.profile_span_name`), works live and on decoded capture trees:

```odin
Flame_Graph_State :: struct {
	zoom_span: Maybe(i32), // nil = full frame fit; otherwise zoomed span index
	scroll_y:  ui.Px,      // vertical row scroll when max depth exceeds height
	// internal hover/wheel tracking
}
Flame_Graph_Opts :: struct {
	total_us:         f64,   // 0 = auto from max(span.start_us + span.dur_us)
	filter:           string, // case-insensitive substring highlight; empty = none
	zoomable:         bool,
	hover_tooltip:    bool, // default true; false = caller controls hover presentation
	empty_text:       string,
}
Flame_Graph_Outcome :: struct {
	hover_span:        i32, // span under pointer, -1 = none
	hover_rect:        ui.Rect, // screen rect of hovered bar when hover_span >= 0
	selected_span:     i32, // -1 = none
	selection_changed: bool,
	zoom_changed:      bool,
	zoom_span:         i32, // -1 = full frame
	zoom_lo_us:        f64,
	zoom_hi_us:        f64,
}
Flame_Graph_Style :: struct { /* plain value fields (colors, lengths, font/font_size, palette) */ }
flame_graph_style_themed  :: proc(ctx: ^ui.Context, theme: ^Theme) -> Flame_Graph_Style
flame_graph_style_default :: proc(ctx: ^ui.Context) -> Flame_Graph_Style

flame_graph :: proc(
	ctx: ^ui.Context, key: u64, st: ^Flame_Graph_State,
	tree: ^ui.Frame_Tree, selected: ^i32,
	opts: Flame_Graph_Opts = {}, style: Flame_Graph_Style = {},
) -> Flame_Graph_Outcome
```

Behavior:
- **Layout:** rows = `Profile_Span.depth`; x/width map `[start_us, start_us+dur_us]` onto current x-domain `[0,total]` or zoom domain; empty space shows sequential pass gaps. `total_us=0` auto from max span end. `selected` caller-owned like timeline `current`; view state reset (`st^ = {}`) when scrubbing to a different frame.
- **Colors:** passes map to palette order `Build=0, Measure=1, Solve=2, Emit=3, Render=4, Present=5` (same order as timeline tracks); `.User` inherits nearest ancestor pass color with slight depth shade; top-level user fallback slot 6.
- **Firefox-like interaction:** click span selects + zooms x-domain to intersection of span with current zoom; click background clears selection and resets zoom; `Esc` while focused resets zoom first then clears selection; double-click resets to fit; Ctrl+wheel zooms around pointer when `zoomable`. Clicking ancestor context bar zooms back up; caller can build breadcrumb from `zoom_span` + `parent`. Non-zoomable clicks only select.
- **Vertical overflow:** fixed `row_h+row_gap`; if max depth exceeds height, plain wheel over graph scrolls rows (`scroll_y` clamped) and is consumed; otherwise wheel passes through.
- **Hover:** picks span under pointer (deepest/smallest containing); draws hover outline/highlight. `hover_tooltip=true` draws compact in-graph tooltip (`name · included · self · % frame`); `hover_tooltip=false` suppresses it and caller uses `hover_span`/`hover_rect` to draw any floating element (full detail card), update side panel, or do nothing — caller's choice. `hover_span` always returned. Cursor `.Hand` over spans when clickable/zoomable.
- **Filter:** `opts.filter` highlights matching resolved names (case-insensitive) and dims non-matches by `style.dim_alpha`; hierarchy/widths truthful; still hoverable/clickable.
- **Labels/draw:** name clipped inside bars when width ≥ `min_label_w`; narrower spans color-only; `dl_text`/`dl_rect` custom draw, frame-arena scratch, cull visible spans/rows, zero steady-state heap. Empty tree draws surface + `empty_text`, returns `-1`. Focusable, `sem = Sem_Opts{role = .Tree, label = "Profile graph"}`.
- **Theming:** `Flame_Graph_Style` follows the standard `widgets/` plain-struct + `flame_graph_style_themed` / `flame_graph_style_default` pattern (`style == {}` resolves from `widgets.current_theme(ctx)`; callers override individual fields on the default struct); no style scope, no new `Theme` fields needed (bg/border/empty_bg, label_text, hover_overlay/hover_outline/selected_outline/focus_ring, tooltip_bg/border/text, palette, font/font_size, border_w/radius/row_h/row_gap/pad/min_label_w/dim_alpha derived from `surface`, `border`, `field`, `on_accent`, `accent`, `chart_palette`, shapes/text/spacing/fonts).

### 4.5 Composable User State Visualization (`raddbg`-inspired)

Read-only hierarchical state snapshots stored per captured frame (and inspectable live) for the State tab (`inspect.state_dump_pane`) and `k` vs `k-1` diff. Inspired by RAD Debugger's (`raddbg`) type views and view rules, customization is **per-type, depth-independent, and partial**: you can omit noisy fields, reorder/filter fields, switch one field to hex/color/table, add computed rows, or project a custom container — while keeping the automatic default RTTI walker for everything else.

#### 4.5.1 Hierarchical `State_Node` stream (pointer-free, capture-ready)

Instead of flattening everything into `(key, value)` strings, the walker emits a compact tree of `State_Node` records + arena-backed strings (zero steady-state allocs, directly LZ4-compressible in §5.1):

```odin
State_Handle :: distinct u32 // 0 = invalid

State_Node_Kind :: enum u8 {
	Value,     // leaf text ("42", "0x00FF", ".Running", "\"hello\"")
	Group,     // expandable struct / container; val = compact inline summary
	Color,     // inline RGBA swatch (aux = r,g,b,a) + formatted text
	Table,     // 2D matrix / grid (aux[0]=rows, aux[1]=cols; children = cells)
	Bytes,     // compact hex/ASCII preview
	Truncated, // explicit "… (+N more)" indicator
}

State_Node_Flag :: enum u8 {
	Virtual,  // computed/derived row not backed by a direct struct field
	Fallback, // unsupported/opaque type (rawptr, proc, etc.)
	Inline,   // prefer compact single-line summary when collapsed
}

State_Node :: struct {
	parent:  i32, // -1 = root
	kind:    State_Node_Kind,
	flags:   bit_set[State_Node_Flag; u8],
	key_off: i32, key_len: i32,
	val_off: i32, val_len: i32, // summary for Group; display text for leaf (also diff/copy source)
	aux:     [4]f32,            // RGBA for .Color, {rows, cols, 0, 0} for .Table
}

State_Dump_Limits :: struct {
	max_depth:      i32, // default 6
	max_items:      i32, // default 32 per array/slice/container
	max_string_len: i32, // default 128 bytes
	max_nodes:      i32, // default 512 nodes per frame total
	max_bytes:      i32, // default 16 KB per frame string arena
}

inspect_state_register   :: proc(ctrl: ^Controller, name: string, ptr: ^$T) -> State_Handle
inspect_state_unregister :: proc(ctrl: ^Controller, handle: State_Handle)
```

#### 4.5.2 Three composable customization layers (partial overrides + defaults)

1. **Layer 1 — Odin struct field tags (zero-boilerplate inline markup, Odin's native `raddbg_markup`):**
   Read directly from `runtime.Type_Info_Struct.tags` (strictly data-formatting metadata, identical to `core:encoding/json` tags; zero runtime cost when unused). Untouched sibling fields stay default:
   ```odin
   App_State :: struct {
   	frame_no:    u64,                             // default RTTI
   	flags:       u32            `inspect:"hex"`,  // 0x0000_001F
   	tint:        [4]f32         `inspect:"color"`,// swatch + rgba
   	camera:      matrix[4,4]f32 `inspect:"table"`,// 4x4 grid
   	scratch_buf: [8192]u8       `inspect:"omit"`, // hidden (saves node/byte budget)
   	payload:     []u8           `inspect:"len"`,  // summary only: "4096 bytes"
   	rect:        ui.Rect        `inspect:"inline"`,
   }
   ```
   Supported comma-separated tag tokens (unknown tokens ignored safely): `omit`, `hex`, `bin`, `color`, `table`, `inline`, `len`, `bytes`, `label:<name>`.

2. **Layer 2 — Declarative per-type partial rules (for types you don't own):**
   Matched recursively on every visited node (top-level or nested inside structs/arrays/slices):
   ```odin
   State_Field_Fmt :: enum u8 { Default, Omit, Hex, Bin, Color, Table, Inline, Len, Bytes }

   // Hide noisy fields of any struct while keeping default walking for all others:
   inspect_type_omit      :: proc(ctrl: ^Controller, $T: typeid, fields: []string)
   // Show/reorder only specified fields, each rendered with default + nested type rules:
   inspect_type_only      :: proc(ctrl: ^Controller, $T: typeid, fields: []string)
   // Override presentation of one field on T without touching sibling fields:
   inspect_type_field_fmt :: proc(ctrl: ^Controller, $T: typeid, field: string, fmt: State_Field_Fmt)
   // Whole-type built-in visualizers:
   inspect_type_view_fmt  :: proc(ctrl: ^Controller, $T: typeid, fmt: State_Field_Fmt)
   ```
   `chiib:inspect` ships built-in type views out of the box for common chiib types (`ui.Packed_Color` → `.Color`, `render.Color` → `.Color`, `ui.Vec2` / `ui.Rect` / `ui.Inset` → compact `.Inline`, `ui.Scroll_State` → noisy scratch omitted) so chiib apps look crisp with zero setup.

3. **Layer 3 — Composable procedural views (`State_View_Proc`) with recursive default fallback:**
   For partial struct overrides, computed/virtual rows (`raddbg`'s `rows($, ..., derived)`), and custom containers (`raddbg`'s `array(ptr, count)` / `list`):
   ```odin
   State_Writer :: struct { /* internal: node/string arena, depth/limits, active recursion guard */ }

   State_View_Proc :: #type proc(w: ^State_Writer, ptr: rawptr, ti: ^runtime.Type_Info, user: rawptr)

   // Type-safe generic wrapper (internally erased to State_View_Proc):
   inspect_type_view :: proc(
   	ctrl: ^Controller, $T: typeid,
   	fn: proc(w: ^State_Writer, val: ^T, user: rawptr),
   	user: rawptr = nil,
   )

   // Recursive delegation back into the default + type-rule walker:
   state_walk               :: proc(w: ^State_Writer, key: string, ptr: ^$T)
   state_walk_any           :: proc(w: ^State_Writer, key: string, ptr: rawptr, ti: ^runtime.Type_Info)
   state_walk_fields        :: proc(w: ^State_Writer, ptr: ^$T)
   state_walk_fields_except :: proc(w: ^State_Writer, ptr: ^$T, omit: []string)
   state_walk_fields_only   :: proc(w: ^State_Writer, ptr: ^$T, only: []string)
   state_walk_index         :: proc(w: ^State_Writer, idx: int, ptr: ^$T)

   // Direct emission helpers:
   state_summary     :: proc(w: ^State_Writer, text: string)
   state_value       :: proc(w: ^State_Writer, key, val: string)
   state_virtual     :: proc(w: ^State_Writer, key, val: string) // marks State_Node_Flag.Virtual
   state_color       :: proc(w: ^State_Writer, key: string, rgba: [4]f32, text := "")
   state_table       :: proc(w: ^State_Writer, key: string, rows, cols: i32, cells: []f32)
   state_bytes       :: proc(w: ^State_Writer, key: string, data: []u8)
   state_group_begin :: proc(w: ^State_Writer, key: string, summary := "") -> i32
   state_group_end   :: proc(w: ^State_Writer, group: i32)
   state_truncated   :: proc(w: ^State_Writer, omitted: int)
   state_max_items   :: proc(w: ^State_Writer) -> int
   ```
   Example — partial struct customization + custom ring container:
   ```odin
   inspect.inspect_type_view(&ctrl, App_State, proc(w: ^inspect.State_Writer, s: ^App_State, _: rawptr) {
   	inspect.state_walk_fields_except(w, s, {"scratch_buf", "tint"})
   	inspect.state_color(w, "tint", s.tint)
   	inspect.state_virtual(w, "active_pct", fmt.tprintf("%.1f%%", active_pct(s)))
   })

   inspect.inspect_type_view(&ctrl, Order_Ring, proc(w: ^inspect.State_Writer, r: ^Order_Ring, _: rawptr) {
   	inspect.state_summary(w, fmt.tprintf("%d / %d", r.count, len(r.buf)))
   	n := min(r.count, inspect.state_max_items(w))
   	for i in 0 ..< n {
   		inspect.state_walk_index(w, i, &r.buf[(r.head + i) % len(r.buf)])
   	}
   	if r.count > n { inspect.state_truncated(w, r.count - n) }
   })
   ```

#### 4.5.3 Contracts, safety & State tab presentation

- **Rule precedence & recursion guard:** Field tag / per-field rule (`inspect_type_field_fmt`) → exact type view (`inspect_type_view` / `inspect_type_view_fmt` / `type_only` / `type_omit`) → built-in default RTTI walker. `State_Writer` maintains an active `(ptr, ti)` recursion guard so calling `state_walk_fields*` from inside a custom view for `T` walks `T`'s fields directly without infinitely re-entering `T`'s view.
- **Default RTTI walker:** Bounded read-only walk over bools, ints, floats, runes, enums, bit_sets, strings (escaped/truncated), matrices, fixed arrays, slices, dynamic arrays up to `max_items`, structs (recursively with compact summaries on groups), and tagged unions (active variant when safe). Unsupported/ambiguous types (`rawptr`, multi-pointers, maps, procs, `any`, unknown layouts) emit a `.Fallback` node with type name and/or `0x<address>` — **never dereferences raw/unknown pointers**, never calls procs, zero per-value heap allocs. Over-limit emits a visible `.Truncated` node; never silent.
- **Ownership, lifetime & hot-reload safety:** `ptr` is borrowed app memory valid while registered; inspect never mutates it; `name` and rule field lists are cloned/freed on unregister/destroy. Under `chiib-hot`, DLL-registered `State_View_Proc` pointers must be cleared on DLL unload (`inspect_clear_dll_views`, same invariant as `hot.set_logger`) and re-registered in `chiib_hot_init` (since `typeid` is per-binary; declarative rules can also match by structural type name). `hot.keep` alone does not register in standalone builds; apps register the same pointer with both if desired.
- **When dumped:** While live with the State tab visible, or on every app-built frame while capture is active (after present, never on frozen/overlay-only frames). No restore/rewind.
- **State tab (`inspect.state_dump_pane`):** Renders the decoded `State_Node` hierarchy with `widgets.tree`: collapsible groups show inline summaries (`rect: {12, 24, 320 × 48}`, `orders: [14 / 64]`); `.Color` renders a color swatch + text; `.Table` renders a compact grid; `.Bytes` renders hex preview; `.Virtual` shows a subtle derived badge. Diff (`k` vs `k-1`) highlights added (ok), removed (error), and changed (old→new) nodes and rolls a changed-subtree indicator up onto collapsed ancestor groups. Optional session-local UI overrides let the user toggle `hex` / `omit` / `pin` directly on a node in the State tab without recompiling.

---

## 5. Configurable Compressed Frame Capture (`inspect/capture.odin`)

Capture a configurable LZ4-compressed ring buffer of `chiib`'s own flat frame outputs **after `present`** (while `Frame_Tree` and `CmdList` are still intact before the next `begin_frame`, so `render_us`/`present_us` are finalized). The frame's delivered `ui.Event` batch must be **snapshotted earlier** (at frame start / before `end_frame`): `finish_events_frame` runs inside `end_frame` and compacts `ctx.events`, frees owned event text, drops moves, resolved press/release, and expired wheel/key/text events, so reading `ctx.events` after present would miss most events. Capture combines the early event snapshot with the post-present frame/tree/CmdList payload.

Capture is **opt-out**: `inspect_attach` enables capture by default when the inspector is attached; `Capture_Config.disabled = true` or `inspect_set_capture_enabled(&ctrl,false)` / toolbar toggle turns it off, and the inspector UI can pause/clear. Thumbnail capture is likewise opt-out when capture is on.

```odin
Capture_Config :: struct {
	disabled:  bool, // false = capture enabled by default when inspector attached
	max_bytes: int, // 0 -> default 32 * 1024 * 1024 (32 MB hard ceiling)
	window_ms: i64, // 0 -> default 30_000 (30s history; negative = bounded only by max_bytes)
	thumbs:    Capture_Thumb_Config,
}

// Stored uncompressed per ring slot so the timeline scrubber can render
// stutter/frame-time bars across all captured frames without decompressing.
Capture_Slot_Meta :: struct {
	frame_seq:   u64, // monotonic app-frame id (links async Vulkan thumbnail completion)
	now_ms:      i64,
	frame_dt_ms: f32, // wall-clock gap since previous captured frame
	timings:     Pass_Timings_Us,
	arena:       Arena_Stats,
	wake:        Wake_Reason,
	event_flags: bit_set[Capture_Event_Flag; u8], // discrete input markers for timeline ticks
	blob_off:    u32, // offset into circular compressed ring buffer
	blob_len:    u32, // compressed byte length
	raw_len:     u32, // uncompressed byte length
	has_thumb:   bool,
	thumb_off:   u32, // offset into separate circular thumbnail ring (valid if has_thumb)
	thumb_len:   u32,
}
```

Ring layout & eviction: a preallocated circular byte buffer of capacity `max_bytes` (tracking `head_off`, `tail_off`, `wrap_end`) plus a metadata ring of `Capture_Slot_Meta`. Compressed blobs are appended contiguously at `tail_off`; when `tail_off + blob_len > max_bytes`, record `wrap_end = tail_off`, wrap `tail_off = 0`, and evict oldest slots whose range crosses `wrap_end` or overlaps `[0, blob_len)` — **strict worst-case $O(1)$ per push with zero `memmove`** (at most `< blob_len` unused tail slack, typically ~0.06% of 32 MB). On every push also drop oldest slots while `used_bytes > max_bytes || (window_ms > 0 && now_ms - oldest.now_ms > window_ms)`. A compressed blob larger than `max_bytes` is dropped/reported and does not advance the ring past the ceiling. Scratch buffers (compression hash table, decoded frame) are preallocated/reused so steady state allocates zero after warm-up.

### 5.1 Exact serialized payload (encoded pointer-free subset)

`ui.Frame_Tree` has 29 base fields (+ debug/profile side-tables), including `layouts` (`LayoutProc` + `user: rawptr`) and `extras` (union containing `Custom_Extra` with `Draw_Proc` + `user: rawptr`). **Do not** serialize all of `Frame_Tree`. Serialize only an explicitly encoded pointer-free inspection subset into a reusable scratch buffer, then LZ4-compress into the ring. All strings in the blob are stored as `(off, len)` into a payload-owned byte arena and rebased on decode (no raw string headers or pointers).

1. **Inspection `Frame_Tree` subset:** `nodes`, `bgs`, `decl`, `rects`, `sizes`, `content`, `ends`, `zs`, `walk_decor`, `pos_decor`, `containers`, `text_bytes`, plus `debug_nodes` encoded as `(node, name bytes into arena, loc file/line/column with file_path bytes in arena)`. `containers` (`Container_Params`) is required for padding/gap/justify/child_count details. `profile_spans` + `profile_overflow` are encoded with names/loc strings in the arena (parent/depth/pass/start_us/dur_us). Skip `layouts`, `extras`, `kid_scratch`, path/text/effect/semantic/subsurface/inline streams. Because inspector box-pick is geometry-only (§3.3) and replay paints the decoded `CmdList`, `extras`/path/inline streams are only needed later if exact input-path hit parity is wanted (and then `extras` must be filtered per-kind to omit `Custom_Extra`).
2. **Full `render.CmdList`:** `cmds`, `clips`, `rects`, `glyphs`, `runs`, `images`, `paths`, `path_pts`, `xforms`, `effects`, `grad_stops`, `customs`, `custom_data`, `subsurfaces`, and scalar `next_clip_gen`.
   - All payload/backing references are index ranges (`Glyph_Run.inst_off`, `Path_Payload.pts_off`, `Effect_Payload.stop_off`, `Custom_Payload.data_off`, `ClipEntry.path_off`), not slices. Since tables are encoded/decoded whole, decode restores the arrays and indices stay valid with no slice rebasing; `next_clip_gen` is preserved to keep clip generations monotonic on replay.
   - **Stale GPU resource IDs & glyph atlas epochs:** `Image_Payload.tex_idx`/`tex_gen` are validated by backend generation checks and skipped when stale; an unknown `Custom_Payload.shader_id` is rejected (`bake_custom` increments backend errors and returns) without crashing. Because `Glyph_Inst.atlas` stores raw pixel rects into `text.Cache`'s mutable atlas, each captured frame header also records `alpha_atlas_gen` and `color_atlas_gen`; if the live atlas has reset since capture (e.g. after zoom/font change or `shell_trim_caches`), replay detects the generation mismatch and warns/skips stale glyph commands instead of sampling garbled pixels.
3. **Frame metadata & recorded input events:**
   - `Pass_Timings_Us`, `Arena_Stats`, `Wake_Reason`, `now_ms`, `frame_seq`, `alpha_atlas_gen`, `color_atlas_gen`, viewport `{ avail, scale }`, `focus_id`/`focus_id_prev`, `claimant_key`/`claimant_seq` (plus derived hover/active IDs only if Phase B adds them).
   - **Full `[]ui.Event` batch** delivered to that frame, snapshotted before `end_frame` (pointer down/up/move/cancel, relative move, wheel, key down/up, text input, tablet pressure/tilt/buttons). Any `ui.Event.text` bytes go into the blob string arena as `(off, len)` and are rebased on decode; events referencing `ctx.pointer_history` via `hist_off`/`hist_len` copy their `Pointer_Sample` history too.
   - `Capture_Slot_Meta` also sets a compact `event_flags: bit_set[Capture_Event_Flag; u8]` (`Has_Press`, `Has_Key`, `Has_Wheel`, `Has_Text`) so the scrubber timeline can render discrete-event tick marks and jump `Prev/Next Event` without decompressing slots.
4. **Optional read-only app-state snapshot:** using the composable visualization registry in §4.5, each captured frame encodes the hierarchical `[]State_Node` stream with `key_off/key_len` and `val_off/val_len` in the blob string arena (read-only formatted data + `aux` floats; no pointers serialized). Empty when no state is registered. Default RTTI walking is bounded/safe; unsupported/ambiguous values emit `.Fallback` nodes with type name and/or `0x...`, never dereferencing raw/unknown pointers.

### 5.2 Capacity & scaling

Rough estimates to validate with a Phase D bench (compression ratio and encode time depend heavily on frame content):
- Assumed UI streams compress ~4–6× with pure-Odin LZ4 (~0.1–0.2 ms/frame).
- **Typical app (~300 nodes, ~100 KB raw → ~20 KB compressed):** ~1,600 frames in 32 MB (25+ seconds of continuous 60 FPS animation, or several minutes of normal clicking/typing).
- **Heavy dashboard (~2,000 nodes, ~500 KB raw → ~100 KB compressed):** ~320 frames in 32 MB.
- Optional future upgrade: frame-to-frame XOR/delta + LZ4 (with an independent keyframe every ~30 frames) increases capacity ~5× further without changing `Capture_Config`.
- Thumbnails live in a separate ring with their own ceiling (§5.4) so they cannot silently consume the 32 MB frame ring budget; total inspector memory is the sum of explicitly configured ceilings.

### 5.3 Scrubbing, timeline widget, stutter timeline & playback workflow

- Toggle capture on/off (or auto-pause on a frame-time spike > threshold; defaults opt-out per §5 docs; inspector toggle/clear). Capture pauses while frozen; resumes on unfreeze.
- **Timeline scrubber (`chiib:inspect/timeline.odin`):** reusable (inside `inspect`) widget rendering directly from the uncompressed `Capture_Slot_Meta` array (no decompression needed). API:

```odin
Timeline_Event :: enum u8 { Press, Key, Wheel, Text }

Timeline_Sample :: struct {
	now_ms:        i64, // 0 = unknown
	frame_dt_ms:   f32, // includes idle gaps (unlike ctx.dt_ms)
	events:        bit_set[Timeline_Event; u8],
	has_thumbnail: bool,
	thumbnail:     ui.Texture_Id, // valid when has_thumbnail
}

Timeline_Track :: struct {
	label:  string,
	color:  ui.Packed_Color, // 0 = style.palette[i % 8]
	values: []f32,           // one per sample, caller's value_unit
}

Timeline_Opts :: struct {
	value_unit:        string, // default "ms"
	budget:            f32,    // <= 0 = no budget line
	idle_gap_ms:       f32,    // default 250; dt-strip clamp/idle marker threshold
	height:            ui.Px,  // 0 = style.height
	show_dt:           bool,   // thin frame_dt_ms strip
	show_events:       bool,   // event tick strip
	show_axis:         bool,   // visible-range frame/time labels
	show_hover_label:  bool,   // compact "#42 1.42 ms" label
	enable_range:      bool,   // Shift+drag frame range selection
	zoomable:          bool,   // Ctrl+wheel zoom / double-click fit
	show_thumbnails:   bool,   // default true; filmstrip markers/inline thumbs
	preview_on_hover:  bool,   // default true; floating preview card
}

Timeline_State :: struct {
	view_lo: i32, view_hi: i32, // visible first/last sample (0..0 = fit)
	range_lo: i32, range_hi: i32, // -1 = none
	// internal press/drag tracking
}

Timeline_Outcome :: struct {
	index:         i32, // playhead after input, -1 when empty
	hover_index:   i32, // sample under pointer, -1 none
	changed:       bool,
	scrub_started: bool,
	scrubbing:     bool,
	scrub_ended:   bool,
	range_changed: bool,
	range_lo:      i32,
	range_hi:      i32,
	activated:     bool, // Enter/Space while focused for play/pause toggle
}

Timeline_Style :: struct { /* plain value fields (colors, lengths, font/font_size, palette) */ }
timeline_style_themed  :: proc(ctx: ^ui.Context, theme: ^widgets.Theme) -> Timeline_Style
timeline_style_default :: proc(ctx: ^ui.Context) -> Timeline_Style

timeline_scrubber :: proc(
	ctx: ^ui.Context, key: u64, st: ^Timeline_State, current: ^i32,
	samples: []Timeline_Sample, tracks: []Timeline_Track,
	opts: Timeline_Opts = {}, style: Timeline_Style = {},
) -> Timeline_Outcome
```

  - **Bars:** stacked segments (`tracks[0..]` bottom-to-top; zero/negative ignored); Y auto-fits visible max and expands to include `budget`. When visible samples exceed plot pixels, each pixel column draws the highest-total sample in its bucket so spikes never disappear; hover/click maps to that sample (zoom in for exact frame).
  - **Scrub/drag:** left press seeks + focuses; dragging maps pointer x continuously to nearest sample, calls `ui.drag_consume`, reports `scrub_started/scrubbing/scrub_ended` so inspector pauses playback during scrub and resumes if it was playing; cursor `.Hand`/`.Grabbing`.
  - **Zoom/pan:** default fit all; `zoomable`: Ctrl+wheel zooms around pointer, Shift+wheel pans while zoomed, double-click resets fit; normal wheel passes through to outer panel. `view_lo/view_hi` clamped.
  - **Range:** `enable_range`: Shift+left-drag selects inclusive range (`range_lo/hi`), plain click clears; hook for future export/range profiling.
  - **Keyboard:** focused (`focusable`, `.Slider` semantic, click sets focus): Left/Right step frame; Shift+Left/Right prev/next event sample; Home/End first/last; Enter/Space returns `activated`. Exact modifier matching so Shift+arrow doesn't plain-step.
  - **Event strip/dt/idle:** bottom event ticks colored by kind; optional `show_dt` thin strip plots `frame_dt_ms`, clamped at `idle_gap_ms` with over-threshold gaps in `idle_gap` color/break marker; x-axis is frame-index based so idle gaps never squash active frames; `show_axis` shows visible frame numbers/elapsed time from `now_ms`.
  - **Playhead/thumbnails:** vertical playhead + small handle; selected over-budget frames use `over_budget`. `show_thumbnails` draws keyframe filmstrip: inline thumbnails when spacing ≥ `thumb_min_w` else keyframe markers (zoom reveals thumbs); `preview_on_hover` shows floating preview card for hovered frame's thumbnail or nearest keyframe at/before it, caption `#frame · elapsed`, plus selected-frame preview in capture scrubber header; textures drawn via `ui.dl_texture`; missing texture draws placeholder border/bg. Thumbnail data comes from thumbnail ring (no frame blob decompression).
  - **Theming:** `Timeline_Style` follows the standard `widgets/` plain-struct + `timeline_style_themed` / `timeline_style_default` pattern (`style == {}` resolves from `widgets.current_theme(ctx)`; callers override individual fields on the default struct), no style scope, no new `Theme` roles required: bg/border/border_w/radius, track_bg/grid/budget_line/over_budget/idle_gap, playhead/handle_bg/handle_border/focus_ring/hover_col/range_sel, event_press/key/wheel/text/axis_text, tooltip_bg/border/text, palette, font/font_size, height/track_h/dt_h/event_strip_h/axis_h/pad/gap/playhead_w/handle_w/handle_h; thumbnail additions: thumb_bg/thumb_border/thumb_overlay/thumb_h/thumb_min_w/thumb_gap, preview_bg/preview_border/preview_text/preview_caption/preview_max_w/preview_gap (derived from `surface`, `field`, `border`, `warn`, `error`, `accent`, `info`, `ok`, `on_surface`, `chart_palette`, shapes/text/spacing/fonts).
  - Copies samples/tracks data into frame arena for safe `Draw_Proc` use (like `line_plot`/`bar_chart`), zero steady-state heap allocations; state zero value ready, no destroy needed.
  - `inspect.capture_scrubber` wraps `timeline_scrubber` + transport controls (play/pause, frame step, Prev/Next Event, speed `0.25×/0.5×/1×`, frame/time readout, capture toggle/clear, range export/readout).
- **Manual scrub & real-time / slow-motion playback (`0.25×` / `0.5×` / `1×`):**
  - Scrubbing to frame `k` decompresses slot `k` into a single reusable `Decoded_Frame` buffer (decoded `Frame_Tree` subset + `CmdList` + events + arena strings + profile spans + state dump; zero steady-state allocs). Present via composite CmdList: `cmdlist_append(present_cmds, &decoded.cmds)` then `cmdlist_append(present_cmds, &inspect_ctx.cmds)`; drive the **Freeze + Overlay Hover-Inspector** (§3) directly against its decoded `Frame_Tree`, box model, timings, wake reason, triggering `ui.Event`s, profile spans, state dump, and optional read-only state diff.
  - **Recorded input overlay:** renders the captured pointer position (plus a short motion trail from recent frames), click/press indicator (including stylus pressure/tilt when present), and a corner key/wheel badge (`Ctrl+Z`, `Wheel dy=-3`) directly on `inspect_ctx` so you can see exactly what input happened on every scrubbed/replayed frame.
  - Playback advances `k` paced by `(slot[k].now_ms - slot[k-1].now_ms) / speed` (clamping long idle gaps optionally) so visual stutters, animations, and one-frame flashes replay faithfully in real time or slow motion.
  - Playhead/frame status in inspector header stays visible across tabs; changing frame updates tree/details/profile/input/state/logs consistently; node pinning resolves by key across frames where possible.
- **Headless `odin test` export:** copy/export a selected frame range's `(now_ms, ui.Event)` stream as a ready-to-paste synthetic-input test snippet for reproducing tricky drag/focus/resize bugs.
- **Zero app-state hazards:** works identically on native Odin apps with raw pointers/sockets/GPU canvases and on Slice 12 JS/TS apps.

### 5.4 Capture-time keyframe thumbnails (non-stalling, pre-overlay)

Avoid synchronous full-frame GPU readback (which copies ~30–66 MB on high-DPI displays and stalls the GPU pipeline on the UI thread) and avoid baking the inspector overlay into app thumbnails. Instead, `chiib:shell` provides a **pre-overlay, non-stalling thumbnail capture seam** while `inspect` owns keyframe cadence, LZ4 compression, ring storage, and texture LRU:

```odin
// Completed pre-overlay thumbnail ready for inspect to compress & store.
// `pixels` is borrowed (valid until next shell_thumb_poll / frame start).
Thumb_Ready :: struct {
	frame_seq: u64,          // links back to Capture_Slot_Meta.frame_seq
	desc:      img.Tex_Desc, // <= max_side_px, Rgba8_Srgb (Vulkan) or Rgba32_Float (Software)
}

// Request a pre-overlay downsampled thumbnail for the app frame about to render
// (or just rendered on Software). No GPU stall: Vulkan records vkCmdBlitImage
// into a small host-visible staging ring (~57 KB at 160x90) attached to that
// frame's normal fence.
shell_thumb_request :: proc(s: ^Shell, key: Window_Key, frame_seq: u64, max_side_px: i32)

// Harvest any thumbnails whose GPU fence has signaled (1-2 frames later on
// Vulkan; immediate on Software). Non-blocking; returns false when none ready.
shell_thumb_poll :: proc(s: ^Shell, key: Window_Key) -> (ready: Thumb_Ready, ok: bool)

Capture_Thumb_Config :: struct {
	disabled:    bool, // false = capture keyframe thumbnails when capture is on
	every_ms:    i64,  // 0 = default 250; negative = no timed keyframes
	skip_events: bool, // false = also keyframe frames with discrete events
	max_side_px: i32,  // 0 = default 160 (preserve aspect, min 32)
	max_bytes:   int,  // 0 = default 4 MB separate thumbnail ceiling
}
```

- **Pre-overlay separation (no inspector baked into screenshots):**
  - **Vulkan:** When a thumbnail is requested for an app-built frame, the app `CmdList` renders to the scene target and `vkCmdBlitImage` downsamples the app scene into a `<= max_side_px` staging image/buffer (~57 KB, 500× smaller than full-frame readback) **before** the inspector overlay is composited (or overlay composites in the final pass over the app scene), attached to the frame's existing fence. Zero pipeline stalls.
  - **Software:** Rasterize app `CmdList` into the premultiplied `Rgba32_Float` pixmap, area-average down to `<= max_side_px` (using `img.Pix_Format.Rgba32_Float` added to `chiib:images` for zero-copy `Tex_Desc` views), then rasterize `inspect_ctx.cmds` on top.
- **Keyframe rule (inspect-owned):** Decide before render whether the upcoming app frame is a keyframe (capture on, thumbnails not disabled, and first frame OR `now_ms - last_thumb_ms >= every_ms` OR (`!skip_events` and incoming `event_flags != {}`)) and call `shell_thumb_request`. On each `on_frame`, drain `shell_thumb_poll` and attach each completed `Thumb_Ready` to its matching `Capture_Slot_Meta` by `frame_seq` (if still live in the ring).
- **Conversion/storage:** Inspect converts any `Rgba32_Float` thumb to sRGB RGBA8, LZ4-compresses it with `inspect/lz4.odin` into a separate **circular wrap-around** thumbnail byte ring with its own `max_bytes` ceiling (same strict-$O(1)$ wrap-around policy as the frame ring, zero `memmove`); `Capture_Slot_Meta` links `has_thumb`/`thumb_off`/`thumb_len`. Evicting a frame evicts its thumbnail; thumbnail-ceiling eviction clears the link on that slot. Shell textures are uploaded lazily only for visible/hovered thumbnails via a small controller-owned LRU cache (`Texture_Id`; unregister on eviction); no GPU texture upfront per keyframe. Zero steady-state heap after warm-up (retained conversion/LZ4/ring scratch); failed/dropped requests count a skip and capture continues.
- **Timeline display:** per §5.3 `Timeline_Sample.has_thumbnail/thumbnail`, `Timeline_Opts.show_thumbnails/preview_on_hover`, and `Timeline_Style` thumb/preview fields: filmstrip keyframe markers / inline thumbnails when spacing allows, zoom reveals thumbnails; floating hover preview card with hovered frame's thumbnail or nearest keyframe at/before (caption `#frame · elapsed`), selected preview in capture scrubber; caller can disable either. Drawing via `ui.dl_texture` in timeline custom draw; no frame blob decompression needed for thumbnails.

---

## 6. Phased Implementation Slices

| Phase | Scope | Depends on |
|---|---|---|
| **Phase A** | `CHIIB_INSPECT` `#config` flag, `Context.inspect_enabled` + `Frame_Tree.debug_nodes` (offset/len safe, `reset_tree`/`destroy_context`), `ui.debug_name_static` / `debug_name_copy` (optional `node: i32 = -1`, sorted insert on out-of-order parent naming) / `debug_name_last_*` / `debug_node_name`, `ui.inspect_hit_pick` (box-pick rules), widget trailing `#caller_location` wiring (container-rooted widgets via `debug_name_*`; leaf widgets via `debug_name_last_*` internally after declaring their leaf), `Pass_Timings_Us` + `Wake_Reason` + `Arena_Stats` (+ init-time `Shell.allocator` counting hook), `ui/profile.odin` span recorder (side-table, auto pass spans, `profile_scope`/`profile_span_begin/end`, caps/overflow, `profile_enabled`), bump `hot.HOT_ABI_VERSION` + `CHIIB_INSPECT` capability flag in `hot.Host_Api` and rebuild host | None |
| **Phase B** | `render.cmdlist_append` (full rebasing incl. clips/custom-data alignment/xform packing), composite present list, unified `shell_push_event` funnel (Wayland + Android) + public `shell.Frame_Hook` (`shell_set_frame_hook`: compositor-style exclusive pointer/focus routing + `Pointer_Left` transition + `pick_armed`, natural app-first build order + idle-preserving overlay-only re-compositing, freeze, platform poll/cursor/IME/clipboard precedence, configurable `Shell_Hotkey` interception, `on_frame`), `chiib:inspect` package, separate overlay `inspect_ctx`, single tabbed inspector panel (Right default / Bottom / Left, collapse/resize, header modes/status, configurable hotkeys), freeze + live/pick/frozen hover-inspect, box-model highlight painter, `inspect.node_tree` + `inspect.node_details`, `inspect.input_monitor` (real fields; derived hover/active IDs if wanted), `inspect.profile_panel` + `widgets.flame_graph` (plain `*_style_themed`/`default`), `inspect.state_dump_pane` (`widgets.tree`) + `raddbg`-inspired state visualization (`State_Node` stream, struct tags, declarative `type_omit`/`type_only`/`type_field_fmt`, composable `State_View_Proc` + `state_walk_*`, built-in chiib type views, hot-reload view cleanup) | Phase A |
| **Phase C** | Structured `widgets.Log_Line` (`has_level`, `level`, `tag`, `detail`) + decoupled `widgets.Log_Filter_State` (cached/incremental `visible` filtering) + `widgets.log_filter_bar` + `widgets.log_detail_pane` + optional `filter` param on `log_view` (plain `*_style_themed`/`default` styles) | None (independent) |
| **Phase D** | Pure-Odin LZ4 block codec (`inspect/lz4.odin`) with preallocated scratch, strict-$O(1)$ circular wrap-around `Frame_Capture` ring buffer (`max_bytes` / `window_ms`, oversized-drop policy) over the encoded `Frame_Tree` subset (`containers` + string arena + `profile_spans`) + full `CmdList` (`next_clip_gen`) + glyph atlas reset generations, early event snapshot (incl. `text` + pointer history), profile span & hierarchical `State_Node` serialization, `img.Pix_Format.Rgba32_Float`, non-stalling pre-overlay thumbnail seam (`shell_thumb_request` / `shell_thumb_poll`: async Vulkan `vkCmdBlitImage` + Software pre-overlay downsample) + `Capture_Thumb_Config` opt-out keyframe thumbnails + separate circular thumbnail ring/LRU, `inspect.timeline_scrubber` (plain `*_style_themed`/`default`) + `inspect.capture_scrubber` transport/recorded input overlay + timeline thumbnail filmstrip/hover preview, timeline scrubber feeding Phase B inspector; add `inspect` to `scripts/check.sh` test list | Phase B |

---

## 7. Verification Gates

1. **Zero release cost:** `scripts/check.sh` runs `odin test ui -collection:chiib=.` (default `CHIIB_INSPECT=false`) **and** `odin test ui -collection:chiib=. -define:CHIIB_INSPECT=true`; both assert `size_of(ui.Node) == 32`, `align_of(ui.Node) == 8`, and 0 steady-state heap allocations (the `true` run with `inspect_enabled=false`/`profile_enabled=false`).
2. **Debug naming safety tests:** `debug_name_copy` survives `tree.text_bytes` reallocation; duplicate calls on the same node overwrite in place; naming an open parent after a child was already named keeps `debug_nodes` strictly sorted and unique without asserting; explicit `node` and `debug_name_last_*` name leaves (`ui.box`/`ui.label`/`ui.custom`) as well as containers; container-rooted and leaf widgets set their own debug names/caller locations internally (no caller naming needed); out-of-range `node`, `len(ctx.open) == 0` with `node < 0`, and `ctx == nil` are safe no-ops.
3. **`render.cmdlist_append` tests:** verify rebasing of `Cmd.payload`, `clip_idx`, packed xform index (`cmd_xform_idx`/`cmd_set_xform` preserving flag bits), `Glyph_Run.inst_off`, `Path_Payload.pts_off`, `Effect_Payload.stop_off`, `Custom_Payload.data_off` (256-byte alignment after append), `ClipEntry.path_off` + fresh clip gens/`next_clip_gen`, producing output equivalent to direct emission (including a custom-shader payload test and both backends'/reference render checks).
4. **Inspector & overlay routing unit tests:** headless tests verifying `ui.inspect_hit_pick` follows the documented box-pick rules (`Hidden` skipped; anonymous/`.Ignore`/`.Disabled`/`Inert_Pointer` included; `.Ignore` subtree traversed; no path/inline silhouette/`signal_in`; `Floating` → `stamp_clip`; `Clip_Mode.Local`/`.Bound`; tie-break `(z, level, depth, node_index)`), `shell_push_event` hotkey interception before event queuing, compositor-style exclusive routing (panel clicks/drags extending outside panel stay on `overlay_ctx`; app receives `Pointer_Left` on app→panel hover transition; armed `pick_armed` captures canvas clicks on `overlay_ctx`; disarmed uncovered live canvas passes pointer events to app; keyboard/text/IME follows `overlay_has_focus` toggled by clicking panel vs canvas with zero cross-context event transfer), app-first build order + idle-preserving overlay-only re-compositing (no spurious app builds, wakes, or `on_frame` captures while app is idle), platform poll/cursor/IME precedence, panel position config, and that frozen app state (`Frame_Tree`, `CmdList`, `focus_id`/`focus_id_prev`, claimant/pointer state, queued events) remains untouched while interacting with `inspect_ctx`, with no app events queued during freeze.
5. **Structured log tests:** tag/level/search filtering, legacy `has_level=false` lines always passing severity filters, `Warning`/`Fatal` level filtering, `Log_Filter_State` cache hit ($O(1)$ unchanged) and incremental append ($O(\Delta N)$ streaming) plus rebuild on filter change/shrink, `log_filter_bar` toggles/tags/search `changed` edges, `log_view` source-index mapping/clicked_row/selection across filters (and `filter == nil` backward compatibility), detail pane selection/copy/close/zero-height and fixed `vlist` row height unchanged, zero steady-state heap.
6. **Profile span & flame graph tests:** `profile_scope`/token nested spans/auto pass spans/caps/overflow; unmatched/out-of-order ends; nil/dynamic name copy safety; compile-out and runtime gate; `flame_graph` layout/colors, `flame_graph_style_default` overrides, click zoom/background/Esc reset, `zoom_span`/`zoom_lo_us/hi_us`, hover `hover_span`/`hover_rect` and built-in vs caller-controlled tooltip, filter dimming, vertical scroll, zero steady-state heap; decoded capture profile-spans fidelity.
7. **State visualization tests:** register/unregister/lifetime/name clone; default RTTI walker for primitives/strings/enums/bit_sets/matrices/structs/arrays/slices/unions/limits/`.Truncated`; unsupported/raw pointers emit `.Fallback` with type name/`0x...` without dereferencing; struct tags (`omit`, `hex`, `bin`, `color`, `table`, `inline`, `len`, `bytes`, `label:...`) preserving untouched sibling defaults; declarative `inspect_type_omit`/`inspect_type_only`/`inspect_type_field_fmt`/`inspect_type_view_fmt` applied recursively at arbitrary depth; composable `inspect_type_view` with `state_walk_fields_except`/`state_walk_index`/`state_virtual` and recursion-guard termination; built-in chiib type views; `chiib-hot` DLL view cleanup; hierarchical `State_Node` capture blob fidelity and `k` vs `k-1` diff with collapsed-parent change rollup; zero steady-state heap.
8. **Compressed capture & timeline/thumbnail tests:** pure-Odin LZ4 round-trip fidelity (empty/incompressible inputs); decoded payload fidelity for `containers`, encoded `debug_nodes`/`profile_spans`/string arena, full `CmdList` incl. `next_clip_gen`, glyph atlas reset-generation staleness detection, snapshotted events incl. consumed events, copied `text`, pointer-history samples, hierarchical `State_Node` stream; strict-$O(1)$ circular wrap-around ring eviction strictly respecting `max_bytes` and `window_ms` (wrap-to-0 overlap eviction, zero compaction `memmove`, oversized-blob drop policy), zero steady-state heap after warm-up; pre-overlay `shell_thumb_request`/`shell_thumb_poll` (overlay absent from captured thumbnail, async `frame_seq` linking, evicted-slot drop, failure skip); `Capture_Thumb_Config` opt-out/keyframe cadence/circular thumbnail ring eviction/LZ4 round-trip/texture LRU; timeline scrubber drag/zoom/pan/range/keyboard/dense-bucket mapping/changed outcome/`timeline_style_default`/zero steady-state heap; thumbnail filmstrip/preview drawing with valid/missing textures.
9. **Visual validation (user):** inspect a live & frozen multi-panel app (including open dropdowns/tooltips and `examples/input_studio`) across all panel positions/tabs, check configurable/disabled hotkeys, idle-preserving Live Pick, profile/flame graph, logs filter/detail, hierarchical state tree/custom views/diff, scrub captured frames, pre-overlay thumbnail filmstrip/hover previews, and recorded-input overlay.
