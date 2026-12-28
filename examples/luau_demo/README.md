# luau_demo

Hybrid Odin + Luau desktop example rendering an Odin host toolbar alongside an explicitly reloadable `applet.luau` subtree with `chiib:plugin` policy enforcement, `chiib.schema` state preservation across reloads, scope-safe error isolation, and remote `script.reload`. Luau changes are not auto-pushed; use the app's Reload button or push explicitly.

## Prerequisites

Build the static Luau shim once:
```sh
sh scripts/build-luau-shim.sh
```

## Run

```sh
odin run examples/luau_demo -collection:chiib=. -o:none
```

Push edits explicitly from another terminal (add `--watch` only if you want continuous updates):
```sh
chiib push examples/luau_demo/applet.luau
# or, opt-in continuous push while editing:
chiib push examples/luau_demo/applet.luau --watch
```
