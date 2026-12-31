# App runtime and installers (`chiib:app`)

`chiib:app` owns the process-scoped pieces that do not belong in app UI state:
installed services, named state roots, shell hook composition, and ordered
lifecycle hooks. `ui.Context.host` links each window context back to its app
context (`app.from_ctx(ctx)` / `app.state_of(ctx, T)`).

App-defined `State` keeps only app data. Long-lived runtime services live in
the app context and are installed by per-package installers.

## Minimal app

```odin
package main

import "core:fmt"
import "core:log"
import "core:strings"
import app "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import luau "chiib:luau"
import luau_std "chiib:luau/std"
import plug "chiib:plugin"
import ui "chiib:ui"

INITIAL_LUAU :: string(#load("../scripts/app.luau"))

State :: struct {
	last_render_error: string,
}

g_state: State
g_app: app.Context

setup :: proc(a: ^app.Context) {
	logging.install(a)
	plug.install(a)
	when ui.CHIIB_INSPECT {
		inspect.install(a, {})
		remote.install(a, {app_name = "my_app", port = 0, dev_mode = true})
	}
	luau.install(a, {
		modules = {luau_std.all()},
		scripts = {
			{name = "app.luau", source = INITIAL_LUAU},
			// nested modules are resolved with require("./...") or require("@ns:path")
		},
		entry = "app.luau",
		on_log = proc(a: ^app.Context, mod, msg: string) {
			logging.push(a, .Info, mod, msg)
		},
	})
	when ui.CHIIB_INSPECT {
		_ = luau.install_remote(a)
	}
}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {
	st := app.state(a, State)
	rerr := luau.render_primary(a, ctx, .Return)
	if rerr.kind != .None {
		if rerr.message != st.last_render_error {
			delete(st.last_render_error)
			st.last_render_error = strings.clone(rerr.message)
		}
	}
}

main :: proc() {
	app.init(&g_app, {setup = setup, build = build})
	app.set_state(&g_app, &g_state)
	if err := app.run(&g_app, {
		title  = "my_app",
		app_id = "my_app",
		width  = 800,
		height = 560,
	}); err != .None {
		fmt.eprintf("run failed (%v)\n", err)
	}
}
```

This example is an Odin app embedding a Luau module; for the Luau-owned app
model (thin host, script-owned state) see [docs/luau.md](luau.md).

`app.run` owns the single-window desktop lifecycle: it calls `start` (runs
`setup` once), initializes and binds the shell, opens the window, runs the
frame loop, then runs deinit hooks while the shell is still valid before
`sh.shell_deinit`. Callers using a custom shell loop (multi-window, Android,
hot reload) use `app.init`, `set_state`, `start`, `bind_shell` /
`bind_android_shell`, `build_trampoline`, and `shutdown` directly.

## Services and lifecycle hooks

- **Typed services:** `app.service_set(a, ptr)` / `app.service_get(a, T)` store
  one pointer per type (plus `service_set_named` / `service_get_named` for
  additional instances). `app.service_require(a, T, "caller")` returns the
  service or logs a dependency-order error and returns nil.
- **State roots:** `app.set_state(a, &state)` sets the primary state pointer and
  registers it as the `"app"` state root. `app.state_register_root(a, name,
  &value)` registers additional roots; `app.on_state_root(a, cb)` observes
  existing and future roots. `inspector.install` mirrors all app state roots
  into the State tab automatically; `inspect.state(a, name, &value)` is a
  convenience wrapper.
- **Hooks:** `on_deinit` runs LIFO during `shutdown` while the shell and
  services remain valid. `on_shell_attach` / `on_shell_detach` track shell
  binding (attach fires immediately if already bound). `on_tick`,
  `on_frame_start`, and `on_frame` mirror shell frame-hook phases.
  `on_hotkey` registers global chords; `set_overlay` installs the single overlay
  provider (used by the inspector).
- **Shell composition:** `app.bind_shell` installs one composed
  `shell.Frame_Hook` and forwards overlay/frame/tick/hotkey events to registered
  providers, so installed features do not overwrite each other. `app.wake`
  requests a frame through the bound shell's thread-safe handle.

## Installers

Installers allocate their service in the app allocator, register it with
`service_set`, register teardown with `on_deinit`, and return the service
pointer. Low-level `*_init` / `*_destroy` APIs remain available for tests and
custom embedding.

| Package | Installer | Notes |
|---|---|---|
| `chiib:logging` | `logging.install(a)` | Provides `Log_Ring`; `logging.push` / `logging.clear_ring` use the service. The inspector's Logs tab and remote snapshots share it. |
| `chiib:plugin` | `plugin.install(a)` | Provides `Registry`. |
| `chiib:bindings` | `bindings.install(a)` | Provides the VM-neutral `Registry` for third-party binding modules and generated definitions; `luau.install` consumes it automatically. |
| `chiib:capabilities` | `capabilities.install(a, cfg)` | Provides `Host`; registers all capability channels on the plugin registry. Requires `plugin.install` first. |
| `chiib:storage` | `storage.install(a, cfg)` | Provides `Store`; binds the `"storage"` sandboxed FS plugin channel (with nested directory ACLs) when a plugin registry exists. Requires `plugin.install` first. |
| `chiib:db` | `db.install(a, cfg)` | Provides background SQLite3 + FTS5 `Worker` wired to `app.wake`, with clean teardown on app shutdown. |
| `chiib:inspect` | `inspect.install(a, opts)` | Provides `Controller`; mirrors state roots, shares the logging ring, and composes overlay/hotkey/frame hooks. Call inside `when ui.CHIIB_INSPECT`. |
| `chiib:inspect/remote` | `remote.install(a, opts)` | Provides `Server`; polls on app tick and wakes through `app.wake`. Android dev builds also announce the bound port/token via logcat tag `Chiib` (`CHIIB_INSPECT {json}`). Requires `inspect.install` first. Call inside `when ui.CHIIB_INSPECT`. |
| `chiib:luau` | `luau.install(a, opts)` | Provides `Runtime` and mounts the default `"app"` namespace from `scripts`/`entry`; callbacks receive `^app.Context`. Helpers: `primary_module`, `render_primary`, `reload_scripts`, `reload_entry_source`. Use `mount_namespace`/`reload_namespace` with `Sandbox` for runtime-mounted modules. |
| `chiib:luau` | `luau.install_remote(a)` | Wires `script.reload` and debug RPCs when both `Runtime` and `remote.Server` services exist. Call inside `when ui.CHIIB_INSPECT`. |

Install order is the dependency order; teardown is automatic reverse order.
Install `logging.install` before `inspect.install` so the Logs tab, overlay, and
remote snapshots share the same ring. Dev-only installers must stay inside
`when ui.CHIIB_INSPECT` so release builds compile out inspector/remote code and
keep zero `inspect::` / `inspect_remote` symbols.

## State ownership

chiib has two app models with one state owner each:

- **Odin apps** own app state in Odin structs registered via `set_state` /
  `state_register_root`; the inspector reads them through `runtime.Type_Info`.
  Services, lifecycle hooks, and dev installers live in `app.Context`.
- **Luau apps** own app state in the script's `init/frame(state)` table with
  `schema` / `migrate` reload semantics (`docs/luau.md`); the Odin entry is a
  thin host that owns only runtime services (logging, VM, inspector/remote).
- **Odin apps embedding Luau** keep script state private to the module and
  exchange operations explicitly via `chiib:plugin` channels or custom procs.
  There is no live shared Odin↔Luau state bridge; choose the app model whose
  owner matches the state, and use `examples/luau_demo` as the embedding
  boundary example.
