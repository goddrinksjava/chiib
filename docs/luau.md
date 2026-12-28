# Luau scripting

## Module contract

A Luau script returns a table with a `frame(state)` function plus optional
state hooks:

```lua
--!strict
type State = { count: number }

local s = chiib.schema
local schema: Schema<State> = s.object({
	count = s.number(0),
})

local function frame(state: State)
	ui.column({ pad = 16, gap = 12 }, function()
		wdg.text("Count: " .. tostring(state.count))
		if wdg.button("inc", "Increment", "primary") then
			state.count += 1
		end
	end)
end

return { schema = schema, frame = frame }
```

- `frame(state)` (required) declares the UI every frame.
- `schema` (optional) is the runtime `chiib.schema` tree used for default
  state and hot-reload migration.
- `init()` (optional) returns initial state; when both `init` and `schema`
  exist, `init` supplies the initial state and `schema` drives migration.
- `migrate(old, defaults)` (optional) overrides schema migration.
- Without `schema` or `migrate`, reload preserves keys present in the new
  `init()` defaults (a shallow merge). Use `schema` when array/nullable/union
  fields need deterministic migration.

## Typed state and schema

`type State` is static-only (Luau erases types at runtime). `Schema<T>` is
parameterised by a phantom `_value` field used only for static inference, and
the constructors propagate element types:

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

## Updating scripts

Luau scripts are not pushed automatically when saved. Update a live session
explicitly with `chiib push <file.luau>` (or the VS Code `chiib: Push Luau File`
command). `chiib push --watch` is an explicit opt-in for continuous pushing;
the VS Code extension also leaves `chiib.pushLuauOnSave` disabled by default.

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
