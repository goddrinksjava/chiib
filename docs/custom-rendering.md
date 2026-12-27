# Custom rendering — canvas contract for app authors

A canvas is a registered texture with a producer. There is no canvas
node type and no universal graphics abstraction: the producer writes
concrete backend code (Vulkan or DX12) with its own pipelines.

Registration (`backends/vulkan.canvas_register`):

- `produce(gpu, user)` — record your scene into `gpu.cmd`. Called on the
  shell thread during frame assembly, only when the canvas is dirty
  (`ui.texture_invalidate`). Command buffer is valid only inside the call.
- `teardown(user)` — destroy *your* pipelines/descriptors/buffers here.
- `depth`, `extra_attachments` (picking/MRT), `(format, primaries, trc)`
  colorimetry (§5 color contract).

Ownership: the library owns targets, ring, submission, and transitions
(entry: attachments in color-attachment optimal; exit: library barriers
to shader-read). You own pipelines, descriptors, buffers, samplers.
Never submit/present; never transition library targets; retain handles
freely but rebuild views/descriptors when `generation` changes.

Unregister drains the GPU, calls your `teardown`, then frees targets —
it returns only when nothing references the canvas.

Acceptance example: `examples/cad_viewport`.
