# luau_demo

Odin desktop example embedding an explicitly reloadable `applet.luau` subtree with `chiib:plugin` policy enforcement, `chiib.schema` state preservation across reloads, scope-safe error isolation, and remote `script.reload`. Odin owns the host toolbar; the applet owns its own state and talks to Odin through `host.greet` and a custom widget proc. Luau changes are not auto-pushed; use the app's Reload button or push explicitly.

Uses `chiib:app` installers for plugin/logging/Luau/inspector/remote services (`docs/app.md`).

## Prerequisites

Build the static Luau shim once:
```sh
sh scripts/build-luau-shim.sh
```

## Run

```sh
# dev build: enables remote script.reload for `chiib push` and the companion
chiib run examples/luau_demo --inspect
# or directly:
odin run examples/luau_demo -collection:chiib=. -define:CHIIB_INSPECT=true -o:none
```

Building without `-define:CHIIB_INSPECT=true` omits the remote inspector server.
Push edits explicitly from another terminal (add `--watch` only if you want continuous updates):
```sh
chiib push examples/luau_demo/applet.luau
# discard preserved state and start from applet defaults:
chiib push examples/luau_demo/applet.luau --fresh
# or, opt-in continuous push while editing:
chiib push examples/luau_demo/applet.luau --watch
```
