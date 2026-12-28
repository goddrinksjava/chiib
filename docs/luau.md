# Luau scripting

## Module contract

A Luau script returns a table with a `frame(state)` function plus optional
state hooks:

```lua
--!strict
type State = { count: number }

local function init(): State
	return { count = 0 }
end

local function frame(state: State)
	ui.column({ pad = 16, gap = 12 }, function()
		wdg.text("Count: " .. tostring(state.count))
		if wdg.button("inc", "Increment") then
			state.count += 1
		end
	end)
end

return { init = init, frame = frame }
```

- `frame(state)` (required) declares the UI every frame.
- `init()` (optional) returns initial state.
- `schema` (optional) is a runtime `chiib.schema` tree for strict shape
  normalization and type-aware migration.
- `migrate(old, defaults)` (optional) overrides schema/default migration.
- Persistent state must live in the `state` table (or runtime-owned widget state
  keyed by stable widget keys). Module globals, upvalues, and closures are
  recreated on reload.
- In a **Luau app** (`chiib new --lang luau`) the script owns app state and UI
  composition; Odin is a thin host that exposes widgets/services and runs the
  VM. In an **Odin app** that embeds Luau, script state stays private to the
  module and Odin↔script interaction uses explicit `chiib:plugin` channels or
  registered custom procs. There is no transparent shared Odin/Luau state
  bridge; see [App integration](#app-integration).

## Hot reload and state preservation

`chiib push` sends the script to a live target via `script.reload`; reloading
compiles/validates the new module and atomically swaps it into place. If the new
module fails to compile, init, validate its schema, or migrate, the previous
live module and its state remain untouched. Runtime frame errors are isolated
(see below) but state mutations made before the error are not rolled back.

On a successful reload, state migration uses the first applicable rule:

1. **`migrate(old, defaults)`** — fully custom migration. Runs instead of
   schema/default merging. `defaults` is the new module's `init()` result, or
   its schema default when there is no `init()`, or `nil` otherwise.
2. **`schema` (`chiib.schema`)** — strict schema migration. Fields missing from
   the new schema are dropped, new fields get schema defaults, nested objects
   and arrays migrate recursively, and nullable/union fields use their declared
   variants. Invalid schema or migration fails the reload atomically.
3. **`init()` defaults** — recursive default-filling merge, requiring no schema:
   existing scalar and array values are preserved, newly added fields (including
   nested object fields) are filled from the defaults, and scalar type changes
   fall back to the new default. Tables are treated as arrays when the default
   table is a non-empty sequence; existing arrays are preserved as-is. Dynamic
   keys already present in the old state are kept, so map-like state survives.
4. **No state hooks** — old state is preserved unchanged (or `{}` on first load).

For iteration, most state-shape changes only need `init()`: add/remove fields in
the returned table and reload. Use `migrate()` for renames, transforms, or
breaking changes, and `schema` when you want strict normalization or
element-wise array migration.

Use `chiib push --fresh <file.luau>` (or `script.reload` with
`reset_state = true`) to discard old state and reinitialize from `init()`, the
schema default, or an empty table. Remote `script.reload` requires a dev build
with the remote inspector enabled (`chiib run --inspect` or
`-define:CHIIB_INSPECT=true`).

Reload also cancels pending timers belonging to the old module generation.
State preservation is in-memory across reload only; it is not persisted across
process restarts. Runtime-owned widget state (`Text_Input_State`, scroll states,
list/grid states, mobile sheets/swipes/refresh) survives reload when widget keys
are stable.

## Typed state and schema

`type State` is static-only (Luau erases types at runtime), so `init()` gives
runtime defaults while `State` gives static typing. Keep them in sync; `--!strict`
catches mismatches when the state shape changes.

For strict schema migration, `chiib.schema` builds runtime schema trees with
phantom typing for static analysis:

```lua
local s = chiib.schema
local item_schema: Schema<Item> = s.object({
	title = s.string(""),
	watched = s.boolean(false),
})
local schema: Schema<State> = s.object({
	count = s.number(0),
	items = s.array(item_schema),
	selected = s.nullable(s.string()),
	tag = s.union(s.number(1), s.string("")),
})

local initial: State = s.default(schema)
local migrated: State = s.migrate(schema, old_state)
```

`s.object` is structurally `Schema<any>` because Luau has no mapped/indexed
types; annotate the schema variable as `Schema<State>` and keep its fields in
sync with `State`. `s.default` and `s.migrate` then return `State`, and
`frame(state: State)` is type-checked.

Runtime schema shape is explicit, never inferred from data: empty arrays
default to `{}` and migrate per element using the declared element schema;
nullable, union, and nested object fields use their declared variants/defaults.
Invalid schemas (for example a bare `{ count = s.number(0) }` passed as
`M.schema`) fail load/reload with a `chiib.schema` error naming the bad path.


## App integration

`chiib new --lang luau` generates a Luau app: `scripts/app.luau` owns the app
state and UI, while `src/main.odin` is a thin host that installs logging, the
Luau runtime, and the dev inspector/remote bridge:

```odin
setup :: proc(a: ^app.Context) {
	logging.install(a)
	when ui.CHIIB_INSPECT {
		inspect.install(a, {})
		remote.install(a, {app_name = "my_app", port = 9229, dev_mode = true})
	}
	luau.install(a, {
		script = {name = "app.luau", source = INITIAL_LUAU},
		on_log = on_luau_log,
	})
	when ui.CHIIB_INSPECT {
		_ = luau.install_remote(a) // script.reload + debug.*
	}
}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {
	rerr := luau.render_primary(a, ctx, .Return)
	// overlay the error badge in the host
}
```

`luau.install` registers the `Runtime` service (via `luau.runtime(a)`), loads an
optional initial script, and registers teardown on app shutdown. Helpers:
`luau.load_script`, `luau.primary_module`, `luau.render_primary`,
`luau.reload_primary`. `luau.install_remote` wires the installed runtime to the
installed `inspect/remote.Server` for `script.reload` and `debug.*`; call it
inside `when ui.CHIIB_INSPECT`. Callback options receive `^app.Context`, so
they use `app.state`/service accessors instead of raw `user` pointers.

Odin apps can also embed Luau as an isolated scripted subtree (see
`examples/luau_demo`): install `chiib:luau` on the app context, render the
module inside a host layout, and expose explicit operations through
`chiib:plugin` methods or `luau.register_proc`. The script keeps its own
`init/frame(state)` table and `schema`/`migrate` rules; Odin state roots are for
Odin-owned state and the inspector. If you need a dynamic scripted app, use a
Luau project rather than sharing one mutable state across both languages.

## Updating scripts

Luau scripts are not pushed automatically when saved. Update a live session
explicitly with `chiib reload [<file.luau>]` (project-aware; pushes the active
script or `luau_entry`) or `chiib push <file.luau>` (or the VS Code
`chiib: Reload App` / `chiib: Push Luau File` commands). `chiib push --watch` is
an explicit opt-in for continuous pushing; the VS Code extension also leaves
`chiib.pushLuauOnSave` disabled by default.

## Logging and hot-reload failures

`chiib.log(message)` goes to the runtime `on_log` callback; the scaffold host
forwards it to the inspector log ring and `core:log` (Android logcat tag
`Chiib`; console on desktop). Load, reload, and frame errors are logged once
per distinct render error and shown in the UI. Reload failures (compile,
`init()`, schema validation, or `migrate()`) roll back atomically: the previous
live module and state remain active. `adb logcat -s Chiib:*` shows host and
Luau output on Android.

## Ambient globals and tooling

`ui`, `wdg`, `mobile`, `chiib`, `plugin`, `json`, `http`, and `task` are
runtime-injected globals declared in `luau/chiib.d.luau`, copied into each
project as `.chiib/chiib.d.luau` by `chiib new` / `chiib sync-types`.
Point luau-lsp at that file (the scaffold writes `.vscode/settings.json` and
`.zed/settings.json`) or use `chiib:luau/analysis`, which embeds the same
definitions by default. Module environments inherit the shared globals, and
plugin/native channel access remains gated by the module's `chiib:plugin`
policy.
