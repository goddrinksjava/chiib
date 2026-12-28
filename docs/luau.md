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


## App integration and multi-file modules

`chiib new --lang luau` generates a Luau app: `scripts/app.luau` owns the app
state and UI, while `src/main.odin` is a thin host that installs logging, the
Luau runtime, and the dev inspector/remote bridge. Scripts may be nested and
are loaded through `require`:

```text
scripts/
  app.luau             -- entry module: init/frame/schema/migrate
  views/counter.luau   -- library module: returns { draw = ... }
```

`scripts/app.luau` imports a helper with `require("./views/counter")`. Relative
paths (`./`, `../`) resolve from the requiring module; paths without `./`
resolve from the namespace root; `require("@namespace:path")` accesses another
mounted namespace when the sandbox permits it. Helper modules return arbitrary
tables/values and have no `frame` requirement.

Odin's `#load_directory` is non-recursive, so `chiib` regenerates
`src/scripts_bundle.odin` from the recursive `scripts/` tree before `run`,
`build-apk`, and `debug` (and via `chiib sync-scripts`). The generated file
embeds every `.luau` file with `#load` and defines `SCRIPTS : []luau.Script_File`;
desktop and Android get the same in-memory script set.

```odin
setup :: proc(a: ^app.Context) {
	logging.install(a)
	when ui.CHIIB_INSPECT {
		inspect.install(a, {})
		remote.install(a, {app_name = "my_app", port = 9229, dev_mode = true})
	}
	luau.install(a, {
		scripts = SCRIPTS,
		entry = "app.luau",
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

`luau.install` registers the `Runtime` service (via `luau.runtime(a)`), mounts
the default `"app"` namespace from `scripts`/`entry`, and registers teardown on
app shutdown. Helpers: `luau.primary_module`, `luau.render_primary`,
`luau.install_remote`, `luau.reload_scripts`, `luau.reload_entry_source`.
`luau.install_remote` wires the installed runtime to the installed
`inspect/remote.Server` for `script.reload` and `debug.*`; call it inside
`when ui.CHIIB_INSPECT`. Callback options receive `^app.Context`.

### Runtime namespaces and sandboxing

`chiib:luau` also exposes a generic namespace API for runtime-mounted modules
(for example agent-written views):

```odin
ns, err := luau.mount_namespace(rt, {
	name    = "mods/agent-1",
	scripts = files, // []luau.Script_File
	sandbox = luau.Sandbox{
		mode = .Custom,
		globals = {.Ui, .Widgets, .Require},
		custom_procs = {"host.open_view"},
		require = {same_namespace = true},
		policy = {allowed_channels = {"host.open_view"}, frame_cpu_budget_us = 4_000},
	},
})
val, cerr := luau.call_export(rt, ns, "views/main.luau", "title", nil)
// View exports that declare UI take the active frame context:
_, derr := luau.call_export_with_ctx(rt, ctx, ns, "views/main.luau", "draw", nil)
err = luau.reload_namespace(rt, ns, new_files) // atomic whole-namespace reload
```

- `Sandbox.mode = .App` (zero value) is the trusted app profile: all ambient
  globals/procs and same-namespace require. `.Custom` builds a filtered
  environment (no raw `_G` escape), allowlists `chiib.call` procs, confines
  `require` via `Require_Rules`, and applies `policy` to plugin/HTTP/task
  capabilities.
- The storage plugin channel enforces `Policy.storage_namespace` (creating an
  isolated scoped store under the app storage root) and `storage_quota_bytes`;
  invalid namespace names are denied. `Policy.max_memory_bytes` is currently
  VM-wide only (`luau.install(..., {max_memory_bytes = ...})`); use a separate
  `Runtime` per untrusted namespace if hard per-module memory isolation is
  required.
- `mount_namespace` / `reload_namespace` / `unmount_namespace` own the whole
  script set; reload compiles and loads every module in a new generation and
  swaps atomically, preserving app-entry state via `schema`/`migrate` unless
  `reset_state` is true. Failure leaves the previous generation live.
- UI-capable namespaces need `.Ui`/`.Widgets`/`.Mobile` globals; a `.Custom`
  namespace without them cannot declare UI even when given a frame context.
  `call_export_with_ctx` invokes a view export inside the current host frame
  (unwinding leaked UI/widget scopes on error), and `render_namespace` renders a
  mounted namespace entry module through its `frame(state)` contract. Plain
  `call_export` has no active UI context and is for non-UI/data exports.
- `set_script_loader(rt, loader)` lets the host lazily mount a namespace when a
  script requires an unmounted `"@namespace:path"`; the host callback decides
  source, policy, and sandbox. Hosts can also expose explicit mount/reload
  operations through `chiib:plugin` methods or custom procs; there is no
  unrestricted ambient mount global for sandboxed modules.

Odin apps can also embed Luau as an isolated scripted subtree (see
`examples/luau_demo`): install `chiib:luau` on the app context with its
`scripts`/`entry` and render the module inside a host layout. Odin state roots
are for Odin-owned state and the inspector; Luau state stays script-owned and
cross-language operations use explicit plugin channels/custom procs.

## Updating scripts

Luau scripts are not pushed automatically when saved. `chiib reload` / `chiib
push` collect the full recursive scripts tree and send it to the target via
`script.reload`; the target atomically reloads all modules while preserving
entry state unless `--fresh` is passed. `chiib push --watch` is an explicit
opt-in for continuous pushing; the VS Code extension also leaves
`chiib.pushLuauOnSave` disabled by default. The VS Code Reload command routes
to Luau push for Luau projects and Odin DLL hot reload for Odin projects.

## Logging and hot-reload failures

`chiib.log(message)` goes to the runtime `on_log` callback; the scaffold host
forwards it to the inspector log ring and `core:log` (Android logcat tag
`Chiib`; console on desktop). Load, reload, and frame errors are logged once
per distinct render error and shown in the UI. Reload failures (compile,
`init()`, schema validation, or `migrate()`) roll back atomically: the previous
live module and state remain active. `adb logcat -s Chiib:*` shows host and
Luau output on Android.

## Ambient globals and tooling

`ui`, `wdg`, `mobile`, `chiib`, `plugin`, `json`, `http`, `task`, and the
per-module `require` loader are runtime-injected globals declared in
`luau/chiib.d.luau`, copied into each project as `.chiib/chiib.d.luau` by
`chiib new` / `chiib sync-types`.
Point luau-lsp at that file (the scaffold writes `.vscode/settings.json` and
`.zed/settings.json`) or use `chiib:luau/analysis`, which embeds the same
definitions by default. Module environments inherit the shared globals, and
plugin/native channel access remains gated by the module's `chiib:plugin`
policy.
