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
	ui.column({ pad = ui.pad(16), gap = 12 }, function()
		wdg.text("Count: " .. tostring(state.count))
		if wdg.button(ui.key("inc"), "Increment") then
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
		remote.install(a, {app_name = "my_app", port = 0, dev_mode = true})
	}
	luau.install(a, {
		modules = {luau_std.all()}, // opt-in wdg, material3, platform, http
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

### Scopes, styles, and themes in Luau

Every UI container scope is available as a callback scope (`ui.column`, `ui.row`,
`ui.overlay`, `ui.absolute`, `ui.wrap_row`, `ui.wrap_column`, `ui.inline`) plus
explicit `open_*`/`ui.close` forms. Scope helpers include `key_scope`,
`alpha_scope`, `disabled_scope`, `inert_scope`, `selection_group_scope`, and
`selection_area_scope`. `ui.Options` accepts the full Odin option set through
reflection (`align_content`, `sticky_top`, `shadow`, `radii4`, `wheel`, `sem`,
`text_align`, `spans`, etc.).

Widget style scopes mirror `chiib:widgets`:

```lua
local theme = wdg.theme_one_dark()
theme.colors.accent = ui.hex(0x7C3AED)
wdg.theme_scope(theme, function()
    wdg.style_scope({ font_size = 16, text_color = ui.hex(0xFFFFFF) }, function()
        wdg.text_color_scope(ui.hex(0xAABBCC), function()
            wdg.text("themed")
        end)
    end)
end)

local active = wdg.current_theme() -- active token table (colors, shapes, spacing, ...)
```

Theme presets are constructors returning mutable `Theme` tables, matching
Odin: `wdg.theme_default()`, `wdg.theme_dark()`, `wdg.theme_light()`,
`wdg.theme_catppuccin_mocha()`, `wdg.theme_catppuccin_latte()`,
`wdg.theme_one_dark()`, `wdg.theme_one_light()`, `wdg.theme_gruvbox_dark()`,
`wdg.theme_gruvbox_light()`, `wdg.theme_ayu_dark()`. Mobile presets are
`material3.default_scheme({ dark = ..., variant = ..., contrast = ... })` returns the official Material 3 baseline light/dark scheme; `material3.scheme_from_seed(seed, opts)` generates a scheme from a seed color, and `material3.seed_scope(opts, body)` applies a memoized generated scheme to a nested scope. Use `material3.theme_scope(scheme, body)`, `material3.color_scope(overrides, body)`, `material3.current_scheme()`, and the M3-owned widgets under `material3`. Dynamic platform sources are app-owned via `material3.Scheme_Source` / `resolve_scheme`; the app refreshes its cached scheme on platform/theme changes and scopes consume it.
Mutate the returned table (for example `theme.colors.accent = ...`) and pass it
to `wdg.theme_scope(theme, body)`; `wdg.current_theme()` returns the active
theme table. Individual style scopes exist for every `Style_Overrides` property,
plus `wdg.editor_style_scope`.

Luau options and items mirror Odin structs as tables (`Tab_Item`, `Combo_Option`,
`List_Row_Opts`, `ui.Options`, etc.); there are no string shorthands for struct
data (use `ui.pad(...)`, item tables, and explicit typed parameters). Composite
bitsets take arrays of enum names, for example `wheel = { "up", "down" }`,
`sem = { states = { "checked" } }`, `inert_scope(true, { "pointer" }, body)`, and
`safe_area({ edges = { "top" } }, body)`. Enum fields remain lowercase strings.

### Generic bindings for third-party Odin packages

`chiib:bindings` is the VM-neutral binding layer shared by Luau and future
dynamic-language runtimes (JS/TS, etc.). A package registers its module once and
every installed VM exposes it automatically:

```odin
mod := bind.register_module(reg, "maps", "Map widgets")
bind.add_proc(mod, "view", "Renders a map.", map_view) // typed wrapper
```

Typed `add_proc` derives the script signature from the Odin procedure and
converts arguments/results automatically:

- supported values: `bool`, integers/floats, `string`, enums (by lowercase name),
  `ui.Px` (logical dp), `ui.Packed_Color`, `ui.Sizing`, `ui.Inset`, structs
  (reflection-filled), slices, `Maybe(T)`, and `plug.Value`;
- widget keys are `u64` numbers in generated signatures; `ui.key("name")` and
  `ui.key_from(base, "name")` hash names into keys (53-bit masked for exact
  round-tripping through Luau numbers; string keys are not accepted);
- an optional leading `^bindings.Call` or `^ui.Context` parameter receives the
  execution context and is omitted from script arguments;
- an optional trailing `runtime.Source_Code_Location` parameter receives
  `Call.loc` (the Luau script file/line at the call site) and is omitted from
  script arguments — hand-written `ui`/`wdg` bindings pass the same captured
  location into Odin's `loc` parameters so debug nodes and inspector source
  jumps point at `.luau` sources rather than `luau/bind_*.odin`;
- an optional trailing `rawptr` parameter is hidden and receives `nil`;
- an optional trailing `bindings.Error` reports a handled failure (raised in
  Luau; omitted from signatures/results);
- `bind.add_value` exposes constants, `bind.add_type`/`bind.add_enum` register
  explicit types, and `bind.add_proc_module` registers a raw `Handler` with a
  hand-written `Proc_Spec` for non-1:1 APIs (overloads, callbacks, etc.).
- `bind.add_proc_typed_opts` applies `Proc_Overrides` (`doc`, `params`,
  `returns`, `skip`) to a typed registration.
- `bind.add_scope_proc(mod, name, doc, open_fn, close_fn)` registers a callback
  scope pair: the VM calls `open_fn`, runs the Lua callback body, then always
  calls `close_fn` with the same arguments (`Deferred_In_Out` also appends the
  opener results). Generated definitions expose one callable with a trailing
  `() -> ()` body parameter.

`Call` carries `ctx`, `state` (`State_Store`), `cache`, `allocator`, `registry`,
`module`, `proc_entry`, `user`, and `args`. Third-party stateful widgets get
persistent per-key storage with `bind.user_state(call.state, call.module.id, key, T)`.

`bindings.install(a)` registers the app-scoped `Registry`; `luau.install` picks
it up automatically. For explicit embedding pass `bindings = reg` to
`luau.install`. In `.Custom` sandboxes, registry modules are exposed only when
listed in `Sandbox.modules` (`"*"` allows all); `.App` sees every module. Module
tables are readonly.

Generated definitions come from the same metadata:
`bindings.registry_emit_defs(&sb, reg, .Luau)` / `.TypeScript` / `.C_Header`
emits `.d.luau`, `.d.ts`, or `.h` declarations including struct fields honoring
`bind:"skip|name=|doc=|readonly|expose"` tags. Fields whose Odin name starts
with `_` are hidden unless tagged `bind:"expose"`; `readonly` fields are
readable/emitted but never accepted as input.

#### Conventions for automatic registration

`chiib bindings generate [<dir>] [--name <module>] [--out <file>]` scans an Odin
package AST and writes `bindings_gen.odin` with
`register_bindings_generated(m: ^bind.Module)` (and a `register_bindings(reg)`
wrapper when the package has no hand-written hook). It includes only public
declarations (skips `@(private*)`, `@(init)`, `@(fini)`, `@(test)`, generic
procedures, and foreign procedures). Procedures annotated
`@(deferred_in=close_fn)` / `@(deferred_in_out=close_fn)` become callback-scope
bindings (`add_scope_proc`, stripping a trailing `_scope` from the script name,
and their closer procs are not exposed separately). It honors declaration doc
directives:

```odin
// bind: skip            -- exclude even if public
// bind: name=alias      -- expose under another script name
// bind: doc=Override    -- override generated doc text
do_thing :: proc(x: i32) -> i32 { ... }
```

Automatic generation is intentionally partial: Luau-only tuple/generic types,
varargs APIs, and `^T` in/out pointer parameters still opt out with
`// bind: skip` and are registered explicitly in a hand-written
`register_bindings` hook, or via `add_proc_module`/`Proc_Overrides` with the
desired signature. Struct field docs can be provided with `bind:"doc=..."`;
source doc comments on procs/types/fields are carried into generated
definitions. Luau doc comments are emitted as Moonwave-style `---` lines so
`luau-lsp` shows them on hover (`--` comments are not treated as documentation
by `luau-lsp`).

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

- `Sandbox` takes an explicit `modules: []string` list (built-in globals `"ui"`,
  `"wdg"`, `"material3"`, `"platform"`, `"json"`, `"task"`, `"plugin"`,
  `"http"`, `"ws"`, `"db"`, `"files"`, `"i18n"`, `"net"`, `"jobs"`,
  `"namespaces"`, `"require"`, `"chiib.call"`, third-party `chiib:bindings`
  module names, or `"*"` for all), plus `custom_procs`,
  `require: Require_Rules`, and `policy: plug.Policy`. Zero value `Sandbox{}`
  is fail-closed (safe Luau stdlib + `chiib.schema`/`chiib.log` only). Presets
  `luau.app_sandbox(policy)` (`modules = {"*"}`, `allow_all_procs = true`) and
  `luau.ui_sandbox(policy)` (`ui`/`wdg`/`material3`/`platform`/`json`/`require`)
  compose on top of the same module list; `luau.install` defaults to
  `app_sandbox` when `opts.sandbox.modules == nil`.
- The storage plugin channel enforces `Policy.storage_namespace` (creating an
  isolated scoped store under the app storage root), `storage_quota_bytes`, and
  nested directory ACLs (`Policy.storage_rules`, deepest matching directory wins,
  fail-closed when non-empty); invalid namespace names are denied.
  `Policy.max_memory_bytes` is currently VM-wide only
  (`luau.install(..., {max_memory_bytes = ...})`); use a separate `Runtime` per
  untrusted namespace if hard per-module memory isolation is required.
- Optional SQLite + FTS5 coroutine access is provided by `luau_std.db(worker)`
  (gated behind `Global.Db` in custom sandboxes): `db.query` and `db.exec`
  yield inside `task.spawn()` and resume when `db.Worker` finishes without
  blocking UI frames.
- Optional cross-platform async file/folder picker and URI / Android SAF access
  is provided by `luau_std.files(host, opts)` (gated behind `Global.Files` in
  custom sandboxes, completely separate from `chiib:storage`). Inside
  `task.spawn()`, `files.pick`, `files.save`, and `files.pick_dir` yield until
  the user finishes picking. When `opts.picker_only = true` or
  `Policy.files_picker_only = true`:
  - Grants are isolated per `(module_id, generation)` in an exact-match
    `Uri_Grant_Set` (no string-prefix matching; cleared on reload).
  - `files.pick` grants **Read-only** (write/delete denied); `files.save` and
    `files.pick_dir` grant **Read_Write**.
  - `files.list_dir` inherits the parent directory's grant level onto returned
    children and omits POSIX symlinks; `files.create_file` / `files.create_dir`
    require single-segment names (no `/`, `\`, `..`) and grant Read_Write on
    the created child; `files.delete` revokes the grant.
  - All POSIX operations reject symlinks so a symlink inside a user-picked
    directory cannot escape to arbitrary host paths.
- Optional live network connectivity is provided by `luau_std.net(host)` (module
  `"net"`): `net.status()`, `net.subscribe(fn)`, and `net.unsubscribe(id)`.
  The underlying OS watcher (Android `NetworkCallback`, Linux NetworkManager
  D-Bus) starts lazily on the first subscriber and stops automatically when the
  last subscriber unsubscribes or the module reloads/tears down.
- Optional mobile-only persistent background job scheduling is provided by
  `luau_std.jobs(host)` (module `"jobs"`): `jobs.schedule(spec)`,
  `jobs.cancel(id)`, `jobs.cancel_all()`, and `jobs.is_scheduled(id)` (all
  return `(false, "unsupported_platform")` on desktop). For headless execution
  across process death on Android (`ChiibJobService`), the Odin host calls
  `luau_std.register_bg_job_runner(&cfg)` in `@(init)` (or proxies from a
  hybrid `capabilities.job_set_handler` to `luau_std.run_bg_job(&cfg, ctx)`),
  which boots a headless `luau.Runtime` with no UI, runs `on_job(job)` inside
  `task.spawn`, pumps async `http`/`db`/`task` completions via
  `luau.step_headless`, and maps `"success"`/`"retry"`/`"failure"` back to
  Android `JobScheduler`.
- `mount_namespace` / `reload_namespace` / `unmount_namespace` own the whole
  script set; reload compiles and loads every module in a new generation and
  swaps atomically, preserving app-entry state via `schema`/`migrate` unless
  `reset_state` is true. Failure leaves the previous generation live.
- UI-capable namespaces need `.Ui`/`.Widgets`/`.Material3` (and `.Platform` for safe-area/navigation helpers) globals; a `.Custom`
  namespace without them cannot declare UI even when given a frame context.
  `call_export_with_ctx` invokes a view export inside the current host frame
  (unwinding leaked UI/widget scopes on error), and `render_namespace` renders a
  mounted namespace entry module through its `frame(state)` contract. Plain
  `call_export` has no active UI context and is for non-UI/data exports.
- `set_script_loader(rt, loader)` lets the host lazily mount a namespace when a
  script requires an unmounted `"@namespace:path"`; the host callback decides
  source, policy, and sandbox. Hosts that want a trusted root Luau namespace to
  mount, reload, unmount, render, or call exports on sandboxed child namespaces
  can install the opt-in `luau_std.namespaces()` module (gated behind
  `"namespaces"` in `Sandbox.modules`, so child namespaces mounted without it
  cannot spawn or manage other namespaces).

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

`ui`, `wdg`, `material3`, `platform`, `chiib`, `plugin`, `json`, `http`, `task`, and the
per-module `require` loader are runtime-injected globals declared in
`luau/chiib.d.luau`, copied into each project as `.chiib/chiib.d.luau` by
`chiib new` / `chiib sync-types`.
Point luau-lsp at that file (the scaffold writes `.vscode/settings.json` and
`.zed/settings.json`) or use `chiib:luau/analysis`, which embeds the same
definitions by default. Module environments inherit the shared globals, and
plugin/native channel access remains gated by the module's `chiib:plugin`
policy.

## Standard `luau_std` modules quick reference

Mount these in the thin Odin host via `luau.Config.modules` (or `luau.install`)
and gate them per-namespace in `Sandbox.modules`:

| Global | Odin installer (`chiib:luau/std`) | What it provides |
|---|---|---|
| `wdg` | `luau_std.widgets()` | Desktop/core widgets, themes, style scopes |
| `material3` | `luau_std.material3()` | M3 schemes/Monet seed, adaptive scaffold, list-detail, top/bottom bars, nav rail/drawer, cards, chips, sheets, dialogs, transitions |
| `platform` | `luau_std.mobile()` | `platform.safe_area(...)` insets scope |
| `http` | `luau_std.http(client)` | Async HTTP (`http.get`/`post`/`request`), yields inside `task.spawn()`, policy-gated by `allowed_http_hosts` |
| `ws` | `luau_std.ws(client)` | Async WebSockets |
| `db` | `luau_std.db(worker)` | Non-blocking SQLite3 + FTS5 (`db.query`, `db.exec`, `db.fts_escape`, `db.write_gen`), yields inside `task.spawn()` |
| `files` | `luau_std.files(host, opts)` | Async file/folder picker + cross-platform URI / Android SAF (`content://`) ops with optional `picker_only` grant isolation |
| `i18n` | `luau_std.i18n(bundle)` | Fluent `.ftl` catalogs (`i18n.t`, `i18n.t_spans`), BCP-47 fallback, RTL, ICU4X full-locale numbers & Gregorian dates with live OS timezone |
| `net` | `luau_std.net(host)` | Live connectivity (`net.status`, lazy `net.subscribe` / `unsubscribe`; Android `NetworkCallback`, Linux NetworkManager D-Bus) |
| `jobs` | `luau_std.jobs(host)` | Mobile-only persistent background jobs (`jobs.schedule`, `cancel`, `cancel_all`, `is_scheduled`; `.Unsupported_Platform` on desktop) + headless `luau_std.run_bg_job` / `register_bg_job_runner` for Android `ChiibJobService` |
| `namespaces` | `luau_std.namespaces()` | Opt-in child namespace management (`mount`, `reload`, `unmount`, `render`, `call`, `call_ui`) for trusted root shells |

Built-in to `chiib:luau` without an extra installer: `ui` (layout, `vlist`/`hlist`/`vgrid`, `transition_scope`/`transition_layer`, `back_progress`/`back_take`/`back_cancelled`, `anim`/`spring`), `json`, `task` (`task.spawn`, `task.delay`), `plugin` (`plugin.call` for `capabilities` notifications/share/clipboard/intents/permissions/haptics/secure storage and `storage` sandboxed FS), `chiib` (`chiib.log`, `chiib.schema`, `chiib.call`), and `require`.
