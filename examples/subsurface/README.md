# subsurface

Wayland subsurface underlay example: a producer thread renders a 60 Hz pattern directly to a Wayland subsurface visible through a rounded UI hole while menus and modals float above it. Includes a UI-stall toggle proving the subsurface keeps presenting independently.

## Run

```sh
odin run examples/subsurface -collection:chiib=. -o:none
```
