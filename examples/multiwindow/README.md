# multiwindow

Multi-window shell example with independently resizable/closable windows, close-veto confirmation modal, Wayland clipboard + `text-input-v3` IME, background thread waking an idle UI via `Shell_Handle.request_frame`, and window backdrop switching (`Opaque` / `Transparent` / `Blur`).

## Run

```sh
odin run examples/multiwindow -collection:chiib=. -o:none
```
