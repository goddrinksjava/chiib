package luau

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import http "chiib:http"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private)
Http_Completion :: struct {
	module_id:  Module_Id,
	generation: u32,
	cb_ref:     c.int,
	status:     int,
	body:       string,
	err_msg:    string,
}

@(private = "file")
Http_Job :: struct {
	rt:         ^Runtime,
	client:     ^http.Client,
	module_id:  Module_Id,
	generation: u32,
	cb_ref:     c.int,
	method:     http.Method,
	url:        string,
	body:       string,
	headers:    []http.Header,
}

@(private = "file")
http_worker :: proc(job: ^Http_Job) {
	rt := job.rt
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

	req := http.Request{
		method  = job.method,
		url     = job.url,
		headers = job.headers,
	}
	if len(job.body) > 0 {
		req.body = http.Body_Raw{bytes = transmute([]u8)job.body}
	}

	res, err := http.send(job.client, req, alloc)
	defer http.response_destroy(&res)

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

	sync.mutex_lock(&rt.http_mu)
	append(&rt.http_done, comp)
	if rt.http_inflight > 0 { rt.http_inflight -= 1 }
	sync.mutex_unlock(&rt.http_mu)
}

@(private = "file")
l_http_request_raw :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	if rt == nil || rt.active_mod == nil {
		pushboolean(L, 0)
		lua_push_str(L, "http.request requires an active module")
		return 2
	}
	if rt.http_client == nil {
		pushboolean(L, 0)
		lua_push_str(L, "no http client configured on luau runtime")
		return 2
	}
	if type(L, 1) != LUA_TTABLE || type(L, 2) != LUA_TFUNCTION {
		pushboolean(L, 0)
		lua_push_str(L, "http._request(opts, cb) expects (table, function)")
		return 2
	}

	// Parse URL and check Policy.allowed_http_hosts.
	url := ""
	if getfield(L, 1, "url") == LUA_TSTRING { url = lua_to_str(L, -1) }
	lua_pop(L, 1)
	if len(url) == 0 {
		pushboolean(L, 0)
		lua_push_str(L, "http.request: missing url")
		return 2
	}
	pu, perr := http.url_parse(url)
	if perr != .None {
		pushboolean(L, 0)
		lua_push_str(L, "http.request: invalid url")
		return 2
	}
	if !plug.policy_allows_host(&rt.active_mod.policy, pu.host) {
		pushboolean(L, 0)
		lua_push_str(L, "http host denied by policy")
		return 2
	}

	method := http.Method.Get
	if getfield(L, 1, "method") == LUA_TSTRING {
		switch strings.to_upper(lua_to_str(L, -1), context.temp_allocator) {
		case "GET":     method = .Get
		case "POST":    method = .Post
		case "PUT":     method = .Put
		case "PATCH":   method = .Patch
		case "DELETE":  method = .Delete
		case "HEAD":    method = .Head
		case "OPTIONS": method = .Options
		}
	}
	lua_pop(L, 1)

	body := ""
	if getfield(L, 1, "body") == LUA_TSTRING { body = lua_to_str(L, -1) }
	lua_pop(L, 1)

	alloc := rt.allocator
	hdrs := make([dynamic]http.Header, 0, 4, alloc)
	if getfield(L, 1, "headers") == LUA_TTABLE {
		tbl_idx := gettop(L)
		pushnil(L)
		for next(L, tbl_idx) != 0 {
			if type(L, -2) == LUA_TSTRING && type(L, -1) == LUA_TSTRING {
				append(&hdrs, http.Header{
					name  = strings.clone(lua_to_str(L, -2), alloc),
					value = strings.clone(lua_to_str(L, -1), alloc),
				})
			}
			lua_pop(L, 1)
		}
	}
	lua_pop(L, 1)

	cb_ref := ref(L, 2)
	job := new(Http_Job, alloc)
	job^ = Http_Job{
		rt         = rt,
		client     = rt.http_client,
		module_id  = rt.active_mod.id,
		generation = rt.active_mod.generation,
		cb_ref     = cb_ref,
		method     = method,
		url        = strings.clone(url, alloc),
		body       = strings.clone(body, alloc),
		headers    = hdrs[:],
	}

	sync.mutex_lock(&rt.http_mu)
	rt.http_inflight += 1
	sync.mutex_unlock(&rt.http_mu)

	if rt.active_ctx != nil {
		ui.wake(rt.active_ctx, rt.active_ctx.now_ms + 16)
	}
	thread.create_and_start_with_poly_data(job, http_worker, self_cleanup = true)
	pushboolean(L, 1)
	pushnil(L)
	return 2
}

// Coroutine wrapper installed on top of `http._request`:
// - Inside `task.spawn(...)`, `http.request` / `http.get` / `http.post` yield
//   and return `(res, err)` when the background `chiib:http` thread completes.
// - Passing an explicit callback `http.get(url, cb)` works anywhere.
@(private = "file")
CHIIB_HTTP_CORO_LUAU :: `
function task.spawn(fn, ...)
	local co = coroutine.create(fn)
	local ok, err = coroutine.resume(co, ...)
	if not ok then
		error(err, 0)
	end
	return co
end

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

function http.get(url, opts_or_cb, cb)
	local opts = { method = "GET", url = url }
	if type(opts_or_cb) == "function" then
		return make_req(opts, opts_or_cb)
	elseif type(opts_or_cb) == "table" then
		opts.headers = opts_or_cb.headers
		return make_req(opts, cb)
	end
	return make_req(opts, nil)
end

function http.post(url, body, opts_or_cb, cb)
	local opts = { method = "POST", url = url, body = body }
	if type(opts_or_cb) == "function" then
		return make_req(opts, opts_or_cb)
	elseif type(opts_or_cb) == "table" then
		opts.headers = opts_or_cb.headers
		return make_req(opts, cb)
	end
	return make_req(opts, nil)
end
`

@(private)
register_http_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	createtable(L, 0, 4)
	pushcclosure(L, l_http_request_raw, "_request", 0)
	setfield(L, -2, "_request")
	setglobal(L, "http")

	src := CHIIB_HTTP_CORO_LUAU
	bc_len: c.size_t = 0
	bc := compile(raw_data(src), c.size_t(len(src)), 2, &bc_len)
	if bc == nil { return }
	defer free_bytecode(bc)
	if load(L, "=chiib_http", bc, bc_len, 0) != LUA_OK {
		lua_pop(L, 1)
		return
	}
	if pcall(L, 0, 0) != LUA_OK {
		lua_pop(L, 1)
	}
}

@(private)
drain_http_completions :: proc(rt: ^Runtime, ctx: ^ui.Context, m: ^Module_Slot, budget: u32) -> (ok: bool, kind: Error_Kind, msg: string) {
	L := rt.L
	batch: [dynamic]Http_Completion
	defer delete(batch)

	sync.mutex_lock(&rt.http_mu)
	inflight := rt.http_inflight
	for i := len(rt.http_done) - 1; i >= 0; i -= 1 {
		if rt.http_done[i].module_id == m.id {
			append(&batch, rt.http_done[i])
			ordered_remove(&rt.http_done, i)
		}
	}
	sync.mutex_unlock(&rt.http_mu)

	if inflight > 0 && ctx != nil {
		ui.wake(ctx, ctx.now_ms + 16)
	}

	for i := len(batch) - 1; i >= 0; i -= 1 {
		c_item := batch[i]
		defer {
			delete(c_item.body, rt.allocator)
			delete(c_item.err_msg, rt.allocator)
		}
		// Drop stale responses from reloaded module generations.
		if c_item.generation != m.generation {
			if c_item.cb_ref != LUA_NOREF { unref(L, c_item.cb_ref) }
			continue
		}
		getref(L, c_item.cb_ref)
		unref(L, c_item.cb_ref)
		if len(c_item.err_msg) > 0 {
			pushnil(L)
			lua_push_str(L, c_item.err_msg)
		} else {
			createtable(L, 0, 3)
			pushinteger(L, i64(c_item.status))
			setfield(L, -2, "status")
			pushboolean(L, (c_item.status >= 200 && c_item.status < 300) ? 1 : 0)
			setfield(L, -2, "ok")
			lua_push_str(L, c_item.body)
			setfield(L, -2, "body")
			pushnil(L)
		}
		reset_flags(L)
		set_deadline_us(L, budget)
		st := pcall(L, 2, 0)
		clear_deadline(L)
		if st != LUA_OK {
			ek := classify_lua_error(L, st)
			em := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			// Free remaining batch items before returning.
			for j := i - 1; j >= 0; j -= 1 {
				if batch[j].cb_ref != LUA_NOREF { unref(L, batch[j].cb_ref) }
				delete(batch[j].body, rt.allocator)
				delete(batch[j].err_msg, rt.allocator)
			}
			return false, ek, em
		}
	}
	return true, .None, ""
}
