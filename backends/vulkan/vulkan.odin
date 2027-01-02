package vk_backend

// Vulkan scene renderer over render.Cmd.
//
// Architecture: offscreen linear scene target (R16G16B16A16_SFLOAT)
// -> welded instance replay (rect/text/image/path pipelines, blend
// variants per record) -> composite pass performing the ONE display
// transfer into the swapchain. No vertex input for UI passes
// (instanced quads from SSBOs). Shaders are fixed vocabulary,
// precompiled SPIR-V embedded from shaders/*.spv (shaderbuild tool).
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all Vulkan
// FFI is vendor:vulkan proc pointers resolved at runtime; every
// create/destroy pair is in this file + weld/texture/clip files.
// Failure policy: device-loss / surface-loss are typed Results the
// shell handles (recovery contracts); a malformed CmdList
// skips records (backend.errors), never crashes the host.
//
// v1 simplifications (documented, additive later): swapchain recreated
// on resize (bucketing deferred), whole-buffer SSBO uploads per frame.
// Per-window Swapchain_Target handles and a two-slot
// in-flight command ring (CPU build overlaps GPU execution).

import "core:mem"
import "core:sync"
import "core:dynlib"
import "core:c"
import "core:log"
import "base:runtime"
import vk "vendor:vulkan"
import plat "chiib:platform"
import r "chiib:render"
import img "chiib:images"
import t "chiib:text"

Error :: enum { None, No_Instance, No_Device, No_Surface, Swapchain_Failed, Out_Of_Memory, Device_Lost, Invalid_Shader }

// Present_Mode_Preference selects swapchain presentation pacing.
// Zero value (.Fifo) is optimal for power and frame pacing on both
// Android and desktop; .Mailbox is opt-in low-latency (fallback .FIFO);
// .Immediate requests VK_PRESENT_MODE_IMMEDIATE_KHR for minimal latency
// with tearing (fallback .MAILBOX -> .FIFO).
Present_Mode_Preference :: enum u8 {
	Fifo,
	Mailbox,
	Immediate,
}

// Scene_Format selects the offscreen linear scene target format.
// Zero value (.Auto) uses R8G8B8A8_SRGB (4 B/px, linear-blended via
// hardware sRGB ROP/sampling) for windowed targets and R16G16B16A16_SFLOAT
// (8 B/px) for headless targets. Apps needing HDR opt into .Rgba16_Float.
Scene_Format :: enum u8 {
	Auto,
	Rgba8_Srgb,
	Rgba16_Float,
}

// Device_Config configures Vulkan instance and device negotiation.
// Zero fields select the defaults: Vulkan 1.2 floor, highest version
// supported by both loader and device, FIFO present mode, Auto scene
// format, no extra extensions/features.
Device_Config :: struct {
	enable_validation:     bool,
	present_mode:          Present_Mode_Preference,
	scene_format:          Scene_Format,
	min_api_version:       u32, // 0 -> 1.3 on Android, 1.2 on desktop
	max_api_version:       u32, // 0 -> highest supported by loader
	extra_instance_exts:   []cstring,
	extra_device_exts:     []cstring,
	extra_device_features: rawptr, // optional pNext chain head
	extra_features10:      vk.PhysicalDeviceFeatures,
}

// VULKAN_LIB_NAME is the WSI loader soname per platform: Android exposes
// only libvulkan.so (the .so.1 alias is absent from the linker namespace).
when ODIN_PLATFORM_SUBTARGET == .Android {
	VULKAN_LIB_NAME :: "libvulkan.so"
} else {
	VULKAN_LIB_NAME :: "libvulkan.so.1"
}

// Bindless texture array capacity is device-driven: Backend.tex_limit is the
// device's sampled-image limit (no engine cap) and Backend.tex_capacity is
// the lazily grown descriptor-set capacity. The last descriptor slot is
// reserved for the dummy image, so usable indices are [0, tex_capacity - 1).

MAX_IN_FLIGHT :: 2

// Target_Handle identifies one window's surface/swapchain state in
// Backend.targets; dead handles stay index-stable and are never reused.
Target_Handle :: distinct i32
INVALID_TARGET :: Target_Handle(-1)

// Swapchain_Target is the recreatable per-window GPU state:
// surface, swapchain, views/images/framebuffers, composite pass, and
// per-slot presentation semaphores. Owned by Backend; attach creates
// one, detach destroys it (GPU state always before the OS window).
Swapchain_Target :: struct {
	alive:           bool,
	surface:         vk.SurfaceKHR,
	swapchain:       vk.SwapchainKHR,
	swap_fmt:        vk.Format,
	swap_extent:     vk.Extent2D, // identity-orientation swapchain extent
	logical_w:       i32, // current display/UI orientation width (may differ from swap_extent)
	logical_h:       i32, // current display/UI orientation height
	pre_transform:   vk.SurfaceTransformFlagsKHR, // currentTransform (pre-rotation contract)
	composite_alpha: vk.CompositeAlphaFlagsKHR,
	prefer_transparent: bool,
	swap_views:      [dynamic]vk.ImageView,
	swap_images:     [dynamic]vk.Image,
	swap_fbs:        [dynamic]vk.Framebuffer,
	present_mode:    vk.PresentModeKHR,
	swap_is_srgb_fmt: bool, // hardware encodes; composite skips its encode
	transparent:     bool, // alpha compositing active (PRE_MULTIPLIED or translucent INHERIT)
	opaque_clear:    bool, // layer 0 clears to opaque black on .Opaque windows
	comp_pass:         vk.RenderPass,
	comp_pass_partial: vk.RenderPass,
	sem_image_avail:   [MAX_IN_FLIGHT]vk.Semaphore,
	sem_render_done:   [dynamic]vk.Semaphore, // indexed by swap_idx (len == len(swap_images))
	// Per-target offscreen linear scene target (avoids multi-window resize thrashing).
	scene:             Vk_Image,
	scene_fb:          vk.Framebuffer,
	scene_w:           i32,
	scene_h:           i32,
	comp_set:          vk.DescriptorSet,
	comp_pool:         vk.DescriptorPool,
	last_slot:         int, // -1 if never submitted
	dirty:             r.Dirty_Grid,
	swap_last_seq:     [dynamic]u64,
	scene_initialized: bool,
}

Retire_Kind :: enum u8 { Buffer, Image, Framebuffer, Tex_Slot, User }

// Retire_Release_Proc is invoked once a retired image is safe to destroy
// (after the GPU fence of its last frame completes), releasing any
// caller-owned external resource (e.g. an AImage keeping an AHB alive).
Retire_Release_Proc :: #type proc(user: rawptr)

Retire_Entry :: struct {
	serial:       u64,
	kind:         Retire_Kind,
	buf:          Vk_Buffer,
	img:          Vk_Image,
	fb:           vk.Framebuffer,
	tex_slot:     u32,
	release_user: rawptr,
	release_proc: Retire_Release_Proc,
}

Backend :: struct {
	allocator: mem.Allocator,
	disp:      Vk_Dispatch,
	instance:  vk.Instance,
	physical:         vk.PhysicalDevice,
	mem_props:        vk.PhysicalDeviceMemoryProperties,
	mem_props_cached: bool,
	device:    vk.Device,
	queue:     vk.Queue,
	sub_queue: vk.Queue, // child subsurface queue (second queue when available)
	sub_queue_shared: bool, // sub_queue aliases queue; queue_mutex guards both
	queue_mutex: sync.Mutex,
	sub_queue_mutex: sync.Mutex,
	qfamily:   u32,
	api_version:           u32, // negotiated min(instance, physical)
	device_name:           [256]u8, // physical device name (NUL-free prefix)
	device_name_len:       int,
	has_dynamic_rendering: bool,
	has_synchronization2:  bool,
	has_anisotropy:        bool,
	has_dual_src_blend:    bool,
	has_update_after_bind: bool,
	has_variable_descriptor_count: bool, // descriptorBindingVariableDescriptorCount supported
	has_ahb_import:        bool, // Android AHB external-memory import enabled
	has_queue_family_foreign: bool, // VK_EXT_queue_family_foreign enabled for AHB acquire
	has_ycbcr:             bool, // samplerYcbcrConversion feature enabled
	has_incremental_present: bool, // VK_KHR_incremental_present enabled
	present_mode:          Present_Mode_Preference,
	scene_fmt:             vk.Format, // offscreen scene / layer / scratch format
	hash_skip_disabled:    bool, // debug toggle: disable whole-frame hash skip
	partial_redraw_disabled: bool, // debug toggle: disable partial dirty-rect redraw
	glyph_atlas_epoch:     u64,  // bumped whenever glyph atlas pixels are uploaded/reset
	frames_skipped:        u64,
	frames_partial:        u64,
	frames_full:           u64,
	tex_limit:             u32, // device-derived array slot ceiling (incl. reserved dummy slot)
	tex_capacity:          u32, // current descriptor-set slots (incl. reserved dummy slot)

	targets:        [dynamic]Swapchain_Target,
	sub_targets:    [dynamic]Subsurface_Target,
	default_target: Target_Handle,
	frame_slot:     int,
	cmd_pools:      [MAX_IN_FLIGHT]vk.CommandPool,
	cmd_bufs:       [MAX_IN_FLIGHT]vk.CommandBuffer,
	fences:         [MAX_IN_FLIGHT]vk.Fence,

	scene:     Vk_Image, // offscreen linear target (layer stack base)
	scene_w:   i32,
	scene_h:   i32,
	layers:    [dynamic]Vk_Image, // extra layer targets (lazy, allocated on first set_layer)
	layer_views: [dynamic]vk.ImageView,

	// descriptor infrastructure (growable pool list; inst_sets[2] owns the
	// dedicated texture-array pool so its capacity can grow independently)
	desc_pool:     vk.DescriptorPool,
	desc_pools:    [dynamic]vk.DescriptorPool,
	tex_desc_pool: vk.DescriptorPool,
	desc_layouts: [4]vk.DescriptorSetLayout, // rect, text, image, path
	comp_layout:  vk.DescriptorSetLayout,
	inst_sets:    [4]vk.DescriptorSet, // persistent per-tag sets
	inst_written: [4]vk.Buffer,
	// per-slot effect/custom descriptor infrastructure
	effect_layout:      vk.DescriptorSetLayout,
	effect_pipe_layout: vk.PipelineLayout,
	ycbcr_frag:         vk.ShaderModule,
	ycbcr_sigs:         [dynamic]Ycbcr_Sig,
	grad_sets:          [MAX_IN_FLIGHT]vk.DescriptorSet,
	blur1_sets:         [MAX_IN_FLIGHT]vk.DescriptorSet,
	blur2_sets:         [MAX_IN_FLIGHT]vk.DescriptorSet,
	effect_sets_dirty:  [MAX_IN_FLIGHT]bool,
	effect_ubo_buf:     [MAX_IN_FLIGHT]Vk_Buffer,
	grad_ubo_buf:       [MAX_IN_FLIGHT]Vk_Buffer,
	custom_ubo_buf:     [MAX_IN_FLIGHT]Vk_Buffer,
	snapshot:           Vk_Image,
	blur_tmp:           Vk_Image,
	blur_tmp_fb:        vk.Framebuffer,
	blur_pass:          vk.RenderPass,
	snapshot_inited:    bool,
	custom_shaders:     [dynamic]Custom_Shader_Entry,
	next_custom_id:     u32,
	bake_effect_heads:  [dynamic]Effect_Head_UBO,
	bake_grads:         [dynamic]Grad_UBO,
	effect_runs:        [dynamic]Effect_Run,
	scene_pass:               vk.RenderPass, // load pass (initial COLOR_ATTACHMENT_OPTIMAL)
	scene_pass_clear:         vk.RenderPass, // clear pass for first use of a target (initial UNDEFINED)
	scene_pass_partial_clear: vk.RenderPass, // partial clear pass (initial SHADER_READ_ONLY_OPTIMAL)
	debug_messenger:    vk.DebugUtilsMessengerEXT,
	logger:             log.Logger,
	validation_enabled: bool,
	validation_errors:  u64,
	validation_warnings: u32,
	clip_pass:          vk.RenderPass,
	clip_fb:            vk.Framebuffer,
	pipe_layouts:       [4]vk.PipelineLayout,
	comp_pipe_layout:   vk.PipelineLayout,
	frame_serial:       u64,
	slot_serials:       [MAX_IN_FLIGHT]u64,
	slot_done_serials:  [MAX_IN_FLIGHT]u64,
	retire_queue:       [dynamic]Retire_Entry,
	bake_rects:         [dynamic]Rect_Inst,
	bake_texts:         [dynamic]Text_Inst,
	bake_images:        [dynamic]Image_Inst,
	bake_path_verts:    [dynamic]Path_Vert,
	bake_path_batches:  [dynamic]Path_Batch,
	path_batch_ranges:  [dynamic]Path_Draw_Range,
	path_batch_buf:     [MAX_IN_FLIGHT]Vk_Buffer,
	submit_cleared:     [dynamic]bool,
	tess_scratch:       Tess_Scratch,
	tess_cache:         Tess_Cache,
	draw_runs:          [dynamic]Draw_Run,
	scene_fb:           vk.Framebuffer,
	scene_fb_w:         i32,
	scene_fb_h:         i32,
	layer_fbs:          [dynamic]vk.Framebuffer,
	clip_bakes:         [dynamic]Clip_Bake_Entry,
	clip_regions:       [dynamic]Clip_Region_Entry,
	pending_path_clips: [dynamic]Pending_Path_Clip,
	bake_clip_verts:    [dynamic]Path_Vert,
	bake_clip_batches:  [dynamic]Path_Batch,
	clip_path_buf:      [MAX_IN_FLIGHT]Vk_Buffer,
	clip_batch_buf:     [MAX_IN_FLIGHT]Vk_Buffer,
	clip_dummy_set:     vk.DescriptorSet,
	comp_set:           vk.DescriptorSet,
	blit_sets:          [dynamic]vk.DescriptorSet,
	desc_dirty:         bool,
	sampler_variants:   [6]vk.Sampler,
	dummy_img:          Vk_Image,

	// per-slot instance/vertex buffers (grown geometrically, capacity retained)
	inst_bufs: [MAX_IN_FLIGHT][4]Vk_Buffer, // rect, text, image, path (vertices)
	staging: Vk_Buffer, // persistent host-visible staging ring (TRANSFER_SRC)
	staging_ptr: rawptr,
	staging_slot: int, // writer slot (staging is partitioned MAX_IN_FLIGHT ways)
	staging_used: int,
	staging_pending: [dynamic]Pending_Copy,

	pipes: [dynamic]Pipe_Entry,
	shaders: [6]vk.ShaderModule, // rect.v, rect.f, text.v, text.f, image.v+f (path+comp below)
	path_vert: vk.ShaderModule,
	path_frag: vk.ShaderModule,
	comp_vert: vk.ShaderModule,
	comp_frag: vk.ShaderModule,
	blit_pipe_shader: vk.ShaderModule, // reuse comp shaders for layer blits
	effect_vert: vk.ShaderModule,
	grad_frag:   vk.ShaderModule,
	blur_frag:   vk.ShaderModule,

	// synchronous helper command buffer (uploads/readback, waits idle)
	temp_pool: vk.CommandPool,
	temp_buf: vk.CommandBuffer,

	texs: [dynamic]Tex_Entry, // registry by idx (gen-checked)
	free_list: [dynamic]u32,
	tex_bytes_used: int,
	canvases: [dynamic]Canvas_Entry,

	glyph_alpha_img: Vk_Image,
	glyph_color_img: Vk_Image,
	clip_atlas_img: Vk_Image,
	glyph_uploaded_count: int,
	glyph_up_y: i32,
	glyph_alpha_row_y: i32,
	glyph_color_up_y: i32,
	glyph_color_row_y: i32,
	glyph_alpha_reset_gen: u64,
	glyph_color_reset_gen: u64,
	glyph_atlas_w: i32,
	glyph_atlas_h: i32,

	clip_atlas: Vk_Image,
	// clip atlas row packer state
	clip_cursor_x: i32,
	clip_cursor_y: i32,
	clip_row_h: i32,

	errors: u64,
	tex_miss: u64,
	clip_miss: u64,
}

Pipe_Key :: struct { tag: u8, blend: u8, aliased: bool, srgb_out: bool, rp: vk.RenderPass, fmt: vk.Format, aux: u32 }
Pipe_Entry :: struct { key: Pipe_Key, pipe: vk.Pipeline }

Pending_Kind :: enum { Buffer, Image_GENERAL, Image_Mip, Image_Streaming }
Pending_Copy :: struct {
	kind:         Pending_Kind,
	src_off:      int,
	dst_buffer:   vk.Buffer,
	dst_off:      int,
	dst_size:     int,
	image:        vk.Image,
	region:       vk.BufferImageCopy,
}

Vk_Image :: struct {
	img: vk.Image,
	mem: vk.DeviceMemory,
	view: vk.ImageView,
	w, h: i32,
	format: vk.Format,
}

Vk_Buffer :: struct {
	buf: vk.Buffer,
	mem: vk.DeviceMemory,
	cap: int, // bytes
}

// Ext_Cache_Entry is one imported external AHardwareBuffer VkImage,
// cached by AHardwareBuffer pointer across frames because AImageReader
// recycles a small fixed pool of buffer handles.
Ext_Cache_Entry :: struct {
	ahb:       rawptr,
	sig:       i32,
	image:     Vk_Image,
	last_used: u64,
}

Tex_Entry :: struct {
	chain: img.Mip_Chain,
	gpu_bytes: int, // uploaded GPU byte estimate (chain.data freed after upload)
	image: Vk_Image,
	levels: [dynamic]Vk_Image, // per-mip images (level 0 = converted base)
	gen: u32,
	samplers: [6]vk.Sampler, // (address x filter) variants, created on first use
	alive: bool,
	is_canvas: bool, // entry backed by a Canvas_Entry target
	is_streaming: bool, // 1-mip level-0 texture updated per frame
	is_external: bool, // external-YCbCr AHardwareBuffer texture
	ext_sig: i32,
	ext_trc: img.Trc,
	ext_primaries: img.Primaries,
	ext_desc: [MAX_IN_FLIGHT]vk.DescriptorSet,
	ext_pool: [MAX_IN_FLIGHT]vk.DescriptorPool,
	ext_cache: [dynamic]Ext_Cache_Entry, // external AHB VkImage cache by ahb pointer
	canvas_idx: i32,
	pending_pixels: []byte, // streaming host-side next-frame RGBA16F
	upload_dirty: bool, // streaming: pending_pixels awaits in-frame upload
	content_epoch: u64, // bumped on any in-place pixel/canvas/AHB content update
}

max_dim :: proc(b: ^Backend) -> i32 {
	// backend capability: queried properties, clamped shell-side
	return 8192
}

// max_user_textures is the usable registry capacity: the descriptor array
// reserves its last slot for the dummy fallback image.
max_user_textures :: proc(b: ^Backend) -> u32 {
	if b == nil || b.tex_capacity <= 1 { return 0 }
	return b.tex_capacity - 1
}

// dummy_tex_slot is the reserved descriptor array slot bound to the dummy image.
dummy_tex_slot :: proc(b: ^Backend) -> u32 {
	if b == nil || b.tex_capacity == 0 { return 0 }
	return b.tex_capacity - 1
}

// texture_variable_count_enabled reports whether the texture descriptor set
// uses a variable descriptor count (UAB device with the indexing feature).
texture_variable_count_enabled :: proc(b: ^Backend) -> bool {
	return b != nil && b.has_update_after_bind && b.has_variable_descriptor_count
}

// device_name returns the selected physical device's name (empty before
// device creation).
device_name :: proc(b: ^Backend) -> string {
	if b == nil || b.device_name_len <= 0 { return "" }
	return string(b.device_name[:b.device_name_len])
}

// tex_limit_for_device returns the device's per-stage sampled-image limit.
// Update-after-bind uses the update-after-bind limit without an engine cap.
// MAX_TEX_DESCRIPTORS caps VkDescriptorSetLayoutBinding.descriptorCount for the
// bindless sampled-image array. Desktop drivers (e.g. Intel ANV) can report
// 200M+ theoretical descriptors; passing that raw limit into
// vkCreateDescriptorSetLayout causes multi-GB allocation/OOM during uncached
// pipeline compilation. Variable-count devices still start at tex_capacity = 2
// and grow geometrically up to min(device_limit - 1, MAX_TEX_DESCRIPTORS).
MAX_TEX_DESCRIPTORS :: u32(65536)

tex_limit_for_device :: proc(uab: bool, normal_limit, uab_limit: u32) -> u32 {
	return uab ? uab_limit : normal_limit
}

// tex_array_limit_for_device is the usable bindless array slot ceiling
// (including the reserved dummy slot) from the device's sampled-image limits.
// It caps by both the per-stage and descriptor-set limits, reserves one
// sampled-image slot for binding 0 (the combined clip/dummy sampler), and
// clamps to MAX_TEX_DESCRIPTORS so huge driver limits cannot blow up
// descriptor-layout compilation.
tex_array_limit_for_device :: proc(
	uab: bool,
	per_stage_normal, per_stage_uab: u32,
	set_normal, set_uab: u32,
) -> u32 {
	limit := tex_limit_for_device(uab, per_stage_normal, per_stage_uab)
	set_limit := uab ? set_uab : set_normal
	if set_limit > 0 && (limit == 0 || set_limit < limit) { limit = set_limit }
	if limit <= 1 { return 0 }
	return min(limit - 1, MAX_TEX_DESCRIPTORS)
}

// --- device creation -------------------------------------------------------

debug_utils_callback :: proc "c" (severity: vk.DebugUtilsMessageSeverityFlagsEXT, types: vk.DebugUtilsMessageTypeFlagsEXT, data: ^vk.DebugUtilsMessengerCallbackDataEXT, user: rawptr) -> b32 {
	context = runtime.default_context()
	_ = types
	b := cast(^Backend)user
	if b != nil {
		context.logger = b.logger
	}
	if data != nil && data.pMessage != nil {
		msg := cstring(data.pMessage)
		if .ERROR in severity {
			log.errorf("[chiib/vulkan] validation: %s", msg)
			if b != nil { b.validation_errors += 1 }
		} else if .WARNING in severity {
			log.warnf("[chiib/vulkan] validation: %s", msg)
			if b != nil { b.validation_warnings += 1 }
		}
	}
	return false
}

device_create :: proc(b: ^Backend, allocator: mem.Allocator, with_surface: bool, enable_validation := false) -> Error {
	return device_create_with_config(b, allocator, with_surface, Device_Config{enable_validation = enable_validation})
}

@(private = "file")
ext_append_unique :: proc(exts: ^[dynamic]cstring, name: cstring) {
	for e in exts {
		if string(e) == string(name) { return }
	}
	append(exts, name)
}

@(private = "file")
ext_name_matches :: proc(name: []u8, want: string) -> bool {
	if len(name) <= len(want) { return false }
	for i in 0..<len(want) {
		if name[i] != want[i] { return false }
	}
	return name[len(want)] == 0
}

device_create_with_config :: proc(b: ^Backend, allocator: mem.Allocator, with_surface: bool, cfg: Device_Config) -> Error {
	b.allocator = allocator
	b.present_mode = cfg.present_mode
	b.scene_fmt = choose_scene_format(cfg.scene_format, with_surface)
	b.validation_enabled = false
	b.api_version = 0
	b.has_dynamic_rendering = false
	b.has_synchronization2 = false
	b.has_anisotropy = false
	b.has_dual_src_blend = false
	b.has_update_after_bind = false
	b.has_variable_descriptor_count = false
	b.has_ahb_import = false
	b.has_queue_family_foreign = false
	b.has_ycbcr = false
	b.ycbcr_frag = 0
	b.ycbcr_sigs = {}
	b.tex_limit = 0
	b.tex_capacity = 0
	b.tex_desc_pool = 0
	b.default_target = INVALID_TARGET
	b.frame_slot = 0
	b.targets.allocator = allocator
	b.sub_targets.allocator = allocator
	{
		lib, loaded := dynlib.load_library(VULKAN_LIB_NAME)
		if !loaded { return .No_Instance }
		gipa, found := dynlib.symbol_address(lib, "vkGetInstanceProcAddr")
		if !found || gipa == nil { return .No_Instance }
		vk_dispatch_load_global(&b.disp, cast(vk.ProcGetInstanceProcAddr)gipa)
	}
	min_ver: u32 = vk.API_VERSION_1_2
	when ODIN_PLATFORM_SUBTARGET == .Android { min_ver = vk.API_VERSION_1_3 }
	if cfg.min_api_version != 0 { min_ver = cfg.min_api_version }
	loader_ver: u32 = vk.API_VERSION_1_0
	if b.disp.EnumerateInstanceVersion != nil {
		if b.disp.EnumerateInstanceVersion(&loader_ver) != .SUCCESS {
			loader_ver = vk.API_VERSION_1_0
		}
	}
	instance_ver := loader_ver
	if cfg.max_api_version != 0 && cfg.max_api_version < instance_ver {
		instance_ver = cfg.max_api_version
	}
	if instance_ver < min_ver { return .No_Instance }
	app_info := vk.ApplicationInfo{
		sType = .APPLICATION_INFO,
		pApplicationName = "chiib",
		applicationVersion = vk.MAKE_API_VERSION(0, 1, 0, 0),
		pEngineName = "chiib",
		engineVersion = vk.MAKE_API_VERSION(0, 1, 0, 0),
		apiVersion = instance_ver,
	}
	layer_name: cstring = "VK_LAYER_KHRONOS_validation"
	use_layer := false
	if cfg.enable_validation {
		lc: u32 = 0
		if b.disp.EnumerateInstanceLayerProperties(&lc, nil) == .SUCCESS && lc > 0 {
			layers := make([]vk.LayerProperties, int(lc), b.allocator)
			defer delete(layers, b.allocator)
			if b.disp.EnumerateInstanceLayerProperties(&lc, raw_data(layers)) == .SUCCESS {
				for i in 0..<int(min(lc, u32(len(layers)))) {
					nm := string(layers[i].layerName[:])
					// layerName is NUL-terminated
					at := 0
					for at < len(nm) && nm[at] != 0 { at += 1 }
					if nm[:at] == string(layer_name) { use_layer = true; break }
				}
			}
		}
	}
	iexts := make([dynamic]cstring, 0, 3 + len(cfg.extra_instance_exts), b.allocator)
	defer delete(iexts)
	ext_append_unique(&iexts, vk.KHR_SURFACE_EXTENSION_NAME)
	if with_surface {
		when ODIN_PLATFORM_SUBTARGET == .Android {
			ext_append_unique(&iexts, vk.KHR_ANDROID_SURFACE_EXTENSION_NAME)
		} else {
			ext_append_unique(&iexts, vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME)
		}
	}
	if use_layer { ext_append_unique(&iexts, "VK_EXT_debug_utils") }
	for e in cfg.extra_instance_exts { ext_append_unique(&iexts, e) }
	ci := vk.InstanceCreateInfo{
		sType = .INSTANCE_CREATE_INFO,
		pApplicationInfo = &app_info,
		enabledExtensionCount = u32(len(iexts)),
		ppEnabledExtensionNames = raw_data(iexts),
	}
	if use_layer {
		ci.enabledLayerCount = 1
		ci.ppEnabledLayerNames = &layer_name
	}
	if res := b.disp.CreateInstance(&ci, nil, &b.instance); res != .SUCCESS {
		return .No_Instance
	}
	b.validation_enabled = use_layer
	b.logger = context.logger
	vk_dispatch_load_instance(&b.disp, b.instance)
	if use_layer && b.disp.CreateDebugUtilsMessengerEXT != nil {
		mci := vk.DebugUtilsMessengerCreateInfoEXT{
			sType = .DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
			messageSeverity = {.WARNING, .ERROR},
			messageType = {.GENERAL, .VALIDATION, .PERFORMANCE},
			pfnUserCallback = debug_utils_callback,
		pUserData = b,
		}
		if b.disp.CreateDebugUtilsMessengerEXT(b.instance, &mci, nil, &b.debug_messenger) != .SUCCESS {
			b.debug_messenger = 0
		}
	}

	pds := make([]vk.PhysicalDevice, 16, b.allocator)
	defer delete(pds, b.allocator)
	n: u32 = 16
	enum_res := b.disp.EnumeratePhysicalDevices(b.instance, &n, raw_data(pds))
	if (enum_res != .SUCCESS && enum_res != .INCOMPLETE) || n == 0 {
		return .No_Device
	}
	best: vk.PhysicalDevice
	best_props: vk.PhysicalDeviceProperties
	best_gfx: u32 = 0xFFFFFFFF
	best_di: vk.PhysicalDeviceDescriptorIndexingFeatures
	best_vk13: vk.PhysicalDeviceVulkan13Features
	best_aniso := false
	best_dual_src := false
	best_uab := false
	best_var_count := false
	best_ycbcr := false
	best_tex_limit: u32 = 0
	best_qcount: u32 = 1
	best_score: i64 = -1
	for i in 0..<int(n) {
		pd := pds[i]
		props: vk.PhysicalDeviceProperties
		b.disp.GetPhysicalDeviceProperties(pd, &props)
		if min(instance_ver, props.apiVersion) < min_ver { continue }
		fc: u32 = 0
		b.disp.GetPhysicalDeviceQueueFamilyProperties(pd, &fc, nil)
		if fc == 0 { continue }
		fams := make([]vk.QueueFamilyProperties, int(fc), b.allocator)
		b.disp.GetPhysicalDeviceQueueFamilyProperties(pd, &fc, raw_data(fams))
		cand_gfx: u32 = 0xFFFFFFFF
		cand_qcount: u32 = 1
		for fi in 0..<int(fc) {
			if fams[fi].queueFlags & {.GRAPHICS} != {} {
				cand_gfx = u32(fi)
				cand_qcount = max(fams[fi].queueCount, 1)
				break
			}
		}
		delete(fams, b.allocator)
		if cand_gfx == 0xFFFFFFFF { continue }
		di_c := vk.PhysicalDeviceDescriptorIndexingFeatures{sType = .PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_FEATURES}
		vk13_c := vk.PhysicalDeviceVulkan13Features{sType = .PHYSICAL_DEVICE_VULKAN_1_3_FEATURES}
		ycbcr_c := vk.PhysicalDeviceSamplerYcbcrConversionFeatures{sType = .PHYSICAL_DEVICE_SAMPLER_YCBCR_CONVERSION_FEATURES}
		tiers_c := vk.PhysicalDeviceFeatures2{sType = .PHYSICAL_DEVICE_FEATURES_2, pNext = &di_c}
		if min(instance_ver, props.apiVersion) >= vk.API_VERSION_1_3 {
			di_c.pNext = &vk13_c
			vk13_c.pNext = &ycbcr_c
		} else {
			di_c.pNext = &ycbcr_c
		}
		b.disp.GetPhysicalDeviceFeatures2(pd, &tiers_c)
		if !di_c.descriptorBindingPartiallyBound || !di_c.runtimeDescriptorArray { continue }
		di_props := vk.PhysicalDeviceDescriptorIndexingProperties{
			sType = .PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_PROPERTIES,
		}
		have_di_props := false
		if b.disp.GetPhysicalDeviceProperties2 != nil {
			props2 := vk.PhysicalDeviceProperties2{
				sType = .PHYSICAL_DEVICE_PROPERTIES_2,
				pNext = &di_props,
			}
			b.disp.GetPhysicalDeviceProperties2(pd, &props2)
			have_di_props = true
		}
		cand_uab := bool(di_c.descriptorBindingSampledImageUpdateAfterBind) &&
			have_di_props && di_props.maxPerStageDescriptorUpdateAfterBindSampledImages > 0
		cand_var_count := bool(di_c.descriptorBindingVariableDescriptorCount)
		cand_limit := tex_array_limit_for_device(cand_uab,
			props.limits.maxPerStageDescriptorSampledImages,
			di_props.maxPerStageDescriptorUpdateAfterBindSampledImages,
			props.limits.maxDescriptorSetSampledImages,
			di_props.maxDescriptorSetUpdateAfterBindSampledImages)
		if cand_limit < 2 { continue }
		score: i64 = 0
		#partial switch props.deviceType {
		case .DISCRETE_GPU: score = 100
		case .INTEGRATED_GPU: score = 50
		case .VIRTUAL_GPU: score = 10
		case .CPU: score = 1
		case: score = 0
		}
		if score > best_score {
			best_score = score
			best = pd
			best_props = props
			best_gfx = cand_gfx
			best_di = di_c
			best_vk13 = vk13_c
			best_aniso = bool(tiers_c.features.samplerAnisotropy)
			best_dual_src = bool(tiers_c.features.dualSrcBlend)
			best_uab = cand_uab
			best_var_count = cand_var_count
			best_ycbcr = bool(ycbcr_c.samplerYcbcrConversion)
			best_tex_limit = cand_limit
			best_qcount = cand_qcount
		}
	}
	if best == nil {
		log.errorf("[chiib/vk] no suitable physical device (enumerated %d, min_ver=0x%x)", n, min_ver)
		return .No_Device
	}
	b.physical = best
	b.api_version = min(instance_ver, best_props.apiVersion)
	b.device_name_len = 0
	for i in 0..<len(best_props.deviceName) {
		if best_props.deviceName[i] == 0 { break }
		b.device_name[i] = best_props.deviceName[i]
		b.device_name_len = i + 1
	}
	b.qfamily = best_gfx
	b.has_anisotropy = best_aniso
	b.has_dual_src_blend = best_dual_src
	b.has_update_after_bind = best_uab
	b.has_variable_descriptor_count = best_var_count
	b.has_ycbcr = best_ycbcr
	b.tex_limit = best_tex_limit
	b.tex_capacity = best_uab && best_var_count ? 2 : best_tex_limit
	has_ahb_ext := false
	has_qff_ext := false
	has_inc_present := false
	if b.disp.EnumerateDeviceExtensionProperties != nil {
		n_ext: u32 = 0
		if b.disp.EnumerateDeviceExtensionProperties(best, nil, &n_ext, nil) == .SUCCESS && n_ext > 0 {
			exts := make([]vk.ExtensionProperties, int(n_ext), b.allocator)
			defer delete(exts, b.allocator)
			if b.disp.EnumerateDeviceExtensionProperties(best, nil, &n_ext, raw_data(exts)) == .SUCCESS {
				want_inc := vk.KHR_INCREMENTAL_PRESENT_EXTENSION_NAME
				for i in 0..<len(exts) {
					e := &exts[i]
					if ext_name_matches(e.extensionName[:], want_inc) { has_inc_present = true }
					when ODIN_PLATFORM_SUBTARGET == .Android {
						if ext_name_matches(e.extensionName[:], KHR_ANDROID_AHB_EXTENSION_NAME) { has_ahb_ext = true }
						if ext_name_matches(e.extensionName[:], vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME) { has_qff_ext = true }
					}
				}
			}
		}
	}
	b.has_incremental_present = has_inc_present
	b.has_ahb_import = has_ahb_ext && best_ycbcr
	b.has_queue_family_foreign = has_ahb_ext && has_qff_ext && best_ycbcr
	gfx := best_gfx
	di := best_di
	vk13 := best_vk13
	if b.api_version >= vk.API_VERSION_1_3 {
		b.has_dynamic_rendering = bool(vk13.dynamicRendering)
		b.has_synchronization2 = bool(vk13.synchronization2)
	}

	prios := [2]f32{1.0, 1.0}
	qcount: u32 = best_qcount >= 2 ? 2 : 1
	qci := vk.DeviceQueueCreateInfo{sType = .DEVICE_QUEUE_CREATE_INFO, queueFamilyIndex = gfx, queueCount = qcount, pQueuePriorities = &prios[0]}
	// VK_KHR_surface / VK_KHR_wayland_surface are instance-level only;
	// enabling them on the device is ERROR_EXTENSION_NOT_PRESENT.
	dexts := make([dynamic]cstring, 0, 1 + len(cfg.extra_device_exts), b.allocator)
	defer delete(dexts)
	ext_append_unique(&dexts, vk.KHR_SWAPCHAIN_EXTENSION_NAME)
	if b.has_incremental_present { ext_append_unique(&dexts, vk.KHR_INCREMENTAL_PRESENT_EXTENSION_NAME) }
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if b.has_ahb_import { ext_append_unique(&dexts, KHR_ANDROID_AHB_EXTENSION_NAME) }
		if b.has_queue_family_foreign { ext_append_unique(&dexts, vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME) }
	}
	for e in cfg.extra_device_exts { ext_append_unique(&dexts, e) }
	feats := cfg.extra_features10
	if b.has_anisotropy { feats.samplerAnisotropy = true }
	if b.has_dual_src_blend { feats.dualSrcBlend = true }
	di2 := vk.PhysicalDeviceDescriptorIndexingFeatures{
		sType = .PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_FEATURES,
		runtimeDescriptorArray = true,
		descriptorBindingPartiallyBound = true,
		descriptorBindingSampledImageUpdateAfterBind = b32(b.has_update_after_bind),
		descriptorBindingVariableDescriptorCount = b32(b.has_update_after_bind && b.has_variable_descriptor_count),
		shaderSampledImageArrayNonUniformIndexing = di.shaderSampledImageArrayNonUniformIndexing,
	}
	vk13_enable := vk.PhysicalDeviceVulkan13Features{
		sType = .PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
		dynamicRendering = b32(b.has_dynamic_rendering),
		synchronization2 = b32(b.has_synchronization2),
	}
	ycbcr_enable := vk.PhysicalDeviceSamplerYcbcrConversionFeatures{
		sType = .PHYSICAL_DEVICE_SAMPLER_YCBCR_CONVERSION_FEATURES,
		samplerYcbcrConversion = b32(b.has_ycbcr),
		pNext = cfg.extra_device_features,
	}
	if b.api_version >= vk.API_VERSION_1_3 {
		di2.pNext = &vk13_enable
		vk13_enable.pNext = &ycbcr_enable
	} else {
		di2.pNext = &ycbcr_enable
	}
	dci := vk.DeviceCreateInfo{
		sType = .DEVICE_CREATE_INFO,
		pNext = &di2,
		queueCreateInfoCount = 1,
		pQueueCreateInfos = &qci,
		pEnabledFeatures = &feats,
		enabledExtensionCount = u32(len(dexts)),
		ppEnabledExtensionNames = raw_data(dexts),
	}
	if res := b.disp.CreateDevice(best, &dci, nil, &b.device); res != .SUCCESS {
		log.errorf("[chiib/vk] vkCreateDevice failed: %v (exts=%d)", res, len(dexts))
		return .No_Device
	}
	vk_dispatch_load_device(&b.disp, b.device)
	b.disp.GetDeviceQueue(b.device, gfx, 0, &b.queue)
	if qcount >= 2 {
		b.disp.GetDeviceQueue(b.device, gfx, 1, &b.sub_queue)
		b.sub_queue_shared = false
	} else {
		b.sub_queue = b.queue
		b.sub_queue_shared = true
	}

	if err := backend_resources(b); err != .None {
		log.errorf("[chiib/vk] backend_resources failed: %v", err)
		return err
	}
	return .None
}


// backend_trim_caches releases reconstructible GPU-side CPU caches and
// lazy backdrop/blur scratch targets under OS memory pressure.
backend_trim_caches :: proc(b: ^Backend) {
	if b == nil { return }
	if b.device != nil {
		wait_all_fences(b)
		free_effect_scratch(b)
	}
	tess_cache_destroy(&b.tess_cache)
	alloc := b.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	tess_cache_init(&b.tess_cache, alloc)
}

backend_deinit :: proc(b: ^Backend) {
	if b.device == nil {
		if b.debug_messenger != 0 && b.instance != nil && b.disp.DestroyDebugUtilsMessengerEXT != nil {
			b.disp.DestroyDebugUtilsMessengerEXT(b.instance, b.debug_messenger, nil)
		}
		if b.instance != nil { b.disp.DestroyInstance(b.instance, nil) }
		b.instance = nil
		return
	}
	b.disp.DeviceWaitIdle(b.device)
	retire_flush_all(b)
	delete(b.retire_queue)
	for i in 0..<len(b.sub_targets) {
		if b.sub_targets[i].alive { subsurface_target_detach(b, Subsurface_Target_Handle(i)) }
	}
	delete(b.sub_targets)
	for i in 0..<len(b.targets) {
		if b.targets[i].alive { target_detach(b, Target_Handle(i)) }
	}
	delete(b.targets)
	canvases_teardown_all(b)
	delete(b.canvases)
	if b.staging_ptr != nil && b.staging.mem != 0 { b.disp.UnmapMemory(b.device, b.staging.mem) }
	b.staging_ptr = nil
	for &tr in b.texs {
		for &lv in tr.levels { image_free(b, &lv) }
		delete(tr.levels)
		if tr.is_external {
			free_external_descriptors(b, &tr.ext_desc, &tr.ext_pool)
			external_cache_free(b, &tr)
		} else if tr.alive && !tr.is_canvas {
			image_free(b, &tr.image)
		}
		delete(tr.ext_cache)
		if tr.chain.data != nil { delete(tr.chain.data, b.allocator); tr.chain.data = nil }
		if tr.pending_pixels != nil { delete(tr.pending_pixels, b.allocator); tr.pending_pixels = nil }
		for s in tr.samplers { if s != 0 { b.disp.DestroySampler(b.device, s, nil) } }
	}
	delete(b.texs)
	delete(b.free_list)
	delete(b.staging_pending)
	delete(b.bake_rects); delete(b.bake_texts); delete(b.bake_images); delete(b.bake_path_verts)
	delete(b.bake_path_batches); delete(b.path_batch_ranges)
	delete(b.bake_effect_heads); delete(b.bake_grads); delete(b.effect_runs)
	for slot in 0..<MAX_IN_FLIGHT {
		buffer_free(b, &b.path_batch_buf[slot])
		buffer_free(b, &b.clip_path_buf[slot])
		buffer_free(b, &b.clip_batch_buf[slot])
		buffer_free(b, &b.effect_ubo_buf[slot])
		buffer_free(b, &b.grad_ubo_buf[slot])
		buffer_free(b, &b.custom_ubo_buf[slot])
		for i in 0..<4 { buffer_free(b, &b.inst_bufs[slot][i]) }
	}
	delete(b.submit_cleared)
	tess_scratch_destroy(&b.tess_scratch)
	tess_cache_destroy(&b.tess_cache)
	delete(b.draw_runs)
	delete(b.clip_bakes)
	delete(b.clip_regions)
	delete(b.pending_path_clips)
	delete(b.bake_clip_verts)
	delete(b.bake_clip_batches)
	image_free(b, &b.clip_atlas_img)
	image_free(b, &b.glyph_alpha_img)
	image_free(b, &b.glyph_color_img)
	image_free(b, &b.dummy_img)
	if b.desc_pool != 0 {
		for i in 0..<4 {
			if i == 2 { continue } // freed with tex_desc_pool
			if b.inst_sets[i] != 0 { b.disp.FreeDescriptorSets(b.device, b.desc_pool, 1, &b.inst_sets[i]) }
		}
		if b.comp_set != 0 { b.disp.FreeDescriptorSets(b.device, b.desc_pool, 1, &b.comp_set) }
		for i in 0..<len(b.blit_sets) { if b.blit_sets[i] != 0 { b.disp.FreeDescriptorSets(b.device, b.desc_pool, 1, &b.blit_sets[i]) } }
	}
	if b.tex_desc_pool != 0 {
		b.disp.DestroyDescriptorPool(b.device, b.tex_desc_pool, nil)
		b.tex_desc_pool = 0
		b.inst_sets[2] = 0
	}
	delete(b.blit_sets)
	for p in b.pipes { b.disp.DestroyPipeline(b.device, p.pipe, nil) }
	delete(b.pipes)
	ahb_ycbcr_deinit(b)
	custom_shaders_destroy_modules(b)
	if b.blur_tmp_fb != 0 { b.disp.DestroyFramebuffer(b.device, b.blur_tmp_fb, nil) }
	image_free(b, &b.snapshot)
	image_free(b, &b.blur_tmp)
	buffer_free(b, &b.staging)
	if b.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, b.scene_fb, nil) }
	for fb in b.layer_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
	delete(b.layer_fbs)
	image_free(b, &b.scene)
	for &li in b.layers { image_free(b, &li) }
	delete(b.layers)
	delete(b.layer_views)
	for s in b.sampler_variants { if s != 0 { b.disp.DestroySampler(b.device, s, nil) } }
	for m in b.shaders { if m != 0 { b.disp.DestroyShaderModule(b.device, m, nil) } }
	if b.ycbcr_frag != 0 { b.disp.DestroyShaderModule(b.device, b.ycbcr_frag, nil); b.ycbcr_frag = 0 }
	if b.path_vert != 0 { b.disp.DestroyShaderModule(b.device, b.path_vert, nil) }
	if b.path_frag != 0 { b.disp.DestroyShaderModule(b.device, b.path_frag, nil) }
	if b.comp_vert != 0 { b.disp.DestroyShaderModule(b.device, b.comp_vert, nil) }
	if b.comp_frag != 0 { b.disp.DestroyShaderModule(b.device, b.comp_frag, nil) }
	if b.effect_vert != 0 { b.disp.DestroyShaderModule(b.device, b.effect_vert, nil) }
	if b.grad_frag != 0 { b.disp.DestroyShaderModule(b.device, b.grad_frag, nil) }
	if b.blur_frag != 0 { b.disp.DestroyShaderModule(b.device, b.blur_frag, nil) }
	for l in b.pipe_layouts { if l != 0 { b.disp.DestroyPipelineLayout(b.device, l, nil) } }
	if b.comp_pipe_layout != 0 { b.disp.DestroyPipelineLayout(b.device, b.comp_pipe_layout, nil) }
	if b.effect_pipe_layout != 0 { b.disp.DestroyPipelineLayout(b.device, b.effect_pipe_layout, nil) }
	for l in b.desc_layouts { if l != 0 { b.disp.DestroyDescriptorSetLayout(b.device, l, nil) } }
	if b.comp_layout != 0 { b.disp.DestroyDescriptorSetLayout(b.device, b.comp_layout, nil) }
	if b.effect_layout != 0 { b.disp.DestroyDescriptorSetLayout(b.device, b.effect_layout, nil) }
	if b.clip_fb != 0 { b.disp.DestroyFramebuffer(b.device, b.clip_fb, nil) }
	if b.clip_pass != 0 { b.disp.DestroyRenderPass(b.device, b.clip_pass, nil) }
	if b.scene_pass != 0 { b.disp.DestroyRenderPass(b.device, b.scene_pass, nil) }
	if b.scene_pass_clear != 0 { b.disp.DestroyRenderPass(b.device, b.scene_pass_clear, nil) }
	if b.scene_pass_partial_clear != 0 { b.disp.DestroyRenderPass(b.device, b.scene_pass_partial_clear, nil) }
	if b.blur_pass != 0 { b.disp.DestroyRenderPass(b.device, b.blur_pass, nil) }
	for p in b.desc_pools { if p != 0 { b.disp.DestroyDescriptorPool(b.device, p, nil) } }
	delete(b.desc_pools)
	b.desc_pool = 0
	for slot in 0..<MAX_IN_FLIGHT {
		if b.fences[slot] != 0 { b.disp.DestroyFence(b.device, b.fences[slot], nil) }
		if b.cmd_pools[slot] != 0 { b.disp.DestroyCommandPool(b.device, b.cmd_pools[slot], nil) }
	}
	if b.temp_pool != 0 { b.disp.DestroyCommandPool(b.device, b.temp_pool, nil) }
	if b.debug_messenger != 0 && b.instance != nil && b.disp.DestroyDebugUtilsMessengerEXT != nil {
		b.disp.DestroyDebugUtilsMessengerEXT(b.instance, b.debug_messenger, nil)
	}
	if b.device != nil { b.disp.DestroyDevice(b.device, nil) }
	if b.instance != nil { b.disp.DestroyInstance(b.instance, nil) }
}

// hydrate_proc_addresses reloads vendor:vulkan global proc pointers in the
// caller's module (e.g. a hot-reloaded app DLL) from a live host Backend so
// custom Gpu_Canvas code can invoke vk.* directly.
hydrate_proc_addresses :: proc(b: ^Backend) {
	if b == nil { return }
	if b.disp.GetInstanceProcAddr != nil && b.instance != nil {
		vk.load_proc_addresses_global(rawptr(b.disp.GetInstanceProcAddr))
		vk.load_proc_addresses_instance(b.instance)
	}
	if b.device != nil {
		vk.load_proc_addresses_device(b.device)
	}
}
