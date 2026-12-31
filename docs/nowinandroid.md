# Now in Android replication — handoff

This document records (1) the navigation/transition design that replaces
`Nav_Stack` (**implemented**), and (2) the gap analysis for replicating the Now
in Android app's feature set on chiib.

## Part 1 — Navigation changes

### Direction

- **No navigator, router, NavHost, route strings, route table, or framework-owned
  back stack.**
- **Views are app-owned typed data** (e.g. an app-defined `View` tagged union or
  enum + payload). App state owns the current view, optional outgoing snapshot,
  transition progress `t: f32`, and back target.
- Passing a value into a view = payload in the union/struct. Returning a value
  after closing = app-owned `Result(T)` / `Maybe(T)` slot (clear before open,
  callee sets + closes, caller consumes) or a typed callback with user pointer;
  not a framework navigation concept.
- Pop-to-view = app assigns the target (flat state) or truncates its own
  `[dynamic]View` history until a predicate/tag matches. Apps may keep history
  only if they want chained detail navigation; nothing in the framework requires
  a stack.
- Now in Android itself barely needs navigation results: bookmarks, follows,
  theme, onboarding, search query, etc. are shared app data. Result slots are
  for generic pickers/dialogs.

### Back handling

- Keep the existing `ui` predictive-back primitives only:
  - `ui.back_progress(ctx) -> (progress, active)` — non-consuming peek.
  - `ui.back_take(ctx) -> bool` — consumes `Back_Commit`, wakes one settle frame.
  - `ui.back_cancelled(ctx) -> bool` — consumes `Back_Cancel`, wakes one settle
    frame.
- Overlay dismissal is just: `if ui.back_take(ctx) { overlay.open = false }`.
  Material 3 dialogs/sheets/menus/nav drawer already do this internally.
- Ordering rule: overlays/transient layers consume back before screen/selection
  back; app-level back handling runs after overlays. Never put a back-consuming
  stack step ahead of overlays.
- Predictive-back-driven transitions write `t` from `ui.back_progress`, finish
  with `back_take`, and reverse with `back_cancelled`. If UI derives its visuals
  directly from `back_progress`, cancel is automatic; `back_cancelled` is needed
  when latched transition state must tween back or clean up.
- Root back policy (leave app) remains app-owned.

### Removal footprint

- Delete `platform/mobile/nav_stack.odin`; keep `platform/mobile/safe_area.odin`.
- `examples/mobile_demo`: replace `Nav_Stack` with app-owned view/screen state
  and direct `ui.back_*` handling; keep safe-area/storage/inspector demo.
- `luau/std/mobile.odin` + `luau/chiib.d.luau` + `docs/luau.md`: remove
  `platform.nav_step`, `nav_push`, `nav_pop`; keep `platform.safe_area`; Luau
  apps own screen state in scripts.
- `widgets/material3/material3_mobile_test.odin`: remove/replace the
  `Nav_Stack` test; keep safe-area/widget tests.
- Update references in `README.md`, `docs/architecture.md`,
  `examples/mobile_demo/README.md`, `examples/mobile_demo/main.odin` comments.
- Keep `platform/mobile` in `tools/maint/check.odin`.

### Transition rendering: `transition_scope` & `transition_layer`

Stateless lexical-scope presentation primitives — no retained state, timing,
callbacks, or view ownership; the app owns `t`, the outgoing/incoming
snapshots, and view key scopes.

```odin
Transition_Side :: enum u8 { Outgoing, Incoming }

Transition_Order :: enum u8 {
    Incoming_Above, // zero default — push
    Outgoing_Above, // pop/reveal
}

Transition_Pose :: struct {
    alpha:       f32,       // 0..1 (POSE_IDENTITY has 1)
    offset:      Vec2,      // px translation
    offset_frac: Vec2,      // fraction of layer's solved size ({1, 0} = full width)
    scale:       f32,       // 0 or 1 = identity; >0 scales about `origin`
    origin:      Squish_At, // .Center default
}

Transition_Spec :: struct {
    outgoing: Transition_Pose,
    incoming: Transition_Pose,
    order:    Transition_Order,
}
```

Usage:

```odin
spec := m3.transition_shared_axis_x(m3.ease_standard(tw.t), forward = is_push)

if ui.transition_scope(ctx, {width = ui.fill(), height = ui.fill()}) {
    if active {
        for side in ui.transition_sides(spec.order) {
            if ui.transition_layer(ctx, side, spec) {
                draw_view(ctx, side == .Outgoing ? app.outgoing : app.current, app)
            }
        }
    } else {
        draw_view(ctx, app.current, app)
    }
}
```

Finalized design contracts:

- **Lexical scopes, no proc pointers**: no callbacks, no `rawptr`, no `_poly`
  twin, and no `Transition_Effect_Proc` function pointers. Effects are pure
  functions (`(t: f32, ...) -> ui.Transition_Spec`) evaluated directly into
  plain value structs, so presets are trivially tweakable inline and bind 1:1
  to Luau / C-ABI without shims.
- **`t` convention**: `0` = outgoing fully visible, `1` = incoming fully
  visible. App eases `t` before calling a preset; the scope/layer does no
  easing or timing.
- **Sizing & clip**: `ui.transition_scope(ctx, opts: Options = {})` takes
  normal `ui.Options`, defaulting `.Unset` width/height to `fill()`, `layout =
  .Overlay`, and `clip = .Local`.
- **Layer behavior (`ui.transition_layer(ctx, side, spec, active = true)`)**:
  - When `active == false`: transparent pass-through for `.Incoming` (no inert,
    no `Sem_Hidden`, no paint transform, no extra key scope).
  - When `active == true`: wraps both layers in `ui.inert_scope(ctx, true)`,
    wraps `.Outgoing` in `ui.sem_hidden_scope(ctx, true)`, applies
    `alpha_scope(ctx, pose.alpha)`, and opens a fill/fill `.Overlay` container
    with `isolate_z = true` and `paint_offset` / `paint_offset_frac` /
    `paint_scale` / `squish_at`.
- **Stacking-context isolation (`Options.isolate_z`, `Node_Flag.Isolate_Z`)**:
  opt-in stacking context (default `false` so inline `Layer.Popover` /
  `Layer.Tooltip` / `Layer.Modal` widgets still escape normal layout containers).
  `transition_layer` sets `isolate_z = true` so `walk` paints each layer's
  entire subtree as one atomic unit at its own `(z, level)` (internally sorted
  by its own `(z, level)`), preventing `z > 0` / `Layer.Raised` descendants
  from bleeding across sibling layers. `z` remains `u8`.
- **Key contract**: `transition_layer` does **not** inject a synthetic key
  scope. Each view must wrap itself in its own `ui.key_scope` /
  `ui.key_scope_i` (documented in doc comments). Both outgoing and incoming
  therefore keep 100% key continuity (`vlist`/`scroll` `last_rect`, `ui.anim` /
  `ui.spring`, and predictive-back cancel) with zero 1-frame glitches and zero
  collisions.
- **Semantics suppression**: `Node_Flag.Sem_Hidden` (0 bytes added to 32-byte
  `Node`) + `ui.push_sem_hidden` / `ui.sem_hidden_scope` (tracked in
  `Scope_Mark` / `scope_unwind`), skipped in `emit_sem_entries`.
- **Focus / IME**: no forced clear inside `transition_layer`. Existing
  `arbitrate_focus` + `resolve_ime` already auto-clear focus/IME when the
  focused key isn't in the incoming view and suppress keyboard input while
  `Inert_Keyboard`. Leaving it app-owned allows pre-focusing an incoming field
  (e.g. Search); for same-key transitions, the app calls `ui.set_focus(ctx, 0);
  ui.ime_unfocus(ctx)` on commit.
- **Paint transforms & clip-under-transform**:
  - Add `paint_offset: Vec2`, `paint_offset_frac: Vec2`, and `paint_scale: f32`
    (`0` = 1.0 identity; `> 0` clamped `>= 0.01`, reuses `squish_at` pivot) to
    `Options` and sparse `Walk_Decor` (0 bytes on undecorated nodes).
  - Fix `ui/walk.odin` (`walk_resolve_state`) and `ui/draw_list.odin`
    (`dl_push_clip`) so axis-aligned child clips (`b == 0 && c == 0`) are
    transformed by `cur_xform` before intersecting with `cur_clip`.
- **Timing & `ui.Tween`**: app-owned `ui.Tween` + `ui.tween_step(ctx, &tw)` in
  `ui/anim.odin` (linear `t` in `[0, 1]` over `duration_ms`, reversible target
  `0` or `1` for predictive-back cancel, snaps when `ctx.motion_scale == 0`,
  wakes next frame only while moving). Third-view interruption is app-owned
  (canonical pattern: snap `outgoing = current`, set `current = next`, restart
  tween from `0`).
- **Material 3 presets (`widgets/material3/transition.odin`)**:
  `transition_shared_axis_x`, `transition_fade_through`,
  `transition_slide_push`, `transition_slide_pop`,
  `transition_predictive_back`.

## Part 2 — Now in Android replication: scope and gaps

Assuming "replicate Now in Android" means the app's feature set — For You feed,
Interests, Bookmarks, Search, Topic/Article detail, Onboarding, Settings/theme,
offline sync, notifications, adaptive navigation — chiib already covers most of
the UI/runtime side. The real gaps are below.

### Already covered

- **Material 3**: theme/schemes, HCT/Monet dynamic color, contrast,
  typography/shapes/motion scopes, `text_field`, `toggle`/checkbox/radio, chips,
  `search_bar`, `top_bar` (with scroll-aware `Pinned` / `Enter_Always` /
  `Exit_Until_Collapsed`), `bottom_bar`, `nav_rail`, `nav_drawer`,
  `adaptive_scaffold_scope` (composable nav + auto Compact/Medium/Expanded
  switching), `list_detail_scope`, `list_tile`, `card`, `tabs`, `menu`,
  `dialog`, `bottom_sheet`, `action_sheet`, `swipe_row`, `pull_to_refresh`,
  `snackbar`, `progress`, `badge`, `divider`, icons via `chiib-icons` (Lucide).
- **Mobile/runtime basics**: `platform/mobile` safe-area scope, IME/edge-to-edge
  insets, config-change preservation, predictive-back event primitives
  (`ui.back_progress`/`back_take`/`back_cancelled`), `ui.transition_scope` /
  `ui.transition_layer` + `ui.Tween` + Material 3 transition presets.
- **Lists/scroll**: `ui.vlist` (vertical, measured heights), `ui.hlist`
  (horizontal, measured widths + `hlist_snap_step` snap/pager helper),
  `ui.vgrid`, touch fling/overscroll, `wrap_row`.
- **Data plumbing**: `platform.app_dirs` cross-platform app directories; `storage` sandboxed atomic files with quotas and nested directory ACLs; `db` static SQLite3 + FTS5 (SoA `Result_Set`, `type_info` struct scanning, `user_version` migrations, `fts_escape`, single-thread `Worker` with `run_async_poly`, latest-wins slot cancellation, `write_gen`, `app.wake`, and Luau coroutine `luau_std.db`); `http` async calls, JSON codecs, interceptors, retry, cookies, TLS, WebSockets, bounded dispatcher + wake hook.
- **Images/text**: PNG/JPEG + Android `AImageDecoder` (WebP/HEIF), SVG/Lottie,
  mip/color pipeline, `chiib:images/loader` (async HTTP fetch + off-thread
  decode + memory LRU + optional `storage` disk cache + `async_image_scope`);
  HarfBuzz/FreeType shaping, custom fonts from bytes, emoji/COLR v1.
- **App runtime/Android**: `app.Context` typed services + state roots +
  lifecycle hooks/installers, Android Activity/JNI host, Vulkan renderer, APK
  builder with `assets/` and custom `AndroidManifest.xml`.
- **Dev tools**: headless tests, semantics tree, hot reload, remote inspector.

### What's missing

1. **Structured data layer + search** *(covered)*
   `chiib:db` provides static SQLite3 3.55.0 + FTS5 + JSON1 on Linux and Android
   with columnar (SoA) `Result_Set`, `type_info` struct scanning (`scan_result`,
   `query_all`, `query_one`), transactional `user_version` migrations, safe
   `fts_escape`, non-blocking `db.Worker` (`query_async`, `exec_async`,
   `batch_async`, `run_async`, `run_async_poly`, latest-wins slot cancellation,
   atomic `write_gen`, `db.install` → `app.wake`), and Luau coroutine support
   (`luau_std.db`). `chiib:platform` provides `app_dirs`, and `chiib:storage`
   is refocused as a sandboxed atomic FS with nested directory ACLs.

2. **Background sync / scheduling + live connectivity** *(covered)*
   `capabilities/connectivity.odin` provides `Connectivity_State`
   (`network`, `metered`, `validated`), one-shot `connectivity(h)`, and lazy
   `connectivity_subscribe`/`unsubscribe`/`poll` (auto-started on first
   subscriber, auto-stopped on last unsubscribe or `host_destroy`, wired to
   Android `ConnectivityManager.registerDefaultNetworkCallback` and Linux
   system D-Bus `org.freedesktop.NetworkManager`), exposed to Luau via
   `luau_std.net(host)` (`net.status`, `net.subscribe`, `net.unsubscribe`).
   `capabilities/jobs.odin` provides mobile-only persistent background jobs
   (`Job_Spec`, `job_set_handler`, `job_schedule`/`cancel`/`cancel_all`/
   `is_scheduled` — explicitly `.Unsupported_Platform` on desktop) backed by
   Android `JobScheduler` + cold-start `ChiibJobService`, exposed to Luau via
   `luau_std.jobs(host)` plus the headless coroutine runner
   `luau_std.run_bg_job` / `register_bg_job_runner` (supporting pure-Luau and
   hybrid Odin+Luau dispatch across process death).

3. **Android capability wiring and notifications** *(covered)*
   `platform/android/bridge_jni.odin` wraps `org.chiib.ChiibBridge` static JNI
   methods and `capabilities.default_hooks()` / `capabilities.install`
   automatically installs them on Android (clipboard, open_url, share,
   intents, permissions, haptics, notifications, device_info, secure_storage).
   `Notification_Spec` and `ChiibBridge.showNotification` support custom
   channel name/importance, tap `PendingIntent` → deep-link URI, notification
   grouping, and `delay_ms` scheduling.

4. **Deep links / intent delivery** *(covered)*
   `ChiibActivity` reads `getIntent().getDataString()` on launch and overrides
   `onNewIntent`, forwarding URIs across JNI (`nativeOnDeepLink`) to
   `Android_App_Config.on_deep_link` and `app.on_deep_link` /
   `app.deep_link_trampoline`. Apps map URIs directly to typed `View`s.

5. **Adaptive layout beyond basics** *(covered)*
   `adaptive_scaffold_scope` (with arbitrary widgets in `adaptive_nav_scope` /
   `adaptive_nav_item_scope`), `list_detail_scope`, scroll-aware/collapsing
   `top_bar`, and horizontal virtualized `ui.hlist` + `ui.hlist_snap_step` are
   now implemented.

6. **Async image loading** *(covered)*
   `chiib:images/loader` provides off-thread decode, request deduplication and
   cancellation, memory LRU, bounded per-frame UI-thread texture upload, and
   `async_image_scope` via injected `fetch`/`enqueue`/`upload`/`disk_*` hooks
   (zero `http`/`storage` dependency); opt-in `chiib:images/loader/std` wires
   `use_http` (`http.Client` dispatcher + `on_wake`) and `use_storage`
   (`storage.Store`).

7. **Process-death state restoration** *(covered)*
   `ChiibActivity` implements `onSaveInstanceState(Bundle)` (with a 64 KB
   Binder cap) and restores `savedInstanceState` in `onCreate`, bridging an
   opaque `[]u8` blob through JNI (`nativeOnSaveState`/`nativeOnRestoreState`)
   to `Android_App_Config.on_save_state`/`on_restore_state` and
   `app.on_save_state`/`app.on_restore_state`.

8. **Android accessibility** *(covered)*
   `ChiibView` implements `AccessibilityNodeProvider` (`ChiibA11yProvider`)
   and TalkBack explore-by-touch hover hit-testing over `ui.sem` via
   `platform/android/a11y.odin` + `a11y_jni.odin`, supporting roles, states,
   screen bounds, and `ACTION_CLICK` / `ACTION_FOCUS` / `ACTION_SCROLL_*` /
   `ACTION_SET_TEXT`.

9. **APK resources, icon, splash, localization** *(covered)*
   `dev/android_apk.odin` compiles and links project `res/` directories via
   `aapt2 compile` (auto-discovered at `<app_dir>/res` or `<proj_dir>/android/res`,
   or set via `chiib.json` `android.res`), supporting adaptive launcher icons,
   splash/theme XML, `values-*/strings.xml`, and `R.drawable.ic_notification`
   in `ChiibBridge.showNotification`. `chiib:i18n` provides Fluent (`.ftl`)
   catalogs with BCP-47 fallback, semantic `<tag>...</tag>` rich-text spans,
   RTL detection, `luau_std.i18n`, and ICU4X 2.x full-locale Gregorian
   date/time, decimal, and CLDR plural formatting paired with OS-resolved live
   timezone/DST (`platform.local_time`).

10. **Mobile test/benchmark infrastructure** *(covered)*
    `dev/android_test_harness.odin` provides a host-driven Android E2E test
    harness (`dev.Android_Test_Session`) over ADB + `inspect/remote` RPC
    (install, launch, `adb forward`, live UI tree/semantic queries, synthetic
    input, `adb shell input swipe`, `KEYCODE_BACK`, deep-link intents, and
    logcat crash/ANR checks). `dev/android_bench.odin` + `chiib android bench`
    (and VS Code `chiib.benchAndroid`) measure APK size breakdown, multi-run
    cold-start TTID/TTFD distributions, `dumpsys gfxinfo framestats` frame/jank
    distributions, `dumpsys meminfo` PSS/native/graphics memory, and optional
    Perfetto traces (`--perfetto`) backed by OS-agnostic `ui.Context`
    `trace_begin`/`trace_end` hooks wired to Android `ATrace` in
    `platform/android/trace.odin` and `shell/android.odin`.

11. **Android `content://` URI / SAF file access** *(covered)*
    `capabilities/uri.odin` provides cross-platform `Uri_File` (`^os.File`
    wrapping POSIX paths or detached Android `ContentResolver` `fd`s),
    `uri_stat`, `uri_read_all`, `uri_write_all`, `uri_list_dir`,
    `uri_create_file`, `uri_create_dir`, `uri_delete`, and
    `uri_persist_permission`, backed by `ChiibBridge` + `platform/android/saf_jni.odin`.
    `capabilities/file_picker.odin` is async-only (`pick_files_async`,
    `save_file_async`, `pick_dir_async`, `pick_poll`/`pick_take` → `app.wake`),
    and `luau_std.files` exposes coroutine-based picking and URI/tree ops with
    optional tight `picker_only` URI grant isolation.
