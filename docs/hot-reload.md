# Hot reload — host contract

chiib has two app models with distinct reload paths:

- **Odin projects (`lang: "odin"`)** reload the native app through `chiib-hot` DLL swap (`chiib reload`, `chiib run` with hot enabled, or low-level `chiib-rpc hot reload`).
- **Luau projects (`lang: "luau"`)** keep app state/UI in `scripts/app.luau` (with nested modules loaded via `require`) behind a thin Odin host; `chiib reload` / `chiib push` sends the full recursive `scripts/` tree through `script.reload`, and the target atomically reloads every module in the `"app"` namespace while preserving entry state. `chiib run` never launches a Luau project under `chiib-hot`. `chiib.json` records `lang`, and `chiib` / the VS Code extension use it to route the Reload command automatically (legacy manifests fall back to `luau_entry`/source detection). Runtime-mounted namespaces use the same namespace reload API with independent sandboxes.

`chiib-hot` (shell + backend + `hot` package in the host; driven by
`chiib run --hot` and `chiib-rpc hot ...`) loads the app as a dll exporting `chiib_hot_init/frame/shutdown`. Normal builds
(`odin build app`) contain no reload code; hot builds add
`-build-mode:dll -define:CHIIB_HOT=true`.

What survives a swap: window, GPU device/surface, the layout-versioned
`ui.Context`, and globals registered with `hot.keep`. Kept values migrate
field-by-name (added fields default, removed dropped, incompatible
reset — never reinterpret-cast). At most two builds stay mapped
(current + previous-good); superseded builds unload after drain.

Failure contract (honest split):

- **Reported failures** (init error, `hot_fail()`, frame-budget watchdog)
  roll back in-process to previous-good. This is the only rollback.
- **Process-fatal crashes** (segfault, access violation) kill the host;
  no signal-handler recovery is built. The supervisor restarts the host
  onto previous-good and records `last_crash_generation`. Kept state
  does not survive a fatal crash — persist what must survive, yourself.

Author rules: `setup` runs on every load (re-register fonts/icons/procs);
never store proc values in kept state expecting new-build code; stateful
elements get explicit `ui.key` names; cross-thread state goes through
host-memory pointers.
