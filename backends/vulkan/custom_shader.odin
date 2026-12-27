package vk_backend

// Tier-3 custom shader registry (slice 8b). Apps register compiled SPIR-V
// fragment (and optional vertex) shaders; Cmd_Tag.Custom records reference
// the 1-based id and carry a 256-byte-aligned user uniform blob validated
// at bake. Custom shaders follow the effect descriptor layout (clip atlas,
// backdrop snapshot, Effect_Head_UBO, user UBO) and the MODE/ALIASED
// specialization contract.

import vk "vendor:vulkan"

// Custom_Shader_Desc registers a custom shader. frag_spv is required;
// vert_spv may be empty to use the built-in effect.vert ABI (reads
// Effect_Head_UBO, passes push constants PC{view, atlas_size}). data_size
// is the exact byte length every Custom record using this shader must
// supply (host validation rejects mismatches). reads_backdrop requests a
// bounds-scoped scene snapshot bound to descriptor binding 1.
Custom_Shader_Desc :: struct {
	frag_spv:       []u8,
	vert_spv:       []u8,
	data_size:      u32,
	reads_backdrop: bool,
	name:           string,
}

@(private)
Custom_Shader_Entry :: struct {
	alive:     bool,
	id:        u32,
	desc:      Custom_Shader_Desc,
	vert_mod:  vk.ShaderModule, // 0 = use built-in effect_vert
	frag_mod:  vk.ShaderModule,
	sets:      [MAX_IN_FLIGHT]vk.DescriptorSet,
	set_pools: [MAX_IN_FLIGHT]vk.DescriptorPool,
	set_range: u32,
}

custom_shader_resolve :: proc(b: ^Backend, id: u32) -> ^Custom_Shader_Entry {
	if id == 0 { return nil }
	for &e in b.custom_shaders {
		if e.alive && e.id == id { return &e }
	}
	return nil
}

// custom_shader_register uploads compiled shader modules and allocates the
// shader's persistent descriptor set. Returns a non-zero shader id on
// success; zero (with a typed Error) on failure.
custom_shader_register :: proc(b: ^Backend, desc: Custom_Shader_Desc) -> (u32, Error) {
	if len(desc.frag_spv) == 0 || b.device == nil { return 0, .Invalid_Shader }
	frag_mod := make_shader_module(b, desc.frag_spv)
	if frag_mod == 0 { return 0, .Invalid_Shader }
	vert_mod: vk.ShaderModule = 0
	if len(desc.vert_spv) > 0 {
		vert_mod = make_shader_module(b, desc.vert_spv)
		if vert_mod == 0 {
			b.disp.DestroyShaderModule(b.device, frag_mod, nil)
			return 0, .Invalid_Shader
		}
	}
	slot := -1
	for &e, i in b.custom_shaders {
		if !e.alive { slot = i; break }
	}
	if slot < 0 {
		slot = len(b.custom_shaders)
		append(&b.custom_shaders, Custom_Shader_Entry{})
	}
	entry := &b.custom_shaders[slot]
	for s in 0..<MAX_IN_FLIGHT {
		ds, pool, err := alloc_desc_set(b, b.effect_layout)
		if err != .None {
			for prev in 0..<s {
				ps := entry.sets[prev]
				if ps != 0 && entry.set_pools[prev] != 0 {
					b.disp.FreeDescriptorSets(b.device, entry.set_pools[prev], 1, &ps)
				}
			}
			if vert_mod != 0 { b.disp.DestroyShaderModule(b.device, vert_mod, nil) }
			b.disp.DestroyShaderModule(b.device, frag_mod, nil)
			entry^ = {}
			return 0, .Out_Of_Memory
		}
		entry.sets[s] = ds
		entry.set_pools[s] = pool
	}
	id := b.next_custom_id
	if id == 0 { id = 1 }
	b.next_custom_id = id + 1
	range := ((max(desc.data_size, u32(16)) + 15) / 16) * 16
	entry.alive = true
	entry.id = id
	entry.desc = desc
	entry.desc.frag_spv = nil
	entry.desc.vert_spv = nil
	entry.vert_mod = vert_mod
	entry.frag_mod = frag_mod
	entry.set_range = range
	mark_effect_sets_dirty(b)
	return id, .None
}

// custom_shader_unregister waits for the GPU, destroys cached pipelines
// and shader modules for `id`, frees its descriptor set, and marks the
// registry slot dead.
custom_shader_unregister :: proc(b: ^Backend, id: u32) {
	entry := custom_shader_resolve(b, id)
	if entry == nil { return }
	if b.device != nil { b.disp.DeviceWaitIdle(b.device) }
	i := 0
	for i < len(b.pipes) {
		if b.pipes[i].key.tag == PIPE_KEY_CUSTOM && b.pipes[i].key.aux == id {
			b.disp.DestroyPipeline(b.device, b.pipes[i].pipe, nil)
			ordered_remove(&b.pipes, i)
		} else {
			i += 1
		}
	}
	if entry.vert_mod != 0 { b.disp.DestroyShaderModule(b.device, entry.vert_mod, nil) }
	if entry.frag_mod != 0 { b.disp.DestroyShaderModule(b.device, entry.frag_mod, nil) }
	for s in 0..<MAX_IN_FLIGHT {
		if entry.sets[s] != 0 && entry.set_pools[s] != 0 {
			ds := entry.sets[s]
			b.disp.FreeDescriptorSets(b.device, entry.set_pools[s], 1, &ds)
		}
	}
	entry^ = {}
	mark_effect_sets_dirty(b)
}

// custom_shaders_destroy_modules destroys all remaining custom shader
// modules during backend_deinit (after pipelines are destroyed).
custom_shaders_destroy_modules :: proc(b: ^Backend) {
	if b.device != nil {
		for &e in b.custom_shaders {
			if e.vert_mod != 0 { b.disp.DestroyShaderModule(b.device, e.vert_mod, nil) }
			if e.frag_mod != 0 { b.disp.DestroyShaderModule(b.device, e.frag_mod, nil) }
		}
	}
	delete(b.custom_shaders)
	b.custom_shaders = nil
}
