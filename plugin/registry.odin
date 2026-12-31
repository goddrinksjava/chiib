package plugin

import "core:fmt"
import "core:mem"
import "core:strings"

// Error_Kind classifies plugin dispatch and policy failures.
Error_Kind :: enum u8 {
	None,
	Unknown_Channel,
	Unknown_Method,
	Policy_Denied,
	Permission_Denied,
	Unsupported_Platform,
	Invalid_Args,
	Failed,
}

// Error reports a plugin failure. `message` is borrowed (static literal or
// owned by the caller's scratch/allocator depending on the handler).
Error :: struct {
	kind:    Error_Kind,
	message: string,
}

// Approval_Decision is returned by `Policy.on_approval` when a module requests
// an ungranted capability at runtime.
Approval_Decision :: enum u8 {
	Deny,
	Allow_Once,
	Allow_Always,
}

// Approval_Proc lets a host app prompt the user (or consult a rule) when a
// module invokes a channel/method not already granted by `Policy`.
Approval_Proc :: proc(channel, method: string, args: Value, user: rawptr) -> Approval_Decision

// Storage_Access classifies directory-level filesystem permissions for a module.
Storage_Access :: enum u8 {
	Deny,
	Read,
	Read_Write,
}

// Storage_Rule grants or denies access to a relative directory subtree inside a
// sandboxed storage store (`""` or `"/"` matches the store root; nested rules
// resolve by deepest matching directory).
Storage_Rule :: struct {
	dir:    string,
	access: Storage_Access,
}

// Policy defines the capability grants and resource limits for a module.
// Zero value denies all plugin and network capabilities (safe default).
Policy :: struct {
	allow_all:           bool,
	// Entries may be `"channel"`, `"channel.method"`, or `"*"`.
	allowed_channels:    []string,
	// Entries may be exact hosts (`"api.example.com"`), wildcard suffixes
	// (`"*.example.com"`), or `"*"`.
	allowed_http_hosts:  []string,
	storage_namespace:   string,
	storage_quota_bytes: u64,
	// Optional nested directory ACL rules enforced on the `"storage"` channel.
	// Empty slice allows full read/write within `storage_namespace`.
	storage_rules:       []Storage_Rule,
	// When true, `luau_std.files` enforces picker-only URI grants: the module
	// may only read/write/list/create/delete URIs explicitly returned by the
	// user's file/folder picker (or children listed/created inside a picked
	// directory). `pick_files` grants Read-only; `save_file` and `pick_dir`
	// grant Read_Write. Arbitrary paths and symlinks are denied.
	files_picker_only:   bool,
	// Scripting VM limits (0 = runtime default).
	max_memory_bytes:    u64,
	frame_cpu_budget_us: u32,
	max_timers:          int,
	// Optional interactive approval callback for ungranted calls.
	on_approval:         Approval_Proc,
	approval_user:       rawptr,
	// Runtime grants recorded from `Allow_Always` approvals; freed by policy_destroy.
	runtime_grants:      map[string]bool,
}

// policy_destroy frees any runtime grants recorded on `p`.
policy_destroy :: proc(p: ^Policy, allocator := context.allocator) {
	if p == nil { return }
	for k in p.runtime_grants {
		delete(k, allocator)
	}
	delete(p.runtime_grants)
	p.runtime_grants = nil
}

// policy_allows_channel reports whether `p` permits calling `channel.method`
// without consulting `on_approval`.
policy_allows_channel :: proc(p: ^Policy, channel, method: string) -> bool {
	if p == nil { return false }
	if p.allow_all { return true }
	for entry in p.allowed_channels {
		if entry == "*" || entry == channel { return true }
		if dot := strings.index_byte(entry, '.'); dot >= 0 {
			if entry[:dot] == channel && entry[dot+1:] == method { return true }
		}
	}
	if len(p.runtime_grants) > 0 {
		key := fmt.tprintf("%s.%s", channel, method)
		if p.runtime_grants[key] || p.runtime_grants[channel] { return true }
	}
	return false
}

// policy_check_channel verifies permission for `channel.method`, invoking
// `p.on_approval` if configured and recording `Allow_Always` grants.
policy_check_channel :: proc(p: ^Policy, channel, method: string, args: Value, allocator := context.allocator) -> bool {
	if policy_allows_channel(p, channel, method) { return true }
	if p == nil || p.on_approval == nil { return false }
	switch p.on_approval(channel, method, args, p.approval_user) {
	case .Deny:
		return false
	case .Allow_Once:
		return true
	case .Allow_Always:
		if p.runtime_grants == nil {
			p.runtime_grants = make(map[string]bool, 8, allocator)
		}
		key := fmt.aprintf("%s.%s", channel, method, allocator = allocator)
		p.runtime_grants[key] = true
		return true
	}
	return false
}

// policy_allows_host reports whether `p` permits HTTP/WebSocket access to `host`.
policy_allows_host :: proc(p: ^Policy, host: string) -> bool {
	if p == nil { return false }
	if p.allow_all { return true }
	h := strings.to_lower(host, context.temp_allocator)
	for pattern in p.allowed_http_hosts {
		if pattern == "*" { return true }
		pat := strings.to_lower(pattern, context.temp_allocator)
		if pat == h { return true }
		if strings.has_prefix(pat, "*.") {
			suffix := pat[1:] // ".example.com"
			if len(h) > len(suffix) && strings.has_suffix(h, suffix) { return true }
		}
	}
	return false
}

// Method_Proc handles one plugin method call. Returned `Value` is allocated
// with `allocator` (owned by caller).
Method_Proc :: proc(args: Value, user: rawptr, allocator: mem.Allocator) -> (Value, Error)

// Policy_Method_Proc is a Method_Proc variant that receives the caller's
// Policy (nil for trusted direct host calls), allowing scoped capabilities such
// as storage namespaces to enforce per-module policy.
Policy_Method_Proc :: proc(policy: ^Policy, args: Value, user: rawptr, allocator: mem.Allocator) -> (Value, Error)

// Event_Proc receives events emitted on a subscribed channel. `payload` is
// borrowed for the duration of the callback.
Event_Proc :: proc(channel, event: string, payload: Value, user: rawptr)

// Subscription_Id uniquely identifies an event listener for `unsubscribe`.
Subscription_Id :: distinct u64

@(private = "file")
Method_Entry :: struct {
	handler:        Method_Proc,
	policy_handler: Policy_Method_Proc,
	user:           rawptr,
}

@(private = "file")
Listener_Entry :: struct {
	id:      Subscription_Id,
	handler: Event_Proc,
	user:    rawptr,
}

@(private = "file")
Channel_Entry :: struct {
	methods:   map[string]Method_Entry,
	listeners: [dynamic]Listener_Entry,
}

// Registry holds registered plugin channels, method handlers, and event
// listeners. Shared across Odin callers and any scripting runtimes.
Registry :: struct {
	allocator: mem.Allocator,
	channels:  map[string]Channel_Entry,
	next_sub:  u64,
}

// registry_init initializes `r` with `allocator`.
registry_init :: proc(r: ^Registry, allocator := context.allocator) {
	r.allocator = allocator
	r.channels = make(map[string]Channel_Entry, 8, allocator)
	r.next_sub = 1
}

// registry_destroy frees all channels, method tables, and listener lists.
registry_destroy :: proc(r: ^Registry) {
	if r == nil { return }
	for ch_name, &ch in r.channels {
		for m_name in ch.methods {
			delete(m_name, r.allocator)
		}
		delete(ch.methods)
		delete(ch.listeners)
		delete(ch_name, r.allocator)
	}
	delete(r.channels)
	r.channels = nil
}

@(private = "file")
ensure_channel :: proc(r: ^Registry, channel: string) -> ^Channel_Entry {
	if r.channels == nil { registry_init(r, r.allocator.procedure != nil ? r.allocator : context.allocator) }
	if ch, ok := &r.channels[channel]; ok { return ch }
	key := strings.clone(channel, r.allocator)
	r.channels[key] = Channel_Entry{
		methods   = make(map[string]Method_Entry, 4, r.allocator),
		listeners = make([dynamic]Listener_Entry, 0, 4, r.allocator),
	}
	return &r.channels[key]
}

// register_method binds `handler` to `channel.method`. Replaces any previous
// handler with the same name.
register_method :: proc(r: ^Registry, channel, method: string, handler: Method_Proc, user: rawptr = nil) {
	ch := ensure_channel(r, channel)
	if _, exists := ch.methods[method]; exists {
		ch.methods[method] = Method_Entry{handler = handler, user = user}
		return
	}
	mkey := strings.clone(method, r.allocator)
	ch.methods[mkey] = Method_Entry{handler = handler, user = user}
}

// register_method_policy binds a policy-aware handler to `channel.method`.
// It replaces any previous handler with the same name.
register_method_policy :: proc(r: ^Registry, channel, method: string, handler: Policy_Method_Proc, user: rawptr = nil) {
	ch := ensure_channel(r, channel)
	if _, exists := ch.methods[method]; exists {
		ch.methods[method] = Method_Entry{policy_handler = handler, user = user}
		return
	}
	mkey := strings.clone(method, r.allocator)
	ch.methods[mkey] = Method_Entry{policy_handler = handler, user = user}
}

// platform_name returns the canonical runtime platform identifier
// (`"android"`, `"linux"`, `"macos"`, `"windows"`, or `"unknown"`).
platform_name :: proc "contextless" () -> string {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		return "android"
	} else when ODIN_OS == .Linux {
		return "linux"
	} else when ODIN_OS == .Darwin {
		return "macos"
	} else when ODIN_OS == .Windows {
		return "windows"
	} else {
		return "unknown"
	}
}

// has_channel reports whether `channel` is registered in `r`.
has_channel :: proc(r: ^Registry, channel: string) -> bool {
	if r == nil { return false }
	_, ok := r.channels[channel]
	return ok
}

// has_method reports whether `channel.method` is registered in `r`.
has_method :: proc(r: ^Registry, channel, method: string) -> bool {
	if r == nil { return false }
	ch, ok := &r.channels[channel]
	if !ok { return false }
	_, mok := ch.methods[method]
	return mok
}

// call invokes `channel.method` after enforcing `policy`. When `policy` is
// nil, the call is treated as trusted (direct Odin host call). Returned `Value`
// is owned by `allocator`.
call :: proc(
	r: ^Registry,
	policy: ^Policy,
	channel, method: string,
	args: Value = nil,
	allocator := context.allocator,
) -> (Value, Error) {
	if policy != nil {
		if !policy_check_channel(policy, channel, method, args, r.allocator) {
			return nil, Error{kind = .Policy_Denied, message = "capability denied by policy"}
		}
	}
	ch, ch_ok := &r.channels[channel]
	if !ch_ok {
		return nil, Error{kind = .Unknown_Channel, message = "unknown plugin channel"}
	}
	entry, m_ok := ch.methods[method]
	if !m_ok || (entry.handler == nil && entry.policy_handler == nil) {
		return nil, Error{kind = .Unknown_Method, message = "unknown plugin method"}
	}
	if entry.policy_handler != nil {
		return entry.policy_handler(policy, args, entry.user, allocator)
	}
	return entry.handler(args, entry.user, allocator)
}

// subscribe registers `handler` to receive events emitted on `channel`.
subscribe :: proc(r: ^Registry, channel: string, handler: Event_Proc, user: rawptr = nil) -> Subscription_Id {
	ch := ensure_channel(r, channel)
	id := Subscription_Id(r.next_sub)
	r.next_sub += 1
	append(&ch.listeners, Listener_Entry{id = id, handler = handler, user = user})
	return id
}

// unsubscribe removes listener `id` from `channel`.
unsubscribe :: proc(r: ^Registry, channel: string, id: Subscription_Id) {
	ch, ok := &r.channels[channel]
	if !ok { return }
	for l, i in ch.listeners {
		if l.id == id {
			ordered_remove(&ch.listeners, i)
			return
		}
	}
}

// emit_event delivers `(event, payload)` to every listener subscribed to `channel`.
emit_event :: proc(r: ^Registry, channel, event: string, payload: Value = nil) {
	ch, ok := &r.channels[channel]
	if !ok { return }
	for l in ch.listeners {
		if l.handler != nil { l.handler(channel, event, payload, l.user) }
	}
}
