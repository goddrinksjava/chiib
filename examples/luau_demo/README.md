# luau_demo

Hybrid Odin + Luau desktop example rendering an Odin host toolbar alongside a live-reloading `applet.luau` subtree with `chiib:plugin` policy enforcement, `chiib.schema` state preservation across reloads, scope-safe error isolation, and remote `script.reload`.

## Prerequisites

Build the static Luau shim once:
```sh
sh scripts/build-luau-shim.sh
```

## Run

```sh
odin run examples/luau_demo -collection:chiib=. -o:none
```

Push live edits from another terminal:
```sh
chiib-ctl push examples/luau_demo/applet.luau --watch
```
