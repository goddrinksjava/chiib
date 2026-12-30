package luau_std

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import http_pkg "chiib:http"
import luau "chiib:luau"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private = "file")
Http_Completion :: struct {
	module_id:  luau.Module_Id,
	generation: u32,
	cb_ref:     c.int,
	status:     int,
	body:       string,
	err_msg:    string,
}

@(private = "file")
Http_State :: struct {
	client:   ^http_pkg.Client,
	mu:       sync.Mutex,
	cond:     sync.Cond,
	done:     [dynamic]Http_Completion,
	inflight: int,
}

@(private = "file")
Http_Job :: struct {
	rt:         ^luau.Runtime,
	state:      ^Http_State,
	client:     ^http_pkg.Client,
	module_id:  luau.Module_Id,
	generation: u32,
	cb_ref:     c.int,
	method:     http_pkg.Method,
	url:        string,
	body:       string,
	headers:    []http_pkg.Header,
}

@(private = "file")
http_worker :: proc(user: rawptr) {
	job := cast(^Http_Job)user
	rt := job.rt
	st := job.state
	alloc := rt.allocator
	defer {
		delete(job.url, alloc)
		delete(job.body, alloc)
		for h in job.headers {
			delete(h.name, alloc)
			delete(h.value, alloc)
		}
		delete(job.headers, alloc)
		free(job, alloc)
	}

	req := http_pkg.Request{
		method  = job.method,
		url     = job.url,
		headers = job.headers,
	}
	if len(job.body) > 0 {
		req.body = http_pkg.Body_Raw{bytes = transmute([]u8)job.body}
	}

	res, err := http_pkg.send(job.client, req, alloc)
	defer http_pkg.response_destroy(&res)

	comp := Http_Completion{
		module_id  = job.module_id,
		generation = job.generation,
		cb_ref     = job.cb_ref,
		status     = res.status,
	}
	if err != .None {
		comp.err_msg = fmt.aprintf("%v", err, allocator = alloc)
	} else if len(res.body) > 0 {
		comp.body = strings.clone(string(res.body), alloc)
	}

	sync.mutex_lock(&st.mu)
	append(&st.done, comp)
	if st.inflight > 0 { st.inflight -= 1 }
	if st.inflight == 0 { sync.cond_broadcast(&st.cond) }
	sync.mutex_unlock(&st.mu)
}

@(private = "file")
l_http_request_raw :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Http_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod {
		luau.pushboolean(L, 0)
		luau.push_string(L, "http.request requires an active module")
		return 2
	}
	if st == nil || st.client == nil {
		luau.pushboolean(L, 0)
		luau.push_string(L, "no http client configured on luau runtime")
		return 2
	}
	if luau.type(L, 1) != luau.LUA_TTABLE || luau.type(L, 2) != luau.LUA_TFUNCTION {
		luau.pushboolean(L, 0)
		luau.push_string(L, "http._request(opts, cb) expects (table, function)")
		return 2
	}

	url := ""
	if luau.getfield(L, 1, "url") == luau.LUA_TSTRING { url = luau.stack_string(L, -1) }
	luau.pop(L, 1)
	if len(url) == 0 {
		luau.pushboolean(L, 0)
		luau.push_string(L, "http.request: missing url")
		return 2
	}
	pu, perr := http_pkg.url_parse(url)
	if perr != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, "http.request: invalid url")
		return 2
	}
	if !plug.policy_allows_host(policy, pu.host) {
		luau.pushboolean(L, 0)
		luau.push_string(L, "http host denied by policy")
		return 2
	}

	method := http_pkg.Method.Get
	if luau.getfield(L, 1, "method") == luau.LUA_TSTRING {
		switch strings.to_upper(luau.stack_string(L, -1), context.temp_allocator) {
		case "GET":     method = .Get
		case "POST":    method = .Post
		case "PUT":     method = .Put
		case "PATCH":   method = .Patch
		case "DELETE":  method = .Delete
		case "HEAD":    method = .Head
		case "OPTIONS": method = .Options
		}
	}
	luau.pop(L, 1)

	body := ""
	if luau.getfield(L, 1, "body") == luau.LUA_TSTRING { body = luau.stack_string(L, -1) }
	luau.pop(L, 1)

	alloc := rt.allocator
	hdrs := make([dynamic]http_pkg.Header, 0, 4, alloc)
	if luau.getfield(L, 1, "headers") == luau.LUA_TTABLE {
		tbl_idx := luau.gettop(L)
		luau.pushnil(L)
		for luau.next(L, tbl_idx) != 0 {
			if luau.type(L, -2) == luau.LUA_TSTRING && luau.type(L, -1) == luau.LUA_TSTRING {
				append(&hdrs, http_pkg.Header{
					name  = strings.clone(luau.stack_string(L, -2), alloc),
					value = strings.clone(luau.stack_string(L, -1), alloc),
				})
			}
			luau.pop(L, 1)
		}
	}
	luau.pop(L, 1)

	cb_ref := luau.ref(L, 2)
	job := new(Http_Job, alloc)
	job^ = Http_Job{
		rt         = rt,
		state      = st,
		client     = st.client,
		module_id  = mod_id,
		generation = mod_gen,
		cb_ref     = cb_ref,
		method     = method,
		url        = strings.clone(url, alloc),
		body       = strings.clone(body, alloc),
		headers    = hdrs[:],
	}

	sync.mutex_lock(&st.mu)
	st.inflight += 1
	sync.mutex_unlock(&st.mu)

	if !http_pkg.client_enqueue(st.client, url, http_worker, job) {
		sync.mutex_lock(&st.mu)
		if st.inflight > 0 { st.inflight -= 1 }
		if st.inflight == 0 { sync.cond_broadcast(&st.cond) }
		sync.mutex_unlock(&st.mu)
		luau.unref(L, cb_ref)
		delete(job.url, alloc)
		delete(job.body, alloc)
		for h in job.headers {
			delete(h.name, alloc)
			delete(h.value, alloc)
		}
		delete(job.headers, alloc)
		free(job, alloc)
		luau.pushboolean(L, 0)
		luau.push_string(L, "http client is closed")
		return 2
	}
	if rt.active_ctx != nil && st.client.on_wake == nil {
		ui.wake(rt.active_ctx, rt.active_ctx.now_ms + 16)
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
CHIIB_HTTP_CORO_LUAU :: `
local function make_req(opts, cb)
	if cb ~= nil then
		local ok, err = http._request(opts, cb)
		if not ok then cb(nil, err) end
		return
	end
	local co = coroutine.running()
	if co == nil then
		error("http.request without callback must be called inside task.spawn()", 2)
	end
	local ok, err = http._request(opts, function(res, rerr)
		coroutine.resume(co, res, rerr)
	end)
	if not ok then
		return nil, err
	end
	return coroutine.yield()
end

function http.request(opts, cb)
	return make_req(opts, cb)
end

function http.get(url, opts, cb)
	local req = { method = "GET", url = url }
	if type(opts) == "table" then
		req.headers = opts.headers
	end
	return make_req(req, cb)
end

function http.post(url, body, opts, cb)
	local req = { method = "POST", url = url, body = body }
	if type(opts) == "table" then
		req.headers = opts.headers
	end
	return make_req(req, cb)
end
`

@(private = "file")
drain_http :: proc(rt: ^luau.Runtime, ctx: ^ui.Context, mod_id: luau.Module_Id, generation: u32, budget: u32, user: rawptr) -> (ok: bool, kind: luau.Error_Kind, msg: string) {
	st := cast(^Http_State)user
	if st == nil { return true, .None, "" }
	L := rt.L
	batch: [dynamic]Http_Completion
	defer delete(batch)

	sync.mutex_lock(&st.mu)
	inflight := st.inflight
	for i := len(st.done) - 1; i >= 0; i -= 1 {
		if st.done[i].module_id == mod_id {
			append(&batch, st.done[i])
			ordered_remove(&st.done, i)
		}
	}
	sync.mutex_unlock(&st.mu)

	if inflight > 0 && ctx != nil && (st.client == nil || st.client.on_wake == nil) {
		ui.wake(ctx, ctx.now_ms + 16)
	}

	for i := len(batch) - 1; i >= 0; i -= 1 {
		c_item := batch[i]
		defer {
			delete(c_item.body, rt.allocator)
			delete(c_item.err_msg, rt.allocator)
		}
		if c_item.generation != generation {
			if c_item.cb_ref != luau.LUA_NOREF { luau.unref(L, c_item.cb_ref) }
			continue
		}
		luau.getref(L, c_item.cb_ref)
		luau.unref(L, c_item.cb_ref)
		if len(c_item.err_msg) > 0 {
			luau.pushnil(L)
			luau.push_string(L, c_item.err_msg)
		} else {
			luau.createtable(L, 0, 3)
			luau.pushinteger(L, i64(c_item.status))
			luau.setfield(L, -2, "status")
			luau.pushboolean(L, (c_item.status >= 200 && c_item.status < 300) ? 1 : 0)
			luau.setfield(L, -2, "ok")
			luau.push_string(L, c_item.body)
			luau.setfield(L, -2, "body")
			luau.pushnil(L)
		}
		luau.reset_flags(L)
		luau.set_deadline_us(L, budget)
		pcall_st := luau.pcall(L, 2, 0)
		luau.clear_deadline(L)
		if pcall_st != luau.LUA_OK {
			ek, em := luau.classify_pcall_error(L, pcall_st)
			for j := i - 1; j >= 0; j -= 1 {
				if batch[j].cb_ref != luau.LUA_NOREF { luau.unref(L, batch[j].cb_ref) }
				delete(batch[j].body, rt.allocator)
				delete(batch[j].err_msg, rt.allocator)
			}
			return false, ek, em
		}
	}
	return true, .None, ""
}

@(private = "file")
destroy_http :: proc(rt: ^luau.Runtime, user: rawptr) {
	st := cast(^Http_State)user
	if st == nil { return }
	sync.mutex_lock(&st.mu)
	for st.inflight > 0 {
		sync.cond_wait(&st.cond, &st.mu)
	}
	for h in st.done {
		if rt.L != nil && h.cb_ref != luau.LUA_NOREF { luau.unref(rt.L, h.cb_ref) }
		delete(h.body, rt.allocator)
		delete(h.err_msg, rt.allocator)
	}
	delete(st.done)
	sync.mutex_unlock(&st.mu)
	free(st, rt.allocator)
}

@(private = "package")
install_http :: proc(rt: ^luau.Runtime, user: rawptr) {
	L := rt.L
	st := new(Http_State, rt.allocator)
	st.client = cast(^http_pkg.Client)user
	st.done = make([dynamic]Http_Completion, 0, 8, rt.allocator)

	luau.createtable(L, 0, 4)
	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_http_request_raw, "_request", 1)
	luau.setfield(L, -2, "_request")
	luau.setglobal(L, "http")

	_ = luau.eval_builtin_chunk(rt, "=chiib_http", CHIIB_HTTP_CORO_LUAU)
	luau.add_drain_hook(rt, {drain = drain_http, user = st})
	luau.add_destroy_hook(rt, {destroy = destroy_http, user = st})
}

// http returns a Module_Installer that mounts the `http` global table
// (`request`, `get`, `post`) backed by `client` (may be nil if HTTP is unused).
http :: proc(client: ^http_pkg.Client = nil) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_http,
		user    = client,
	}
}
