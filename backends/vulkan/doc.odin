// chiib:backends/vulkan — Vulkan scene renderer over Wayland surfaces.
//
// Welds render.Cmd records into one offscreen scene target + composite.
// Canvas producers get a concrete Gpu_Canvas (plan §6 resource contract):
// library-owned targets/ring/submission, app-owned pipelines/descriptors.
package vk_backend
