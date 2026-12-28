# Inspector and DevTools Companion

chiib has two inspection hosts that render the **same inspector panel**:

| Host | How data arrives | Use |
|---|---|---|
| In-app overlay (`chiib:inspect.Controller`) | Directly from the target's live `ui.Context` / frame hook | Desktop dev builds, including `chiib-hot` |
| DevTools Companion (`chiib-inspect`) | `snapshot.get` + control RPCs over `chiib:inspect/remote` | Desktop dev builds, Android over `adb forward`, and remote/headless targets |

Both render `inspect_build_workspace` / `inspector_build_overlay` from the same
`Panel_View`: Tree, Box/Details, Profiler/Flame graph, Input/Focus, State diff,
Logs, Capture/Replay, and extension tabs share the same widgets, settings, and
theme. The companion adds its own target picker, session picker, Run/Stop/Detach
and Reload orchestration above the shared panel.

## Direct picking from the running app

Picking does not require frame streaming or coordinate guessing:

1. The companion (or `chiib-rpc pick begin`) calls `control.pick_begin`.
2. The target arms its pick gate and keeps the next pointer/touch press from
   reaching the app (desktop uses the shell frame-hook pick routing; Android
   routes touch/pointer events through the same shell ingress).
3. The target hit-tests the last completed frame tree and reports the picked
   node through `snapshot.get` (`pick.idx`, `pick.key`, `pick.serial`).
4. The companion selects/reveals the node in Tree.

On mobile, arm pick in the companion and tap the phone screen. On desktop, click
the target window. `control.pick_cancel` disarms without picking. The companion
best-effort cancels pick and unfreezes the target when detaching or exiting.

## Capture and replay

The target records a bounded compressed frame ring (configurable via
`capture.config` / `capture.start` / `capture.stop` / `capture.clear`). Each slot
stores timing telemetry, input-event flags, tree/state snapshot, and compressed
frame data. `snapshot.get` advertises slot metadata; `capture.frame` renders a
selected slot on the target using the target's own text atlas and returns
straight sRGB RGBA8 (the companion uploads it as a cached texture).

The companion reuses the overlay's capture timeline/scrubber:
- record/pause, play, step, prev/next input event, speed, zoom, clear;
- target-rendered frame previews for the selected/hovered slot (loaded on demand);
- frame telemetry and input-event chips.

Command-level replay (decoded `CmdList` composited in the target window) remains
available in the desktop overlay; the companion replays rendered frame previews
plus the selected frame's inspection snapshot.

## Remote extensions

Extension UI is split into two sides so it works both locally and remotely:

- **Target provider**: registers a stable extension id, tab metadata, and
  `ext.call` command handlers on `inspect/remote.Server`. Providers are guarded
  by `CHIIB_INSPECT`.
- **Companion view adapter**: a compiled view (same widgets as the overlay)
  that knows how to request/apply provider snapshots and draw the tab. The
  companion keeps an adapter table; advertised extensions without an adapter are
  hidden (still callable via `chiib-rpc ext call`).

Built-in Network extension (`chiib:http/inspect`):

- `attach(&client, &ctrl, ...)` keeps the in-process overlay tab.
- `attach_remote(&client, &server, ...)` hooks the client and advertises the
  `net` provider on a remote Server.
- `attach_remote_bridge(ni, &server)` bridges an existing local Network tab to a
  remote Server (used by `chiib-hot` + workbench).
- The companion ships the Network view adapter; the same `net_draw_tab` /
  `net_draw_settings` rendering runs in both hosts.

Protocol: `ext.list`, `ext.call`, plus extension metadata in `snapshot.get`.

## In-app overlay (`chiib:inspect`)

The overlay is a separate `ui.Context` composited over the target window by
`shell.Frame_Hook.Overlay_Hook`. It provides the full desktop interaction model:
canvas hover/click pick highlighting, freeze/resume, capture/replay with decoded
command lists, settings, and extensions. F12-style overlay inspection is
desktop-only; the Android shell has no overlay UI routing, so mobile uses the
companion + target-side pick/capture runtime.

In app-runtime projects (`docs/app.md`), install the inspector and remote server
from the app setup callback:

```odin
setup :: proc(a: ^app.Context) {
	logging.install(a)
	plug.install(a)
	when ui.CHIIB_INSPECT {
		inspect.install(a, {})
		remote.install(a, {app_name = "my_app", port = 0, dev_mode = true})
	}
	luau.install(a, {...})
	when ui.CHIIB_INSPECT {
		_ = luau.install_remote(a) // script.reload + debug.*
	}
}
```

`port = 0` binds an ephemeral loopback port; desktop discovery files and the
Android logcat announcement let host tools find the actual port automatically.
`inspect.install` mirrors `app.set_state` / `app.state_register_root` roots into
the State tab automatically and shares the `chiib:logging` ring with the Logs
tab and remote snapshots. Low-level `inspect_init` / `inspect_attach` /
`inspect_set_tick_callback` remain available for custom hosts.

### Hotkeys

In dev builds (`CHIIB_INSPECT=true`), unset `Inspector_Hotkeys` fields default
to `F12` (toggle), `Ctrl+Shift+C` (pick), and `Ctrl+Shift+F` (freeze). Opt out
per chord with `disabled = true` or override with an explicit chord:

```odin
inspect.install(a, {
	hotkeys = inspect.Inspector_Hotkeys{
		toggle_inspector = {disabled = true}, // or an explicit chord
	},
})
```

The same options work with low-level `inspect_init`. Release builds
(`CHIIB_INSPECT=false`) leave unset chords unbound. The overlay can always be
controlled with
`chiib-rpc hot inspect <toggle|on|off|freeze|unfreeze|pick|capture>`.

## Dev vs release builds

`CHIIB_INSPECT` is a compile-time define (`#config(CHIIB_INSPECT, false)`):

- **Release default:** plain `odin build` / `chiib build-apk` do not pass it.
  Hosts guard `inspect.install`, `remote.install`, `luau.install_remote`, and
  any low-level inspector bootstrap with `when ui.CHIIB_INSPECT`. Installers
  own the shell hook, tick callback, pick gate, capture, and extension teardown
  so app code only needs the one dev block.
- **Dev runs set it:** `chiib run --inspect` (desktop and Android via
  `scripts/build-android-apk.sh --inspect`), VS Code's
  `chiib.runWithInspector` default, and `chiib-hot` (which also builds loaded
  app DLLs with the define).
- Structured logging lives in `chiib:logging` (`Log_Ring`), so release targets
  do not import/emit `chiib:inspect` for logging. Odin still parses an imported
  package inside a dead `when`, but no dead inspector code is emitted and
  unreferenced package procedures are stripped: release `mobile_demo` and
  `workbench` builds contain zero `inspect::` / `inspect_remote` symbols. To
  avoid importing `inspect` at all, omit the dev-only host bootstrap from a
  release-only entry package.

## CLI equivalents

Everything needed to drive inspection headlessly is in `chiib-rpc`:

```sh
chiib-rpc snapshot [--session <id> | --port <p> --token <t>]
chiib-rpc pick begin|cancel|state | pick <x> <y>
chiib-rpc capture start|stop|clear|info|config [--max-bytes N] [--window-ms N]
chiib-rpc capture frame <slot> --out frame.png [--max-side 640]
chiib-rpc input move|press|release <x> <y> | key <code> | text <s>
chiib-rpc ext list
chiib-rpc ext call <name> <cmd> [arg]
chiib-rpc logs [--limit N] [--tag T] | logs clear
chiib-rpc freeze | unfreeze
```

`chiib` covers project/device workflows (including `chiib stop --pid N`,
`chiib stop --target <serial>`, `chiib run --json` returning the desktop PID,
`chiib debug --inspect`, and `chiib sync-types`).

## Android port discovery

Android dev builds emit a structured record to logcat tag `Chiib` when the
remote server starts:

```text
CHIIB_INSPECT {"app":"my_app","pid":1234,"port":45123,"token":"chiib-dev"}
```

The record carries the actual bound device port, so `port = 0` works on Android
and multiple apps or devices can run without sharing a fixed port. `chiib run
--inspect --target <serial>`, `chiib-inspect` Run, and `chiib-dap --target
<serial>` parse the newest matching record (preferring the launched process
id), establish `adb forward tcp:<host_port> tcp:<device_port>` (reusing `9229`
when free or choosing a free loopback port), and persist a host-side
`chiib-forward-<serial>-<host_port>.json` record under `$XDG_RUNTIME_DIR` (or
`/tmp`). Session discovery probes forward records and `adb forward --list`, so
each forwarded Android instance is addressable as
`inspect:android:<serial>:<host_port>`. If logcat discovery is unavailable, the
conventional fixed port `9229` remains the fallback.

## Mobile workflow

```sh
chiib run examples/mobile_demo --inspect --target <adb_serial>
chiib devtools
```

The companion auto-discovers the forwarded session(s) (or use `chiib android
forward`). Arm Pick in the panel and tap the phone; capture/replay renders
selected frames; Tree/Box/Profile/Input/State/Logs and remote extension tabs
match the desktop panel. For Luau target reloads use
`chiib push [--fresh] <file.luau>`; the companion Reload button is for
`chiib-hot` DLL reloads.
