# input_studio

Interactive input showcase exercising `widgets.number_input` (fixed-point `i64`, magnetic detents, Alt bypass, pointer lock, custom formatting), Wayland relative pointer lock, `zwp_tablet_manager_v2` pen pressure/tilt sketching, and runtime Vulkan present-mode switching (FIFO / Mailbox / Immediate).

## Run

```sh
odin run examples/input_studio -collection:chiib=. -o:none
```
