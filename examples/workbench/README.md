# workbench

Full desktop IDE/workbench shell with hot-reload support: animated sidebar and bottom drawer with sashes, closable tabs, code editor + find bar, drag-and-drop, system tray / global shortcut / OS color-scheme integration, built-in inspector (F12 by default in dev builds; configurable via `Inspector_Hotkeys`), and the `chiib:http/inspect` Network tab.

## Run

Standalone:
```sh
odin run examples/workbench -collection:chiib=. -define:CHIIB_INSPECT=true -o:none
```

With live DLL hot reload (`chiib-hot` + `chiib-rpc hot reload`):
```sh
chiib run examples/workbench --hot
```
