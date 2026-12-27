# Roadmap: Luau Scripting, Plugin Bridge, Remote Inspector & Mobile Widgets

> **Status:** Active (Phase 1 locked: Desktop `chiib:luau` + `chiib:plugin` prototype; Mobile visual design to be finalized before Phase 3).

## Motivation

Four connected goals to make `chiib` great on mobile and enable OTA updates + dynamic/self-modifying apps without turning `chiib` into React Native or coupling the core library to agent-specific concepts:

1. **Hybrid Luau + Odin Scripting (`chiib:luau`) & OTA:** Seamless embedding of statically-typed Luau subtrees inside Odin apps (and Odin widgets/procs inside Luau), with immediate-mode ergonomics, coroutine-based async, scope-safe error boundaries, resource budgets, on-device `Luau.Analysis` type-checking against `chiib.d.luau`, and atomic OTA swap/rollback.
2. **Language-Agnostic Plugin Bridge & Permission Policy (`chiib:plugin`):** Flutter-style `MethodChannel` / `EventChannel` message passing with a tiny tagged `Value` codec and per-module `Policy` grants — usable identically from Odin, Luau, or any future binding (JS, C#, etc.).
3. **Remote Diagnostics Inspector (PC ↔ Android + Programmatic Access):** Inspect a live Android (or desktop) app from a desktop inspector window over `adb forward` / TCP, and expose the same generic protocol to CLIs, tests, or external tools/agents.
4. **Mobile Support & Mobile Widgets (`platform/android`, `chiib:widgets/mobile`):** Flutter-like custom-rendered mobile widgets, physics, safe-area/IME plumbing, and an Android power-usage comparison against Jetpack Compose / Flutter / RN.

---

## Architecture Overview

### 1. Remote Inspector Protocol & PC Viewer (`chiib:inspect` + `tools/chiib-inspect`)

Split `chiib:inspect` cleanly into **Target** (runs in-process on desktop or Android) and **Viewer** (runs either in-process via F12 on desktop OR remotely in a standalone PC app):

- **Protocol (`inspect/protocol` + `inspect/server`):** Framed JSON-RPC over TCP / `adb forward` (same framing style as `hot/ipc.odin`, token-authenticated):
  - `tree.get` (nodes, bounds, `file:line`, text, semantic roles)
  - `state.get` (hierarchical `State_Node` tree)
  - `logs.query` / `logs.stream`
  - `profile.get` (frame timings + spans)
  - `capture.frame` / `capture.thumb`
  - `ext.<name>.*` (remote support for extensions like `http/inspect` Network and future `js/inspect`)
  - `control.freeze` / `unfreeze` / `pick_at(x, y)` / `input.inject(...)`
- **Standalone PC Viewer (`tools/chiib-inspect`):** Desktop chiib app rendering the existing inspector panels against a remote target.
- **Generic programmatic access:** CLIs (`chiib-ctl`), automated tests, or external agent/MCP bridges talk to this same generic RPC protocol — no agent-specific code inside `chiib:inspect`.

### 2. Mobile Platform Plumbing & Mobile Widgets (`platform/android`, `ui`, `chiib:widgets/mobile`)

Prioritize **native ergonomics & physics** with a cohesive chiib visual language and optional Material-3 / Cupertino theme presets (avoiding the 2× maintenance cost of pixel-cloning every OS control):

- **Platform & `ui` plumbing:**
  - Safe-area insets (status bar, notch, gesture nav bar) + live IME/keyboard occlusion height.
  - System back button / Android predictive-back gesture event.
  - Kinetic touch fling + rubber-band/stretch overscroll in `ui` scroll containers.
  - Touch hit-slop, ≥44–48 dp targets, long-press, swipe gestures.
  - Haptic feedback, Intent / deep-link launcher, share sheet, Android dynamic accent color (Monet) query.
- **Mobile widgets (`chiib:widgets/mobile` or `chiib:mobile`):**
  - `nav_stack` (push/pop with slide/fade transitions + swipe-back)
  - `bottom_sheet` (draggable snap-point modal/persistent sheet)
  - `bottom_bar`, `top_bar` (safe-area-aware)
  - `pull_to_refresh`, `swipe_row`
  - `fab`, `snackbar` / `toast`, `action_sheet`, touch-friendly `picker`
  - Optional `theme_material3_dark/light` preset (seeded from dynamic accent if available).

### 3. Language-Agnostic Plugin Bridge & Permission Policy (`chiib:plugin`)

Implement capabilities in normal Odin packages (usable from both Odin and Luau/future bindings), routed through a Flutter-style `MethodChannel` / `EventChannel` registry (`chiib:plugin`) with a small tagged `Value` (`Null`, `Bool`, `Int`, `Float`, `String`, `Bytes`, `Array`, `Map`):

- **Capabilities:**
  - `chiib:http` (existing HTTP/1.1 + TLS + WebSockets) → coroutine-yielding `http.get` / `http.request` / `http.ws_connect`.
  - `chiib:storage` (new) → scoped KV store + sandboxed app-data files (never raw `/`).
  - `platform/*` / Android Kotlin `ChiibPlugin` bridge → `openUrl`, Android `Intent` (action/data/package/extras), share, haptics, clipboard, safe areas, theme, Play/Firebase/Cast SDK wrappers.
- **Per-module `Policy` / `Grant_Set`:**
  - `http`: allowed hosts/CIDRs, max concurrent requests.
  - `storage`: isolated namespace + byte quota.
  - `plugins`: allowed channel/method names (e.g. `intents.launch` with allowed schemes/packages).
  - `limits`: Luau heap cap, per-frame CPU interrupt budget, active coroutine/timer cap.
  - Denied calls return a typed error or invoke an app-level approval callback (e.g., user prompt to Allow Once / Always / Deny).

### 4. Luau Runtime & Hybrid Odin ↔ Luau Bindings (`chiib:luau`)

- **Engine:** **Luau** (C++17 static archive + small `extern "C"` shim in `luau/shim/`, built via `scripts/build-luau-shim.sh` with `g++`/`clang++` + `ar`, matching `images/vector_shim/`). C FFI isolated in `luau/foreign.odin`.
  - In-process static type-checking lives in a separate optional package **`chiib:luau/analysis`** (linking `Luau.Analysis` separately for `typecheck(source, defs) -> []Diagnostic` against `chiib.d.luau`), so `chiib:luau` stays lean (~1–1.5 MB stripped) with no build-flag gymnastics and release builds never link `Luau.Analysis` unless imported.
- **Hybrid embedding:**
  - Odin calls `luau.render(rt, ctx, module_id)` inside any `ui` container to emit Luau-authored subtrees into the same `ui.Context`.
  - Odin registers custom widgets/procs (`luau.register_widget`, `luau.register_proc`) callable from Luau.
  - Direct immediate-mode Luau API (1:1 with `ui` + `widgets` + `mobile`, callback-scoped containers `ui.column(opts, function() ... end)` + explicit `open`/`end`).
  - Single-source-of-truth `chiib.d.luau` powers both desktop `luau-lsp` and on-device `Luau.Analysis`.
- **State-preserving hot reload:**
  - Optional declarative `chiib.schema` (supports nullable, empty arrays, unions, defaults, ranges/enums) drives exact hot-reload state migration, Inspector App State visualization, and persistence.
  - Modules without a schema fall back to key-preserving merge + optional `migrate(old_state)` hook.
- **Scope-safe error boundary & caller-chosen policy:** Record `ui.scope_mark` + `wdg.style_scope_mark` before entering Luau; on Luau error or budget/memory trip, unwind unclosed scopes back to the watermark and return a structured `luau.Error`. Callers choose policy:
  - Normal apps: default strict/crash (or automatic OTA rollback on `init`/first-`frame` failure).
  - Isolated subtrees / self-modifying applets: catch `luau.Error`, render fallback UI, and emit the structured error (also visible over `inspect/protocol`).
- **Idle power invariant:** Luau timers (`task.delay` / `task.wait`) feed into `ui.Context.wake_at_ms` so idle Luau apps trigger zero wakeups and zero frame renders.
- **OTA:** Versioned source/bytecode bundle fetched via `chiib:http`, hash/signature verified, staged, atomically swapped on next frame, with automatic rollback on `init`/first-`frame` failure.
- **Inspector integration:** Optional `luau` extension tab (modules, console, live state tree, hot-swap, policy grants).

### 5. Separate Optional Layer (Outside Core `chiib`)

- Any agent-specific tooling (e.g. an MCP server over `inspect/protocol`, or a self-modifying applet shell / launcher) lives in a separate tool/package or app layer — never inside core `chiib` packages.

---

## Proposed Phase Order

1. **Phase 1:** Desktop `chiib:luau` Prototype + `chiib:plugin` + `Policy` + `chiib.d.luau` + Hot-Reloading Example
2. **Phase 2:** Remote Inspector Protocol + `tools/chiib-inspect` (PC ↔ Android + programmatic access)
3. **Phase 3:** Mobile Platform Plumbing + `chiib:widgets/mobile` (Flutter-like custom-rendered widgets & physics) + Android Power Usage Comparison (vs Jetpack Compose / Flutter / RN)
4. **Phase 4 (separate):** Optional agent / MCP / self-modifying applet wrapper

---

## Decisions & Open Questions

1. **Scripting Engine:** **Locked** — **Luau** (`Luau.VM` + `Luau.Compiler`, optional `Luau.Analysis` for on-device type-checking against `chiib.d.luau`).
2. **Scripting UI Style:** **Locked** — direct immediate-mode Luau API in the same spirit as Odin `ui`/`widgets` (callback-scoped containers + explicit `open`/`end`), with coroutine-based async and optional `chiib.schema` for state-preserving hot reload.
3. **Plugin Bridge:** **Locked** — language-agnostic Odin `chiib:plugin` (`MethodChannel` / `EventChannel` pattern with tagged `Value` + `Policy` grants), reusable across Odin, Luau, and any future bindings.
4. **Mobile Visuals:** *In discussion* — leaning toward Flutter's approach (100% custom-rendered widgets with platform-faithful physics and Material 3 / Cupertino feel); finalize before Phase 3.
5. **Phase Order:** **Locked** — Desktop Luau + Plugin prototype first, then Remote Inspector, then Mobile Widgets + Android power-usage benchmark.
