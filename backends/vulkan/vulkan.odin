package vk_backend

// Vulkan scene renderer over render.Cmd (plan §8, slice 3).
//
// Architecture: offscreen linear scene target (R16G16B16A16_SFLOAT)
// -> welded instance replay (rect/text/image/path pipelines, blend
// variants per record) -> composite pass performing the ONE display
// transfer (§5) into the swapchain. No vertex input for UI passes
// (instanced quads from SSBOs). Shaders are fixed vocabulary,
// precompiled SPIR-V embedded from shaders/*.spv (shaderbuild tool).
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all Vulkan
// FFI is vendor:vulkan proc pointers resolved at runtime; every
// create/destroy pair is in this file + weld/texture/clip files.
// Failure policy: device-loss / surface-loss are typed Results the
// shell handles (plan §7 recovery contracts); a malformed CmdList
// skips records (backend.errors), never crashes the host.
//
// v1 simplifications (documented, additive later): swapchain recreated
// on resize (bucketing deferred), whole-buffer SSBO uploads per frame.
// Slice 9: per-window Swapchain_Target handles and a two-slot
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

// Swapchain_Target is the recreatable per-window GPU state (plan §7):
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
	layers:    [dynamic]Vk_Image, // extra layer targets (lazy, slice §8 set_layer)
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
	// slice 8b: per-slot effect/custom descriptor infrastructure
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
	// backend capability (plan §5): queried properties, clamped shell-side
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


// --- memory helpers --------------------------------------------------------

find_mem_type :: proc(b: ^Backend, type_bits: u32, props: vk.MemoryPropertyFlags) -> u32 {
	if !b.mem_props_cached {
		b.disp.GetPhysicalDeviceMemoryProperties(b.physical, &b.mem_props)
		b.mem_props_cached = true
	}
	for i in 0..<b.mem_props.memoryTypeCount {
		if type_bits & (1 << u32(i)) != 0 && b.mem_props.memoryTypes[i].propertyFlags & props == props {
			return i
		}
	}
	return 0xFFFFFFFF
}

@(private = "file")
buffer_alloc_mem :: proc(b: ^Backend, size: int, usage: vk.BufferUsageFlags, props: vk.MemoryPropertyFlags) -> (Vk_Buffer, Error) {
	bi := vk.BufferCreateInfo{sType = .BUFFER_CREATE_INFO, size = vk.DeviceSize(size), usage = usage, sharingMode = .EXCLUSIVE}
	buf: vk.Buffer
	if b.disp.CreateBuffer(b.device, &bi, nil, &buf) != .SUCCESS { return {}, .Out_Of_Memory }
	req: vk.MemoryRequirements
	b.disp.GetBufferMemoryRequirements(b.device, buf, &req)
	mt := find_mem_type(b, req.memoryTypeBits, props)
	if mt == 0xFFFFFFFF {
		b.disp.DestroyBuffer(b.device, buf, nil)
		return {}, .Out_Of_Memory
	}
	ai := vk.MemoryAllocateInfo{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = mt}
	memh: vk.DeviceMemory
	if b.disp.AllocateMemory(b.device, &ai, nil, &memh) != .SUCCESS {
		b.disp.DestroyBuffer(b.device, buf, nil)
		return {}, .Out_Of_Memory
	}
	if b.disp.BindBufferMemory(b.device, buf, memh, 0) != .SUCCESS {
		b.disp.FreeMemory(b.device, memh, nil)
		b.disp.DestroyBuffer(b.device, buf, nil)
		return {}, .Out_Of_Memory
	}
	return Vk_Buffer{buf = buf, mem = memh, cap = size}, .None
}

buffer_alloc :: proc(b: ^Backend, size: int, usage: vk.BufferUsageFlags) -> (Vk_Buffer, Error) {
	return buffer_alloc_mem(b, size, usage, {.DEVICE_LOCAL})
}

buffer_free :: proc(b: ^Backend, vb: ^Vk_Buffer) {
	if vb.buf != 0 { b.disp.DestroyBuffer(b.device, vb.buf, nil) }
	if vb.mem != 0 { b.disp.FreeMemory(b.device, vb.mem, nil) }
	vb.buf = 0
	vb.mem = 0
	vb.cap = 0
}

host_buffer_alloc :: proc(b: ^Backend, size: int, usage: vk.BufferUsageFlags = {.TRANSFER_DST}) -> Vk_Buffer {
	vb, _ := buffer_alloc_mem(b, size, usage, {.HOST_VISIBLE, .HOST_COHERENT})
	return vb
}

align4 :: proc(v: int) -> int { return (v + 15) & ~int(15) }

staging_ring_cap :: proc() -> int {
	return 8 * 1024 * 1024 * MAX_IN_FLIGHT
}

staging_ring_init :: proc(b: ^Backend) -> Error {
	cap := staging_ring_cap()
	vb := host_buffer_alloc(b, cap, {.TRANSFER_SRC})
	if vb.buf == 0 { return .Out_Of_Memory }
	ptr: rawptr
	if b.disp.MapMemory(b.device, vb.mem, 0, vk.DeviceSize(cap), {}, &ptr) != .SUCCESS {
		buffer_free(b, &vb)
		return .Out_Of_Memory
	}
	b.staging = vb
	b.staging_ptr = ptr
	b.staging_slot = 0
	b.staging_used = 0
	b.staging_pending.allocator = b.allocator
	return .None
}

// staging_select starts a fresh staging region for `slot`. Callers must
// have waited on the slot's frame fence first so the previous GPU copy
// has finished reading this half.
staging_select :: proc(b: ^Backend, slot: int) {
	b.staging_slot = slot
	b.staging_used = 0
	clear(&b.staging_pending)
}

staging_half_cap :: proc(b: ^Backend) -> int {
	return b.staging.cap / MAX_IN_FLIGHT
}

// wait_slot_fence blocks until the frame last submitted on `slot`
// finished on the GPU (fences are created SIGNALED, so an unused slot
// returns immediately).
wait_slot_fence :: proc(b: ^Backend, slot: int) -> bool {
	if b.device == nil || b.fences[slot] == 0 { return true }
	return b.disp.WaitForFences(b.device, 1, &b.fences[slot], true, max(u64)) == .SUCCESS
}

wait_all_fences :: proc(b: ^Backend) {
	for slot in 0..<MAX_IN_FLIGHT {
		wait_slot_fence(b, slot)
	}
}

// staging_acquire_external prepares the current writer half for an
// upload issued outside render_frame_to (texture registration etc.):
// wait its fence, then reset the region.
staging_acquire_external :: proc(b: ^Backend) {
	slot := b.frame_slot % MAX_IN_FLIGHT
	wait_slot_fence(b, slot)
	staging_select(b, slot)
}

record_pending_copies :: proc(b: ^Backend, cb: vk.CommandBuffer) {
	if len(b.staging_pending) == 0 { return }
	hmb := vk.MemoryBarrier{
		sType = .MEMORY_BARRIER,
		srcAccessMask = {.HOST_WRITE},
		dstAccessMask = {.TRANSFER_WRITE},
	}
	b.disp.CmdPipelineBarrier(cb, {.HOST}, {.TRANSFER}, {}, 1, &hmb, 0, nil, 0, nil)
	has_buf := false
	for p in b.staging_pending {
		reg := p.region
		reg.bufferOffset = vk.DeviceSize(p.src_off)
		switch p.kind {
		case .Buffer:
			has_buf = true
			bc := vk.BufferCopy{
				srcOffset = vk.DeviceSize(p.src_off),
				dstOffset = vk.DeviceSize(p.dst_off),
				size = vk.DeviceSize(p.dst_size),
			}
			b.disp.CmdCopyBuffer(cb, b.staging.buf, p.dst_buffer, 1, &bc)
		case .Image_GENERAL:
			b.disp.CmdCopyBufferToImage(cb, b.staging.buf, p.image, .GENERAL, 1, &reg)
			img_barrier_mip(b, cb, p.image, .GENERAL, .GENERAL, {.COLOR}, reg.imageSubresource.mipLevel, 1, {.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
		case .Image_Mip:
			mip := reg.imageSubresource.mipLevel
			img_barrier_mip(b, cb, p.image, .UNDEFINED, .TRANSFER_DST_OPTIMAL, {.COLOR}, mip, 1, {.TOP_OF_PIPE}, {.TRANSFER}, {}, {.TRANSFER_WRITE})
			b.disp.CmdCopyBufferToImage(cb, b.staging.buf, p.image, .TRANSFER_DST_OPTIMAL, 1, &reg)
			img_barrier_mip(b, cb, p.image, .TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, mip, 1, {.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
		case .Image_Streaming:
			img_barrier_mip(b, cb, p.image, .SHADER_READ_ONLY_OPTIMAL, .TRANSFER_DST_OPTIMAL, {.COLOR}, 0, 1, {.FRAGMENT_SHADER}, {.TRANSFER}, {.SHADER_READ}, {.TRANSFER_WRITE})
			b.disp.CmdCopyBufferToImage(cb, b.staging.buf, p.image, .TRANSFER_DST_OPTIMAL, 1, &reg)
			img_barrier_mip(b, cb, p.image, .TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 0, 1, {.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
		}
	}
	if has_buf {
		mb := vk.MemoryBarrier{
			sType = .MEMORY_BARRIER,
			srcAccessMask = {.TRANSFER_WRITE},
			dstAccessMask = {.VERTEX_ATTRIBUTE_READ, .UNIFORM_READ, .SHADER_READ},
		}
		b.disp.CmdPipelineBarrier(cb, {.TRANSFER}, {.VERTEX_INPUT, .VERTEX_SHADER, .FRAGMENT_SHADER}, {}, 1, &mb, 0, nil, 0, nil)
	}
}

flush_staging_pending :: proc(b: ^Backend) {
	if len(b.staging_pending) == 0 {
		b.staging_used = 0
		return
	}
	cb := begin_temp_cmd(b)
	record_pending_copies(b, cb)
	end_temp_cmd(b, cb)
	clear(&b.staging_pending)
	b.staging_used = 0
}

stage_bytes :: proc(b: ^Backend, data: []byte) -> int {
	need := align4(len(data))
	if need == 0 { return 0 }
	if need > staging_half_cap(b) {
		if len(b.staging_pending) > 0 { flush_staging_pending(b) } else { b.staging_used = 0 }
		wait_all_fences(b)
		newcap := need * MAX_IN_FLIGHT
		nb := host_buffer_alloc(b, newcap, {.TRANSFER_SRC})
		if nb.buf == 0 { b.errors += 1; return -1 }
		ptr: rawptr
		if b.disp.MapMemory(b.device, nb.mem, 0, vk.DeviceSize(newcap), {}, &ptr) != .SUCCESS {
			buffer_free(b, &nb)
			b.errors += 1
			return -1
		}
		if b.staging_ptr != nil { b.disp.UnmapMemory(b.device, b.staging.mem) }
		buffer_free(b, &b.staging)
		b.staging = nb
		b.staging_ptr = ptr
		b.staging_used = 0
	}
	if b.staging_used + need > staging_half_cap(b) {
		if len(b.staging_pending) > 0 { flush_staging_pending(b) } else { b.staging_used = 0 }
	}
	if b.staging_used + need > staging_half_cap(b) {
		b.errors += 1
		return -1
	}
	slot := b.staging_slot % MAX_IN_FLIGHT
	base := slot * staging_half_cap(b)
	off := base + b.staging_used
	dst := cast([^]u8)b.staging_ptr
	copy(dst[off:off+len(data)], data)
	b.staging_used += need
	return off
}

upload_buffer :: proc(b: ^Backend, vb: ^Vk_Buffer, data: []byte, usage: vk.BufferUsageFlags) {
	if len(data) == 0 { return }
	ensure_inst_capacity_raw(b, vb, len(data), usage)
	off := stage_bytes(b, data)
	if off < 0 { return }
	append(&b.staging_pending, Pending_Copy{
		kind = .Buffer, src_off = off, dst_buffer = vb.buf, dst_off = 0, dst_size = len(data),
	})
}

tex_image_create :: proc(b: ^Backend, w, h: i32, fmt: vk.Format, usage: vk.ImageUsageFlags, mip_levels: u32) -> (Vk_Image, Error) {
	ii := vk.ImageCreateInfo{
		sType = .IMAGE_CREATE_INFO,
		imageType = .D2,
		format = fmt,
		extent = {u32(max(w, 1)), u32(max(h, 1)), 1},
		mipLevels = mip_levels,
		arrayLayers = 1,
		samples = {._1},
		tiling = .OPTIMAL,
		usage = usage,
		sharingMode = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	img: vk.Image
	if b.disp.CreateImage(b.device, &ii, nil, &img) != .SUCCESS { return {}, .Out_Of_Memory }
	req: vk.MemoryRequirements
	b.disp.GetImageMemoryRequirements(b.device, img, &req)
	mt := find_mem_type(b, req.memoryTypeBits, {.DEVICE_LOCAL})
	if mt == 0xFFFFFFFF {
		b.disp.DestroyImage(b.device, img, nil)
		return {}, .Out_Of_Memory
	}
	ai := vk.MemoryAllocateInfo{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = mt}
	memh: vk.DeviceMemory
	if b.disp.AllocateMemory(b.device, &ai, nil, &memh) != .SUCCESS {
		b.disp.DestroyImage(b.device, img, nil)
		return {}, .Out_Of_Memory
	}
	if b.disp.BindImageMemory(b.device, img, memh, 0) != .SUCCESS {
		b.disp.FreeMemory(b.device, memh, nil)
		b.disp.DestroyImage(b.device, img, nil)
		return {}, .Out_Of_Memory
	}
	return Vk_Image{img = img, mem = memh, w = w, h = h, format = fmt}, .None
}

image_view :: proc(b: ^Backend, im: ^Vk_Image, aspect: vk.ImageAspectFlags, levels: u32) -> vk.ImageView {
	sub := vk.ImageSubresourceRange{aspectMask = aspect, baseMipLevel = 0, levelCount = levels, baseArrayLayer = 0, layerCount = 1}
	ci := vk.ImageViewCreateInfo{
		sType = .IMAGE_VIEW_CREATE_INFO,
		image = im.img,
		viewType = .D2,
		format = im.format,
		subresourceRange = sub,
	}
	v: vk.ImageView
	if b.disp.CreateImageView(b.device, &ci, nil, &v) != .SUCCESS { b.errors += 1; return 0 }
	return v
}

image_free :: proc(b: ^Backend, im: ^Vk_Image) {
	if im.view != 0 { b.disp.DestroyImageView(b.device, im.view, nil) }
	if im.img != 0 { b.disp.DestroyImage(b.device, im.img, nil) }
	if im.mem != 0 { b.disp.FreeMemory(b.device, im.mem, nil) }
	im.img = 0
	im.mem = 0
	im.view = 0
}

// sampler with the registry-variant encoding: idx = addr*2+filter
make_sampler :: proc(b: ^Backend, address: r.Address_Mode, nearest: bool) -> vk.Sampler {
	mode := vk.SamplerAddressMode.CLAMP_TO_EDGE
	switch address {
	case .Clamp_To_Edge: mode = .CLAMP_TO_EDGE
	case .Repeat: mode = .REPEAT
	case .Mirrored_Repeat: mode = .MIRRORED_REPEAT
	}
	ci := vk.SamplerCreateInfo{
		sType = .SAMPLER_CREATE_INFO,
		magFilter = nearest ? .NEAREST : .LINEAR,
		minFilter = nearest ? .NEAREST : .LINEAR,
		mipmapMode = nearest ? .NEAREST : .LINEAR,
		addressModeU = mode,
		addressModeV = mode,
		addressModeW = mode,
		maxAnisotropy = b.has_anisotropy ? 8.0 : 1.0,
		anisotropyEnable = b32(b.has_anisotropy && !nearest),
		maxLod = 16.0,
	}
	s: vk.Sampler
	if b.disp.CreateSampler(b.device, &ci, nil, &s) != .SUCCESS { b.errors += 1; return 0 }
	return s
}

// --- command helpers --------------------------------------------------------

begin_temp_cmd :: proc(b: ^Backend) -> vk.CommandBuffer {
	if b.disp.ResetCommandPool(b.device, b.temp_pool, {}) != .SUCCESS { b.errors += 1 }
	cb := b.temp_buf
	bi := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
	if b.disp.BeginCommandBuffer(cb, &bi) != .SUCCESS { b.errors += 1 }
	return cb
}

end_temp_cmd :: proc(b: ^Backend, cb: vk.CommandBuffer) {
	if b.disp.EndCommandBuffer(cb) != .SUCCESS { b.errors += 1; return }
	cbb := cb
	si := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &cbb}
	if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
	sub_res := b.disp.QueueSubmit(b.queue, 1, &si, 0)
	if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
	if sub_res != .SUCCESS { b.errors += 1; return }
	if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
	wait_res := b.disp.QueueWaitIdle(b.queue)
	if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
	if wait_res != .SUCCESS { b.errors += 1 }
}

// transition_barrier records a simple layout transition.
img_barrier_mip :: proc(b: ^Backend, cb: vk.CommandBuffer, im: vk.Image, old_layout, new_layout: vk.ImageLayout, aspect: vk.ImageAspectFlags, base_mip, levels: u32, src_stage, dst_stage: vk.PipelineStageFlags, src_access: vk.AccessFlags = {}, dst_access: vk.AccessFlags = {}) {
	bar := vk.ImageMemoryBarrier{
		sType = .IMAGE_MEMORY_BARRIER,
		srcAccessMask = src_access,
		dstAccessMask = dst_access,
		oldLayout = old_layout,
		newLayout = new_layout,
		image = im,
		subresourceRange = {aspectMask = aspect, baseMipLevel = base_mip, levelCount = levels, baseArrayLayer = 0, layerCount = 1},
	}
	b.disp.CmdPipelineBarrier(cb, src_stage, dst_stage, {}, 0, nil, 0, nil, 1, &bar)
}

img_barrier :: proc(b: ^Backend, cb: vk.CommandBuffer, im: vk.Image, old_layout, new_layout: vk.ImageLayout, aspect: vk.ImageAspectFlags, levels: u32, src_stage, dst_stage: vk.PipelineStageFlags, src_access: vk.AccessFlags = {}, dst_access: vk.AccessFlags = {}) {
	img_barrier_mip(b, cb, im, old_layout, new_layout, aspect, 0, levels, src_stage, dst_stage, src_access, dst_access)
}

// --- shader modules ----------------------------------------------------------

SHADER_RECT_VERT :: #load("shaders/rect.vert.spv", []u8)
SHADER_RECT_FRAG :: #load("shaders/rect.frag.spv", []u8)
SHADER_TEXT_VERT :: #load("shaders/text.vert.spv", []u8)
SHADER_TEXT_FRAG :: #load("shaders/text.frag.spv", []u8)
SHADER_IMAGE_VERT :: #load("shaders/image.vert.spv", []u8)
SHADER_IMAGE_FRAG :: #load("shaders/image.frag.spv", []u8)
SHADER_IMAGE_YCBCR_FRAG :: #load("shaders/image_ycbcr.frag.spv", []u8)
SHADER_PATH_VERT :: #load("shaders/path.vert.spv", []u8)
SHADER_PATH_FRAG :: #load("shaders/path.frag.spv", []u8)
SHADER_COMP_VERT :: #load("shaders/comp.vert.spv", []u8)
SHADER_COMP_FRAG :: #load("shaders/comp.frag.spv", []u8)
SHADER_EFFECT_VERT :: #load("shaders/effect.vert.spv", []u8)
SHADER_GRAD_FRAG :: #load("shaders/grad.frag.spv", []u8)
SHADER_BLUR_FRAG :: #load("shaders/blur.frag.spv", []u8)

make_shader_module :: proc(b: ^Backend, spirv: []u8) -> vk.ShaderModule {
	ci := vk.ShaderModuleCreateInfo{sType = .SHADER_MODULE_CREATE_INFO, codeSize = len(spirv), pCode = transmute([^]u32)raw_data(spirv)}
	m: vk.ShaderModule
	if b.disp.CreateShaderModule(b.device, &ci, nil, &m) != .SUCCESS {
		b.errors += 1
		return 0
	}
	return m
}

// --- backend resources -------------------------------------------------------

sampler_variant :: proc(b: ^Backend, address: r.Address_Mode, nearest: bool) -> vk.Sampler {
	idx := int(address) * 2 + (nearest ? 1 : 0)
	if b.sampler_variants[idx] == 0 {
		b.sampler_variants[idx] = make_sampler(b, address, nearest)
	}
	return b.sampler_variants[idx]
}

backend_resources :: proc(b: ^Backend) -> Error {
	b.canvases.allocator = b.allocator
	b.custom_shaders.allocator = b.allocator
	b.bake_effect_heads.allocator = b.allocator
	b.bake_grads.allocator = b.allocator
	b.effect_runs.allocator = b.allocator
	tess_scratch_init(&b.tess_scratch, b.allocator)
	tess_cache_init(&b.tess_cache, b.allocator)
	b.bake_path_batches.allocator = b.allocator
	b.path_batch_ranges.allocator = b.allocator
	b.submit_cleared.allocator = b.allocator
	// shader modules
	b.shaders[0] = make_shader_module(b, SHADER_RECT_VERT)
	b.shaders[1] = make_shader_module(b, SHADER_RECT_FRAG)
	b.shaders[2] = make_shader_module(b, SHADER_TEXT_VERT)
	b.shaders[3] = make_shader_module(b, SHADER_TEXT_FRAG)
	b.shaders[4] = make_shader_module(b, SHADER_IMAGE_VERT)
	b.shaders[5] = make_shader_module(b, SHADER_IMAGE_FRAG)
	b.path_vert = make_shader_module(b, SHADER_PATH_VERT)
	b.path_frag = make_shader_module(b, SHADER_PATH_FRAG)
	b.comp_vert = make_shader_module(b, SHADER_COMP_VERT)
	b.comp_frag = make_shader_module(b, SHADER_COMP_FRAG)
	b.blit_pipe_shader = b.comp_frag
	b.effect_vert = make_shader_module(b, SHADER_EFFECT_VERT)
	b.grad_frag = make_shader_module(b, SHADER_GRAD_FRAG)
	b.blur_frag = make_shader_module(b, SHADER_BLUR_FRAG)

	// synchronous helper command pool (uploads/readback)
	cpci := vk.CommandPoolCreateInfo{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = b.qfamily, flags = {.RESET_COMMAND_BUFFER}}
	if b.disp.CreateCommandPool(b.device, &cpci, nil, &b.temp_pool) != .SUCCESS { return .Out_Of_Memory }
	cbi := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = b.temp_pool, level = .PRIMARY, commandBufferCount = 1}
	if b.disp.AllocateCommandBuffers(b.device, &cbi, &b.temp_buf) != .SUCCESS { return .Out_Of_Memory }

	// MAX_IN_FLIGHT frame slots: one command pool/buffer + fence each.
	// Fences start SIGNALED so the first use of a slot never blocks.
	fi := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO, flags = {.SIGNALED}}
	for slot in 0..<MAX_IN_FLIGHT {
		if b.disp.CreateCommandPool(b.device, &cpci, nil, &b.cmd_pools[slot]) != .SUCCESS { return .Out_Of_Memory }
		scbi := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = b.cmd_pools[slot], level = .PRIMARY, commandBufferCount = 1}
		if b.disp.AllocateCommandBuffers(b.device, &scbi, &b.cmd_bufs[slot]) != .SUCCESS { return .Out_Of_Memory }
		if b.disp.CreateFence(b.device, &fi, nil, &b.fences[slot]) != .SUCCESS { return .Out_Of_Memory }
	}

	// descriptor layouts per tag (+ composite + effect/custom)
	b.desc_layouts[0] = layout_rect(b)
	b.desc_layouts[1] = layout_text(b)
	b.desc_layouts[2] = layout_image(b)
	b.desc_layouts[3] = layout_path(b)
	b.comp_layout = layout_comp(b)
	b.effect_layout = layout_effect(b)
	b.effect_pipe_layout = effect_pipe_layout_create(b)
	b.ycbcr_sigs.allocator = b.allocator
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if b.has_ahb_import {
			b.ycbcr_frag = make_shader_module(b, SHADER_IMAGE_YCBCR_FRAG)
		}
	}

	// Main pool for non-texture sets; inst_sets[2] owns its dedicated pool
	// (tex_desc_pool) so the bindless array capacity can grow independently.
	sizes := [5]vk.DescriptorPoolSize{
		{type = .STORAGE_BUFFER, descriptorCount = 8},
		{type = .SAMPLER, descriptorCount = 16},
		{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 64},
		{type = .UNIFORM_TEXEL_BUFFER, descriptorCount = 16},
		{type = .UNIFORM_BUFFER_DYNAMIC, descriptorCount = 128},
	}
	pci := vk.DescriptorPoolCreateInfo{
		sType = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets = 64,
		poolSizeCount = 5,
		pPoolSizes = &sizes[0],
		flags = {.FREE_DESCRIPTOR_SET},
	}
	if b.has_update_after_bind { pci.flags += {.UPDATE_AFTER_BIND} }
	if b.disp.CreateDescriptorPool(b.device, &pci, nil, &b.desc_pool) != .SUCCESS {
		log.errorf("[chiib/vk] CreateDescriptorPool(main) failed")
		return .Out_Of_Memory
	}
	b.desc_pools.allocator = b.allocator
	b.retire_queue.allocator = b.allocator
	append(&b.desc_pools, b.desc_pool)
	if err := effect_init_sets(b); err != .None {
		log.errorf("[chiib/vk] effect_init_sets failed: %v", err)
		return err
	}

	if err := staging_ring_init(b); err != .None {
		log.errorf("[chiib/vk] staging_ring_init failed: %v", err)
		return err
	}

	// dummy 1x1 texture (all unused tex slots point here)
	{
		dummy, derr := tex_image_create(b, 1, 1, .R8G8B8A8_UNORM, {.TRANSFER_DST, .SAMPLED}, 1)
		if derr != .None {
			log.errorf("[chiib/vk] dummy tex_image_create failed: %v", derr)
			return .Out_Of_Memory
		}
		b.dummy_img = dummy
		white := [4]u8{255, 255, 255, 255}
		upload_image_bytes(b, &b.dummy_img, white[:], 1, 1, 1, 4)
		b.dummy_img.view = image_view(b, &b.dummy_img, {.COLOR}, 1)
	}
	// glyph/clip atlases created lazily on first text/clip use

	b.scene_pass_clear = make_render_pass(b, b.scene_fmt, .CLEAR, .UNDEFINED, .SHADER_READ_ONLY_OPTIMAL)
	b.scene_pass_partial_clear = make_render_pass(b, b.scene_fmt, .CLEAR, .SHADER_READ_ONLY_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL)
	b.scene_pass = make_render_pass(b, b.scene_fmt, .LOAD, .COLOR_ATTACHMENT_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL)
	b.blur_pass = make_render_pass(b, b.scene_fmt, .DONT_CARE, .SHADER_READ_ONLY_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL)
	if b.scene_pass == 0 || b.scene_pass_clear == 0 || b.scene_pass_partial_clear == 0 || b.blur_pass == 0 { return .Out_Of_Memory }

	// persistent sets per tag; the image set comes from its dedicated pool
	// so its variable descriptor count can grow without touching the others
	for i in 0..<4 {
		if i == 2 { continue }
		ai := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = b.desc_pool, descriptorSetCount = 1, pSetLayouts = &b.desc_layouts[i]}
		if res := b.disp.AllocateDescriptorSets(b.device, &ai, &b.inst_sets[i]); res != .SUCCESS {
			log.errorf("[chiib/vk] AllocateDescriptorSets(inst_sets[%d]) failed: %v", i, res)
			return .Out_Of_Memory
		}
	}
	{
		image_set, image_pool, image_err := tex_desc_set_alloc(b, b.tex_capacity)
		if image_err != .None {
			log.errorf("[chiib/vk] tex_desc_set_alloc(cap=%d, uab=%v, var=%v) failed: %v", b.tex_capacity, b.has_update_after_bind, b.has_variable_descriptor_count, image_err)
			return image_err
		}
		b.inst_sets[2] = image_set
		b.tex_desc_pool = image_pool
	}
	{
		ai := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = b.desc_pool, descriptorSetCount = 1, pSetLayouts = &b.comp_layout}
		if b.disp.AllocateDescriptorSets(b.device, &ai, &b.comp_set) != .SUCCESS { return .Out_Of_Memory }
	}
	{
		ai := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = b.desc_pool, descriptorSetCount = 1, pSetLayouts = &b.desc_layouts[3]}
		if b.disp.AllocateDescriptorSets(b.device, &ai, &b.clip_dummy_set) != .SUCCESS { return .Out_Of_Memory }
	}
	mark_effect_sets_dirty(b)
	// Bind dummy fallback views/samplers before lazy atlas creation.
	{
		smp := sampler_variant(b, .Clamp_To_Edge, false)
		desc_write_image(b, b.inst_sets[0], 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[1], 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[1], 1, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[1], 2, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[3], 1, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.clip_dummy_set, 1, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.comp_set, 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
	}
	b.desc_dirty = true
	refresh_descriptors(b)
	return .None
}

// upload_image_bytes stages raw texel bytes into an image (level 0
// region = whole image). Synchronous (temp command buffer).
upload_image_bytes :: proc(b: ^Backend, im: ^Vk_Image, data: []byte, w, h, pitch_bytes, _bpp: i32) {
	_ = pitch_bytes
	_ = _bpp
	if len(data) == 0 { return }
	staging_acquire_external(b)
	off := stage_bytes(b, data)
	if off < 0 { return }
	region := vk.BufferImageCopy{
		bufferOffset = vk.DeviceSize(off),
		imageSubresource = {aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1},
		imageOffset = {},
		imageExtent = {u32(w), u32(h), 1},
	}
	append(&b.staging_pending, Pending_Copy{kind = .Image_Mip, src_off = off, image = im.img, region = region})
	flush_staging_pending(b)
}

layout_binding :: proc(binding: u32, ty: vk.DescriptorType, stage: vk.ShaderStageFlags, count: u32 = 1) -> vk.DescriptorSetLayoutBinding {
	return vk.DescriptorSetLayoutBinding{binding = binding, descriptorType = ty, descriptorCount = count, stageFlags = stage}
}

layout_create :: proc(b: ^Backend, bindings: []vk.DescriptorSetLayoutBinding) -> vk.DescriptorSetLayout {
	ci := vk.DescriptorSetLayoutCreateInfo{sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO, bindingCount = u32(len(bindings)), pBindings = raw_data(bindings)}
	l: vk.DescriptorSetLayout
	b.disp.CreateDescriptorSetLayout(b.device, &ci, nil, &l)
	return l
}

FRAG :: vk.ShaderStageFlags{.FRAGMENT}
VERT :: vk.ShaderStageFlags{.VERTEX}

layout_rect :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [1]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}
layout_text :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [3]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
		layout_binding(1, .COMBINED_IMAGE_SAMPLER, FRAG),
		layout_binding(2, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}
layout_image :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	// Variable descriptor count must be the highest binding number in the
	// set (VUID-VkDescriptorSetLayoutBindingFlagsCreateInfo-pBindingFlags-03004).
	smp_b := vk.DescriptorSetLayoutBinding{
		binding = 1, descriptorType = .SAMPLER, descriptorCount = 6,
		stageFlags = FRAG,
	}
	tex_b := vk.DescriptorSetLayoutBinding{
		binding = 2, descriptorType = .SAMPLED_IMAGE, descriptorCount = b.tex_limit,
		stageFlags = FRAG,
	}
	bs := [3]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
		smp_b,
		tex_b,
	}
	ci := vk.DescriptorSetLayoutCreateInfo{
		sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = 3,
		pBindings = &bs[0],
	}
	flags := [3]vk.DescriptorBindingFlags{}
	flags[2] = {.PARTIALLY_BOUND}
	if b.has_update_after_bind {
		ci.flags = {.UPDATE_AFTER_BIND_POOL}
		flags[2] += {.UPDATE_AFTER_BIND}
	}
	if texture_variable_count_enabled(b) {
		flags[2] += {.VARIABLE_DESCRIPTOR_COUNT}
	}
	bflag := vk.DescriptorSetLayoutBindingFlagsCreateInfo{
		sType = .DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO,
		bindingCount = 3,
		pBindingFlags = &flags[0],
	}
	ci.pNext = &bflag
	l: vk.DescriptorSetLayout
	b.disp.CreateDescriptorSetLayout(b.device, &ci, nil, &l)
	return l
}
layout_path :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [1]vk.DescriptorSetLayoutBinding{
		layout_binding(1, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}
layout_comp :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [1]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}

// --- surface / swapchain / scene ---------------------------------------------

target_at :: proc(b: ^Backend, th: Target_Handle) -> ^Swapchain_Target {
	idx := int(th)
	if idx < 0 || idx >= len(b.targets) { return nil }
	t := &b.targets[idx]
	if !t.alive { return nil }
	return t
}

// target_ready reports whether the target has a live swapchain.
target_ready :: proc(b: ^Backend, th: Target_Handle) -> bool {
	t := target_at(b, th)
	return t != nil && t.swapchain != 0
}

// target_is_transparent reports whether the target's swapchain was
// created with PRE_MULTIPLIED composite alpha.
target_is_transparent :: proc(b: ^Backend, th: Target_Handle) -> bool {
	t := target_at(b, th)
	return t != nil && t.transparent
}

// target_supports_premultiplied queries the surface capabilities for
// PRE_MULTIPLIED composite alpha regardless of the currently selected
// swapchain composite mode (underlay capability is a surface property).
target_supports_premultiplied :: proc(b: ^Backend, th: Target_Handle) -> bool {
	t := target_at(b, th)
	if t == nil || t.surface == 0 { return false }
	caps: vk.SurfaceCapabilitiesKHR
	if b.disp.GetPhysicalDeviceSurfaceCapabilitiesKHR(b.physical, t.surface, &caps) != .SUCCESS { return false }
	return .PRE_MULTIPLIED in caps.supportedCompositeAlpha
}

// target_logical_size returns the UI dimensions of a target in the current
// display orientation. Under Android pre-rotation this matches the display
// extent even when the identity swapchain extent is transposed (90/270).
target_logical_size :: proc(b: ^Backend, th: Target_Handle) -> (w, h: i32) {
	t := target_at(b, th)
	if t == nil { return 0, 0 }
	return t.logical_w, t.logical_h
}

// composite_alpha_is_transparent reports whether a chosen composite-alpha
// mode yields premultiplied-alpha compositing. Android's Vulkan WSI usually
// advertises only INHERIT; on a translucent ANativeWindow (RGBA_8888)
// INHERIT honors the buffer's per-pixel alpha as premultiplied.
composite_alpha_is_transparent :: proc(alpha: vk.CompositeAlphaFlagsKHR, prefer_transparent: bool, inherit_honors_alpha: bool) -> bool {
	if .PRE_MULTIPLIED in alpha { return true }
	return inherit_honors_alpha && prefer_transparent && .INHERIT in alpha
}

// choose_composite_alpha selects a supported composite-alpha mode. A
// transparent/underlay preference tries PRE_MULTIPLIED, POST_MULTIPLIED,
// INHERIT, then OPAQUE; an opaque request prefers OPAQUE first.
choose_composite_alpha :: proc(supported: vk.CompositeAlphaFlagsKHR, transparent: bool) -> vk.CompositeAlphaFlagsKHR {
	pref_trans := [4]vk.CompositeAlphaFlagKHR{.PRE_MULTIPLIED, .POST_MULTIPLIED, .INHERIT, .OPAQUE}
	pref_opaque := [4]vk.CompositeAlphaFlagKHR{.OPAQUE, .INHERIT, .PRE_MULTIPLIED, .POST_MULTIPLIED}
	order := transparent ? pref_trans : pref_opaque
	for m in order {
		if m in supported { return {m} }
	}
	return {.OPAQUE}
}

// clamp_surface_transform maps a surface transform bit-set to one of the
// four rotation modes; mirror or unsupported combinations fall back to identity.
// choose_present_mode picks the swapchain present mode from the
// configured preference and the surface's advertised modes.
// .Fifo always selects .FIFO (guaranteed by Vulkan spec); .Mailbox
// selects .MAILBOX when advertised and falls back to .FIFO; .Immediate
// selects .IMMEDIATE -> .MAILBOX -> .FIFO.
choose_present_mode :: proc(pref: Present_Mode_Preference, available: []vk.PresentModeKHR) -> vk.PresentModeKHR {
	switch pref {
	case .Immediate:
		for m in available {
			if m == .IMMEDIATE { return .IMMEDIATE }
		}
		for m in available {
			if m == .MAILBOX { return .MAILBOX }
		}
	case .Mailbox:
		for m in available {
			if m == .MAILBOX { return .MAILBOX }
		}
	case .Fifo:
	}
	return .FIFO
}

// choose_scene_format resolves Scene_Format into the Vulkan offscreen
// scene format: .Auto selects R8G8B8A8_SRGB (4 B/px) for windowed
// targets and R16G16B16A16_SFLOAT (8 B/px) for headless targets.
choose_scene_format :: proc(pref: Scene_Format, for_surface: bool) -> vk.Format {
	switch pref {
	case .Rgba8_Srgb:   return .R8G8B8A8_SRGB
	case .Rgba16_Float: return .R16G16B16A16_SFLOAT
	case .Auto:
		return for_surface ? .R8G8B8A8_SRGB : .R16G16B16A16_SFLOAT
	}
	return .R16G16B16A16_SFLOAT
}

scene_format_bytes_per_pixel :: proc(fmt: vk.Format) -> int {
	if fmt == .R8G8B8A8_SRGB { return 4 }
	return 8
}

clamp_surface_transform :: proc(xform: vk.SurfaceTransformFlagsKHR) -> vk.SurfaceTransformFlagsKHR {
	if .ROTATE_90 in xform { return {.ROTATE_90} }
	if .ROTATE_180 in xform { return {.ROTATE_180} }
	if .ROTATE_270 in xform { return {.ROTATE_270} }
	return {.IDENTITY}
}

// pre_rot_index converts a clamped surface transform into the composite
// push-constant rotation index (90/180/270 clockwise -> 1/2/3).
pre_rot_index :: proc(xform: vk.SurfaceTransformFlagsKHR) -> u32 {
	if .ROTATE_90 in xform { return 1 }
	if .ROTATE_180 in xform { return 2 }
	if .ROTATE_270 in xform { return 3 }
	return 0
}

// swap_extent_for_rotation returns the identity (natural) orientation
// swapchain extent: 90/270-degree pre-rotated swapchains keep images in
// identity orientation while the UI renders in the current display extent.
swap_extent_for_rotation :: proc(w, h: i32, xform: vk.SurfaceTransformFlagsKHR) -> (iw, ih: i32) {
	if .ROTATE_90 in xform || .ROTATE_270 in xform { return h, w }
	return w, h
}

// pre_rotate_rect maps a logical-orientation dirty rect [x, y, w, h]
// into physical swapchain coordinates matching comp.frag's pre_rot
// UV mapping, clamped to the swapchain's identity-orientation extent.
pre_rotate_rect :: proc(
	dr: r.Dirty_Rect,
	logical_w, logical_h: i32,
	pre_transform: vk.SurfaceTransformFlagsKHR,
) -> vk.Rect2D {
	x0 := clamp(dr.x, 0, logical_w)
	y0 := clamp(dr.y, 0, logical_h)
	x1 := clamp(dr.x + dr.w, x0, logical_w)
	y1 := clamp(dr.y + dr.h, y0, logical_h)
	rw := x1 - x0
	rh := y1 - y0
	if rw <= 0 || rh <= 0 {
		return {}
	}
	if .ROTATE_90 in pre_transform {
		// comp.frag: uv = (fuv.y, 1 - fuv.x) => fx = logical_h - ly, fy = lx
		return vk.Rect2D{
			offset = {logical_h - y1, x0},
			extent = {u32(rh), u32(rw)},
		}
	}
	if .ROTATE_180 in pre_transform {
		// comp.frag: uv = (1 - fuv.x, 1 - fuv.y)
		return vk.Rect2D{
			offset = {logical_w - x1, logical_h - y1},
			extent = {u32(rw), u32(rh)},
		}
	}
	if .ROTATE_270 in pre_transform {
		// comp.frag: uv = (1 - fuv.y, fuv.x) => fx = ly, fy = logical_w - lx
		return vk.Rect2D{
			offset = {y0, logical_w - x1},
			extent = {u32(rh), u32(rw)},
		}
	}
	return vk.Rect2D{
		offset = {x0, y0},
		extent = {u32(rw), u32(rh)},
	}
}

// Swapchain_Geometry is the pure extent/transform derivation for one
// swapchain recreation (testable without a Vulkan surface).
Swapchain_Geometry :: struct {
	logical_w, logical_h: i32, // current display/UI orientation extent
	swap_w, swap_h:       i32, // identity-orientation swapchain extent
	pre_transform:        vk.SurfaceTransformFlagsKHR,
	pre_rot:              u32, // composite UV rotation index
}

// derive_swapchain_geometry maps the surface's current display extent and
// transform to the Android pre-rotation contract: UI stays in current
// display orientation, swapchain images stay in identity orientation, and
// preTransform matches currentTransform. The swap extent is clamped to the
// surface's allowed min/max image extents.
derive_swapchain_geometry :: proc(
	current_extent, min_extent, max_extent: vk.Extent2D,
	current_transform: vk.SurfaceTransformFlagsKHR,
) -> Swapchain_Geometry {
	g := Swapchain_Geometry{
		logical_w = i32(current_extent.width),
		logical_h = i32(current_extent.height),
		pre_transform = clamp_surface_transform(current_transform),
	}
	g.pre_rot = pre_rot_index(g.pre_transform)
	g.swap_w, g.swap_h = swap_extent_for_rotation(g.logical_w, g.logical_h, g.pre_transform)
	if g.swap_w < i32(min_extent.width) { g.swap_w = i32(min_extent.width) }
	if g.swap_h < i32(min_extent.height) { g.swap_h = i32(min_extent.height) }
	if max_extent.width > 0 && g.swap_w > i32(max_extent.width) { g.swap_w = i32(max_extent.width) }
	if max_extent.height > 0 && g.swap_h > i32(max_extent.height) { g.swap_h = i32(max_extent.height) }
	return g
}

// target_set_opaque_clear selects the layer-0 scene clear color for a
// target: true clears to opaque black on .Opaque windows, false clears
// to transparent. Takes effect on the next frame; no swapchain change.
target_set_opaque_clear :: proc(b: ^Backend, th: Target_Handle, opaque_clear: bool) {
	t := target_at(b, th)
	if t != nil { t.opaque_clear = opaque_clear }
}

// target_attach binds a Vulkan surface and per-slot semaphores to a
// window and selects it as the legacy single-window default when none
// is set. Swapchain creation is deferred to the first target_recreate
// (gated by target_ready once the window receives its initial configure).
// The caller owns the returned handle and must target_detach it before
// the OS window is destroyed.
// create_platform_surface creates a VkSurfaceKHR from a platform-neutral
// native surface handle and verifies queue-family present support.
create_platform_surface :: proc(b: ^Backend, surf: plat.Native_Surface) -> (vk.SurfaceKHR, Error) {
	if b == nil || b.instance == nil || b.device == nil || surf.surface == nil {
		return 0, .No_Surface
	}
	surface: vk.SurfaceKHR
	res: vk.Result = .ERROR_INITIALIZATION_FAILED
	switch surf.backend {
	case .Wayland:
		if surf.display == nil || b.disp.CreateWaylandSurfaceKHR == nil { return 0, .No_Surface }
		ci := vk.WaylandSurfaceCreateInfoKHR{
			sType = .WAYLAND_SURFACE_CREATE_INFO_KHR,
			display = transmute(^vk.wl_display)surf.display,
			surface = transmute(^vk.wl_surface)surf.surface,
		}
		res = b.disp.CreateWaylandSurfaceKHR(b.instance, &ci, nil, &surface)
	case .Android:
		if b.disp.CreateAndroidSurfaceKHR == nil { return 0, .No_Surface }
		ci := vk.AndroidSurfaceCreateInfoKHR{
			sType = .ANDROID_SURFACE_CREATE_INFO_KHR,
			window = transmute(^vk.ANativeWindow)surf.surface,
		}
		res = b.disp.CreateAndroidSurfaceKHR(b.instance, &ci, nil, &surface)
	case .None, .Win32:
		return 0, .No_Surface
	}
	if res != .SUCCESS { return 0, .No_Surface }
	supported: b32
	if b.disp.GetPhysicalDeviceSurfaceSupportKHR(b.physical, b.qfamily, surface, &supported) != .SUCCESS || !supported {
		b.disp.DestroySurfaceKHR(b.instance, surface, nil)
		return 0, .No_Surface
	}
	return surface, .None
}

target_attach :: proc(b: ^Backend, surf: plat.Native_Surface, transparent := false) -> (Target_Handle, Error) {
	surface, serr := create_platform_surface(b, surf)
	if serr != .None { return INVALID_TARGET, serr }
	target := Swapchain_Target{alive = true, surface = surface, last_slot = -1, prefer_transparent = transparent}
	target.swap_views.allocator = b.allocator
	target.swap_images.allocator = b.allocator
	target.swap_fbs.allocator = b.allocator
	target.sem_render_done.allocator = b.allocator
	sei := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	ok := true
	for slot in 0..<MAX_IN_FLIGHT {
		if b.disp.CreateSemaphore(b.device, &sei, nil, &target.sem_image_avail[slot]) != .SUCCESS { ok = false }
	}
	if ok {
		cs, cp, cerr := alloc_desc_set(b, b.comp_layout)
		if cerr != .None {
			ok = false
		} else {
			target.comp_set = cs
			target.comp_pool = cp
			smp := sampler_variant(b, .Clamp_To_Edge, false)
			desc_write_image(b, target.comp_set, 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		}
	}
	if !ok {
		for slot in 0..<MAX_IN_FLIGHT {
			if target.sem_image_avail[slot] != 0 { b.disp.DestroySemaphore(b.device, target.sem_image_avail[slot], nil) }
		}
		if target.comp_set != 0 && target.comp_pool != 0 {
			s := target.comp_set
			b.disp.FreeDescriptorSets(b.device, target.comp_pool, 1, &s)
		}
		b.disp.DestroySurfaceKHR(b.instance, surface, nil)
		return INVALID_TARGET, .No_Surface
	}
	append(&b.targets, target)
	th := Target_Handle(len(b.targets) - 1)
	if b.default_target == INVALID_TARGET { b.default_target = th }
	return th, .None
}

window_attach :: proc(b: ^Backend, surf: plat.Native_Surface, transparent := false) -> Error {
	th, err := target_attach(b, surf, transparent)
	if err != .None { return err }
	b.default_target = th
	return .None
}

// target_recreate rebuilds the target's swapchain at (w_in, h_in), selecting
// physical extent/preTransform from surface capabilities, deriving logical
// upright dimensions, choosing a supported composite-alpha mode, and
// destroying the old swapchain before creating the new one.
target_recreate :: proc(b: ^Backend, th: Target_Handle, w_in, h_in: i32, transparent := false) -> Error {
	t := target_at(b, th)
	if t == nil || t.surface == 0 { return .Swapchain_Failed }
	w := w_in
	h := h_in
	if w <= 0 || h <= 0 { return .Swapchain_Failed }
	b.disp.DeviceWaitIdle(b.device)

	// formats: prefer UNORM (composite does the one transfer itself)
	fmts := [dynamic]vk.SurfaceFormatKHR{}
	defer delete(fmts)
	nf: u32 = 0
	b.disp.GetPhysicalDeviceSurfaceFormatsKHR(b.physical, t.surface, &nf, nil)
	if nf == 0 { return .Swapchain_Failed }
	resize(&fmts, int(nf))
	b.disp.GetPhysicalDeviceSurfaceFormatsKHR(b.physical, t.surface, &nf, raw_data(fmts))
	if nf == 0 { return .Swapchain_Failed }
	chosen := fmts[0]
	t.swap_is_srgb_fmt = false
	for f in fmts {
		if f.format == .B8G8R8A8_UNORM || f.format == .R8G8B8A8_UNORM {
			chosen = f
			break
		}
	}
	for f in fmts {
		if (f.format == .B8G8R8A8_SRGB || f.format == .R8G8B8A8_SRGB) && chosen.format != .B8G8R8A8_UNORM && chosen.format != .R8G8B8A8_UNORM {
			chosen = f
			t.swap_is_srgb_fmt = true
		}
	}
	t.swap_fmt = chosen.format
	caps: vk.SurfaceCapabilitiesKHR
	if b.disp.GetPhysicalDeviceSurfaceCapabilitiesKHR(b.physical, t.surface, &caps) != .SUCCESS {
		return .Swapchain_Failed
	}
	if caps.currentExtent.width != 0xFFFFFFFF && caps.currentExtent.height != 0xFFFFFFFF {
		if caps.currentExtent.width > 0 && caps.currentExtent.height > 0 {
			w = i32(caps.currentExtent.width)
			h = i32(caps.currentExtent.height)
		}
	} else {
		if w < i32(caps.minImageExtent.width) { w = i32(caps.minImageExtent.width) }
		if h < i32(caps.minImageExtent.height) { h = i32(caps.minImageExtent.height) }
		if caps.maxImageExtent.width > 0 && w > i32(caps.maxImageExtent.width) { w = i32(caps.maxImageExtent.width) }
		if caps.maxImageExtent.height > 0 && h > i32(caps.maxImageExtent.height) { h = i32(caps.maxImageExtent.height) }
	}
	if w <= 0 || h <= 0 { return .Swapchain_Failed }
	min_images := max(u32(2), caps.minImageCount)
	if caps.maxImageCount > 0 && min_images > caps.maxImageCount { min_images = caps.maxImageCount }

	// Android pre-rotation: UI layout stays in the current display extent
	// (w x h), while swapchain images stay in the natural/identity extent
	// (swapped on 90/270). The composite rotates the scene clockwise into
	// those identity images and preTransform tells the compositor not to
	// rotate them again.
	geom := derive_swapchain_geometry(
		vk.Extent2D{u32(w), u32(h)}, caps.minImageExtent, caps.maxImageExtent, caps.currentTransform)
	if geom.swap_w <= 0 || geom.swap_h <= 0 { return .Swapchain_Failed }
	t.pre_transform = geom.pre_transform
	t.logical_w = geom.logical_w
	t.logical_h = geom.logical_h
	swap_w, swap_h := geom.swap_w, geom.swap_h
	prefer_transparent := transparent || t.prefer_transparent
	t.prefer_transparent = prefer_transparent
	alpha := choose_composite_alpha(caps.supportedCompositeAlpha, prefer_transparent)
	t.composite_alpha = alpha
	// Android Vulkan WSI commonly advertises only INHERIT; with a
	// translucent ANativeWindow (RGBA_8888) that inherits the window's
	// premultiplied alpha, so .Underlay hole-punching works. An opaque
	// window still reports false honestly.
	inherit_honors_alpha := false
	when ODIN_PLATFORM_SUBTARGET == .Android {
		inherit_honors_alpha = true
	}
	t.transparent = composite_alpha_is_transparent(alpha, prefer_transparent, inherit_honors_alpha)

	// present mode selection (default FIFO everywhere; MAILBOX opt-in)
	modes := [dynamic]vk.PresentModeKHR{}
	defer delete(modes)
	nm: u32 = 0
	b.disp.GetPhysicalDeviceSurfacePresentModesKHR(b.physical, t.surface, &nm, nil)
	resize(&modes, int(nm))
	b.disp.GetPhysicalDeviceSurfacePresentModesKHR(b.physical, t.surface, &nm, raw_data(modes))
	t.present_mode = choose_present_mode(b.present_mode, modes[:])

	ci := vk.SwapchainCreateInfoKHR{
		sType = .SWAPCHAIN_CREATE_INFO_KHR,
		surface = t.surface,
		minImageCount = min_images,
		imageFormat = chosen.format,
		imageColorSpace = chosen.colorSpace,
		imageExtent = {u32(swap_w), u32(swap_h)},
		imageArrayLayers = 1,
		imageUsage = {.COLOR_ATTACHMENT},
		imageSharingMode = .EXCLUSIVE,
		preTransform = t.pre_transform,
		compositeAlpha = t.composite_alpha,
		presentMode = t.present_mode,
		clipped = true,
		oldSwapchain = 0,
	}
	// Destroy the old swapchain BEFORE creating the new one: Mesa's
	// WSI creates a wp_fifo_v1 object per live swapchain on the
	// wl_surface, and a second one is a fatal protocol error
	// (probe-verified: "second fifo surface" kills the surface).
	// We are between presents (DeviceWaitIdle above), so the brief
	// no-presentable-image gap is unobservable.
	if t.swapchain != 0 {
		for fb in t.swap_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
		clear(&t.swap_fbs)
		for v in t.swap_views { b.disp.DestroyImageView(b.device, v, nil) }
		clear(&t.swap_views)
		clear(&t.swap_images)
		b.disp.DestroySwapchainKHR(b.device, t.swapchain, nil)
		t.swapchain = 0
	}
	if b.disp.CreateSwapchainKHR(b.device, &ci, nil, &t.swapchain) != .SUCCESS {
		t.swapchain = 0
		return .Swapchain_Failed
	}
	t.swap_extent = {u32(swap_w), u32(swap_h)}

	// (re)create views
	for v in t.swap_views { b.disp.DestroyImageView(b.device, v, nil) }
	clear(&t.swap_views)
	clear(&t.swap_images)
	ni: u32 = 0
	b.disp.GetSwapchainImagesKHR(b.device, t.swapchain, &ni, nil)
	resize(&t.swap_images, int(ni))
	b.disp.GetSwapchainImagesKHR(b.device, t.swapchain, &ni, raw_data(t.swap_images))
	for im in t.swap_images {
		sub := vk.ImageSubresourceRange{aspectMask = {.COLOR}, baseMipLevel = 0, levelCount = 1, baseArrayLayer = 0, layerCount = 1}
		vci := vk.ImageViewCreateInfo{sType = .IMAGE_VIEW_CREATE_INFO, image = im, viewType = .D2, format = chosen.format, subresourceRange = sub}
		v: vk.ImageView
		b.disp.CreateImageView(b.device, &vci, nil, &v)
		append(&t.swap_views, v)
	}

	// composite passes for this target's swapchain format (recreated with it)
	old_comp_pass := t.comp_pass
	old_comp_pass_partial := t.comp_pass_partial
	if t.comp_pass != 0 { b.disp.DestroyRenderPass(b.device, t.comp_pass, nil); t.comp_pass = 0 }
	if t.comp_pass_partial != 0 { b.disp.DestroyRenderPass(b.device, t.comp_pass_partial, nil); t.comp_pass_partial = 0 }
	t.comp_pass = make_render_pass(b, chosen.format, .DONT_CARE, .UNDEFINED, .PRESENT_SRC_KHR)
	t.comp_pass_partial = make_render_pass(b, chosen.format, .DONT_CARE, .PRESENT_SRC_KHR, .PRESENT_SRC_KHR)
	if t.comp_pass == 0 || t.comp_pass_partial == 0 { return .Swapchain_Failed }
	// invalidate composite pipelines tied to the old render passes/format
	{
		i := 0
		for i < len(b.pipes) {
			p := &b.pipes[i]
			if (old_comp_pass != 0 && p.key.rp == old_comp_pass) ||
				(old_comp_pass_partial != 0 && p.key.rp == old_comp_pass_partial) ||
				(p.key.rp == 0 && p.key.tag >= 200) {
				b.disp.DestroyPipeline(b.device, p.pipe, nil)
				ordered_remove(&b.pipes, i)
			} else {
				i += 1
			}
		}
	}
	for fb in t.swap_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
	clear(&t.swap_fbs)
	for vi in 0..<len(t.swap_views) {
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = t.comp_pass,
			attachmentCount = 1,
			pAttachments = &t.swap_views[vi],
			width = u32(swap_w), height = u32(swap_h), layers = 1,
		}
		fb: vk.Framebuffer
		b.disp.CreateFramebuffer(b.device, &fci, nil, &fb)
		append(&t.swap_fbs, fb)
	}
	// Per-swapchain-image render-done semaphores (VUID-vkQueueSubmit-pSignalSemaphores-00067).
	for s in t.sem_render_done { if s != 0 { b.disp.DestroySemaphore(b.device, s, nil) } }
	clear(&t.sem_render_done)
	sei := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	for _ in 0..<len(t.swap_images) {
		sem: vk.Semaphore
		if b.disp.CreateSemaphore(b.device, &sei, nil, &sem) != .SUCCESS { return .Out_Of_Memory }
		append(&t.sem_render_done, sem)
	}
	resize(&t.swap_last_seq, len(t.swap_images))
	for i in 0 ..< len(t.swap_last_seq) {
		t.swap_last_seq[i] = 0
	}
	r.dirty_grid_invalidate(&t.dirty)

	// Per-target offscreen scene target in upright logical dimensions
	// (does not clobber other windows).
	target_scene_recreate(b, t, t.logical_w, t.logical_h)
	// Also keep shared scratch (snapshot/blur_tmp) at least as large as this target.
	scene_recreate(b, max(b.scene_w, t.logical_w), max(b.scene_h, t.logical_h))
	b.desc_dirty = true
	return .None
}

swapchain_recreate :: proc(b: ^Backend, w_in, h_in: i32) -> Error {
	transparent := false
	if t := target_at(b, b.default_target); t != nil { transparent = t.prefer_transparent }
	return target_recreate(b, b.default_target, w_in, h_in, transparent)
}

// target_detach releases a target's GPU resources (waits idle first)
// and leaves the handle permanently dead. Must run before the owning
// OS window is destroyed (plan §7 teardown order).
target_detach :: proc(b: ^Backend, th: Target_Handle) {
	idx := int(th)
	if idx < 0 || idx >= len(b.targets) { return }
	t := &b.targets[idx]
	if !t.alive { return }
	if b.device != nil { b.disp.DeviceWaitIdle(b.device) }
	if t.comp_pass != 0 || t.comp_pass_partial != 0 {
		i := 0
		for i < len(b.pipes) {
			if (t.comp_pass != 0 && b.pipes[i].key.rp == t.comp_pass) ||
				(t.comp_pass_partial != 0 && b.pipes[i].key.rp == t.comp_pass_partial) {
				b.disp.DestroyPipeline(b.device, b.pipes[i].pipe, nil)
				ordered_remove(&b.pipes, i)
			} else {
				i += 1
			}
		}
		if t.comp_pass != 0 {
			b.disp.DestroyRenderPass(b.device, t.comp_pass, nil)
			t.comp_pass = 0
		}
		if t.comp_pass_partial != 0 {
			b.disp.DestroyRenderPass(b.device, t.comp_pass_partial, nil)
			t.comp_pass_partial = 0
		}
	}
	if b.device != nil {
		for fb in t.swap_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
		for v in t.swap_views { b.disp.DestroyImageView(b.device, v, nil) }
		if t.swapchain != 0 { b.disp.DestroySwapchainKHR(b.device, t.swapchain, nil) }
		for slot in 0..<MAX_IN_FLIGHT {
			if t.sem_image_avail[slot] != 0 { b.disp.DestroySemaphore(b.device, t.sem_image_avail[slot], nil) }
		}
		for s in t.sem_render_done { if s != 0 { b.disp.DestroySemaphore(b.device, s, nil) } }
		if t.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, t.scene_fb, nil) }
		image_free(b, &t.scene)
		if t.comp_set != 0 && t.comp_pool != 0 {
			cs := t.comp_set
			b.disp.FreeDescriptorSets(b.device, t.comp_pool, 1, &cs)
		}
	}
	if t.surface != 0 { b.disp.DestroySurfaceKHR(b.instance, t.surface, nil) }
	delete(t.swap_fbs)
	delete(t.swap_views)
	delete(t.swap_images)
	delete(t.sem_render_done)
	delete(t.swap_last_seq)
	r.dirty_grid_deinit(&t.dirty)
	t^ = {}
	if b.default_target == th { b.default_target = INVALID_TARGET }
}

// target_scene_recreate rebuilds one Swapchain_Target's own linear scene image
// and framebuffer without affecting other windows' targets.
target_scene_recreate :: proc(b: ^Backend, t: ^Swapchain_Target, w, h: i32) {
	if t == nil || w <= 0 || h <= 0 { return }
	if t.scene_w == w && t.scene_h == h && t.scene.img != 0 && t.scene_fb != 0 { return }
	if t.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, t.scene_fb, nil); t.scene_fb = 0 }
	image_free(b, &t.scene)
	im, err := tex_image_create(b, w, h, b.scene_fmt, {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, 1)
	if err != .None { b.errors += 1; return }
	im.view = image_view(b, &im, {.COLOR}, 1)
	t.scene = im
	t.scene_w = w
	t.scene_h = h
	t.scene_initialized = false
	r.dirty_grid_invalidate(&t.dirty)
	fci := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO,
		renderPass = b.scene_pass,
		attachmentCount = 1,
		pAttachments = &t.scene.view,
		width = u32(w), height = u32(h), layers = 1,
	}
	if b.disp.CreateFramebuffer(b.device, &fci, nil, &t.scene_fb) != .SUCCESS { b.errors += 1 }
	if t.comp_set != 0 && t.scene.view != 0 {
		desc_write_image(b, t.comp_set, 0, .COMBINED_IMAGE_SAMPLER, t.scene.view,
			sampler_variant(b, .Clamp_To_Edge, false), .SHADER_READ_ONLY_OPTIMAL)
	}
}

mark_effect_sets_dirty :: proc(b: ^Backend) {
	for slot in 0..<MAX_IN_FLIGHT { b.effect_sets_dirty[slot] = true }
}

// alloc_desc_set allocates one descriptor set from the growable pool list,
// appending a new pool if all existing pools are exhausted.
alloc_desc_set :: proc(b: ^Backend, layout: vk.DescriptorSetLayout) -> (vk.DescriptorSet, vk.DescriptorPool, Error) {
	lay := layout
	for i := len(b.desc_pools) - 1; i >= 0; i -= 1 {
		pool := b.desc_pools[i]
		ds: vk.DescriptorSet
		ai := vk.DescriptorSetAllocateInfo{
			sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
			descriptorPool = pool,
			descriptorSetCount = 1,
			pSetLayouts = &lay,
		}
		res := b.disp.AllocateDescriptorSets(b.device, &ai, &ds)
		if res == .SUCCESS { return ds, pool, .None }
		if res != .ERROR_OUT_OF_POOL_MEMORY && res != .ERROR_FRAGMENTED_POOL { return 0, 0, .Out_Of_Memory }
	}
	sizes := [4]vk.DescriptorPoolSize{
		{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 128},
		{type = .UNIFORM_BUFFER_DYNAMIC, descriptorCount = 256},
		{type = .SAMPLED_IMAGE, descriptorCount = 64},
		{type = .SAMPLER, descriptorCount = 32},
	}
	pci := vk.DescriptorPoolCreateInfo{
		sType = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets = 64,
		poolSizeCount = 4,
		pPoolSizes = &sizes[0],
		flags = {.FREE_DESCRIPTOR_SET},
	}
	if b.has_update_after_bind { pci.flags += {.UPDATE_AFTER_BIND} }
	new_pool: vk.DescriptorPool
	if b.disp.CreateDescriptorPool(b.device, &pci, nil, &new_pool) != .SUCCESS { return 0, 0, .Out_Of_Memory }
	append(&b.desc_pools, new_pool)
	ds: vk.DescriptorSet
	ai := vk.DescriptorSetAllocateInfo{
		sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool = new_pool,
		descriptorSetCount = 1,
		pSetLayouts = &lay,
	}
	if b.disp.AllocateDescriptorSets(b.device, &ai, &ds) != .SUCCESS { return 0, 0, .Out_Of_Memory }
	return ds, new_pool, .None
}

retire_buffer :: proc(b: ^Backend, buf: Vk_Buffer) {
	if buf.buf == 0 && buf.mem == 0 { return }
	append(&b.retire_queue, Retire_Entry{serial = b.frame_serial, kind = .Buffer, buf = buf})
}

retire_image :: proc(b: ^Backend, im: Vk_Image) {
	if im.img == 0 && im.mem == 0 && im.view == 0 { return }
	append(&b.retire_queue, Retire_Entry{serial = b.frame_serial, kind = .Image, img = im})
}

// retire_release queues a caller-owned resource release for when the GPU
// completes all frames submitted up to the current serial.
retire_release :: proc(b: ^Backend, user: rawptr, release_proc: Retire_Release_Proc) {
	if release_proc == nil { return }
	append(&b.retire_queue, Retire_Entry{
		serial = b.frame_serial, kind = .User,
		release_user = user, release_proc = release_proc,
	})
}

retire_tex_slot :: proc(b: ^Backend, slot: u32) {
	append(&b.retire_queue, Retire_Entry{serial = b.frame_serial, kind = .Tex_Slot, tex_slot = slot})
}

retire_entry_destroy :: proc(b: ^Backend, e: ^Retire_Entry) {
	switch e.kind {
	case .Buffer:
		buffer_free(b, &e.buf)
	case .Image:
		image_free(b, &e.img)
		if e.release_proc != nil {
			e.release_proc(e.release_user)
			e.release_proc = nil
			e.release_user = nil
		}
	case .Framebuffer:
		if e.fb != 0 && b.device != nil { b.disp.DestroyFramebuffer(b.device, e.fb, nil) }
	case .Tex_Slot:
		append(&b.free_list, e.tex_slot)
	case .User:
		if e.release_proc != nil {
			e.release_proc(e.release_user)
			e.release_proc = nil
			e.release_user = nil
		}
	}
}

// retire_flush frees retired resources whose retirement serial has been
// passed by all in-flight slots.
retire_flush :: proc(b: ^Backend) {
	if len(b.retire_queue) == 0 { return }
	min_done := b.slot_done_serials[0]
	for s in 1..<MAX_IN_FLIGHT {
		if b.slot_done_serials[s] < min_done { min_done = b.slot_done_serials[s] }
	}
	dst := 0
	for i in 0..<len(b.retire_queue) {
		e := b.retire_queue[i]
		if e.serial <= min_done {
			retire_entry_destroy(b, &e)
		} else {
			b.retire_queue[dst] = e
			dst += 1
		}
	}
	resize(&b.retire_queue, dst)
}

retire_flush_all :: proc(b: ^Backend) {
	for i in 0..<len(b.retire_queue) {
		e := b.retire_queue[i]
		if e.kind != .Tex_Slot { retire_entry_destroy(b, &e) }
	}
	clear(&b.retire_queue)
}

// free_effect_scratch releases the shared full-resolution backdrop
// snapshot and blur scratch targets (recreated lazily on demand).
free_effect_scratch :: proc(b: ^Backend) {
	if b == nil || b.device == nil { return }
	if b.blur_tmp_fb != 0 {
		b.disp.DestroyFramebuffer(b.device, b.blur_tmp_fb, nil)
		b.blur_tmp_fb = 0
	}
	image_free(b, &b.snapshot)
	image_free(b, &b.blur_tmp)
	b.snapshot_inited = false
	mark_effect_sets_dirty(b)
}

// ensure_effect_scratch lazily allocates the shared RGBA16F snapshot
// and blur scratch targets at (w, h) when a frame actually uses
// Backdrop_Blur or a backdrop-reading custom shader.
ensure_effect_scratch :: proc(b: ^Backend, w, h: i32) -> bool {
	if b == nil || b.device == nil || w <= 0 || h <= 0 { return false }
	if b.snapshot.img != 0 && b.blur_tmp.img != 0 && b.blur_tmp_fb != 0 &&
		b.snapshot.w == w && b.snapshot.h == h {
		return true
	}
	wait_all_fences(b)
	free_effect_scratch(b)
	snap, serr := tex_image_create(b, w, h, b.scene_fmt, {.TRANSFER_DST, .SAMPLED}, 1)
	if serr == .None {
		snap.view = image_view(b, &snap, {.COLOR}, 1)
		if snap.view != 0 { b.snapshot = snap } else { image_free(b, &snap) }
	}
	bt, berr := tex_image_create(b, w, h, b.scene_fmt, {.COLOR_ATTACHMENT, .SAMPLED}, 1)
	if berr == .None {
		bt.view = image_view(b, &bt, {.COLOR}, 1)
		if bt.view != 0 { b.blur_tmp = bt } else { image_free(b, &bt) }
	}
	if b.snapshot.view != 0 && b.blur_tmp.view != 0 && b.blur_pass != 0 {
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = b.blur_pass,
			attachmentCount = 1,
			pAttachments = &b.blur_tmp.view,
			width = u32(w), height = u32(h), layers = 1,
		}
		if b.disp.CreateFramebuffer(b.device, &fci, nil, &b.blur_tmp_fb) != .SUCCESS { b.errors += 1 }
		if b.blur_tmp_fb != 0 {
			cb := begin_temp_cmd(b)
			img_barrier(b, cb, b.blur_tmp.img, .UNDEFINED, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 1,
				{.TOP_OF_PIPE}, {.FRAGMENT_SHADER}, {}, {.SHADER_READ})
			end_temp_cmd(b, cb)
		} else {
			b.errors += 1
		}
	} else {
		b.errors += 1
	}
	mark_effect_sets_dirty(b)
	return b.blur_tmp_fb != 0
}

scene_recreate :: proc(b: ^Backend, w, h: i32) {
	if b.scene_w == w && b.scene_h == h && b.scene.img != 0 { return }
	// Shared scene/snapshot/blur targets may still be read by the other
	// in-flight frame slot; drain both before replacing them.
	wait_all_fences(b)
	if b.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, b.scene_fb, nil); b.scene_fb = 0 }
	free_effect_scratch(b)
	for i in 0..<len(b.blit_sets) { if b.blit_sets[i] != 0 { b.disp.FreeDescriptorSets(b.device, b.desc_pool, 1, &b.blit_sets[i]) } }
	clear(&b.blit_sets)
	for fb in b.layer_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
	clear(&b.layer_fbs)
	image_free(b, &b.scene)
	for &li in b.layers { image_free(b, &li) }
	clear(&b.layers)
	clear(&b.layer_views)
	im, err := tex_image_create(b, w, h, b.scene_fmt, {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, 1)
	if err != .None { b.errors += 1; return }
	b.scene = im
	b.scene.view = image_view(b, &im, {.COLOR}, 1)
	b.scene_w = w
	b.scene_h = h
	mark_effect_sets_dirty(b)
	b.desc_dirty = true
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
