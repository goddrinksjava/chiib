package luau_std

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"
import caps "chiib:capabilities"
import luau "chiib:luau"
import plug "chiib:plugin"
import ui "chiib:ui"

@(test)
test_luau_files_picker_only_security_and_tree :: proc(t: ^testing.T) {
	root := fmt.tprintf("/tmp/chiib-luau-files-%d", time.now()._nsec)
	_ = os.make_directory_all(root)
	defer _ = os.remove_all(root)

	picked_file, _ := filepath.join({root, "readonly.txt"}, context.temp_allocator)
	_ = os.write_entire_file(picked_file, transmute([]u8)string("secret-read"))

	work_dir, _ := filepath.join({root, "workspace"}, context.temp_allocator)
	_ = os.make_directory_all(work_dir)
	// Place a symlink inside workspace pointing outside to verify symlink-escape rejection.
	evil_link, _ := filepath.join({work_dir, "escape_link"}, context.temp_allocator)
	_ = os.symlink("/etc/hosts", evil_link)

	Mock_Picker :: struct {
		file_path: string,
		dir_path:  string,
	}
	mock := Mock_Picker{file_path = picked_file, dir_path = work_dir}

	host: caps.Host
	caps.host_init(&host, {
		hooks = {
			user = &mock,
			pick_launch = proc(user: rawptr, h: ^caps.Host, id: caps.Pick_Request_Id, kind: caps.Pick_Kind, opts: caps.Pick_Options) -> plug.Error {
				_ = opts
				m := cast(^Mock_Picker)user
				if kind == .Open_File {
					caps.pick_complete(h, id, kind, false, {m.file_path})
				} else if kind == .Open_Directory {
					caps.pick_complete(h, id, kind, false, {m.dir_path})
				} else {
					caps.pick_complete(h, id, kind, true, nil)
				}
				return {}
			},
		},
	})
	defer caps.host_destroy(&host)

	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {files(&host, {picker_only = true})}}))
	defer luau.destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := fmt.tprintf(`
return {{
	init = function() return {{ started = false, result = "pending" }} end,
	frame = function(st)
		if not st.started then
			st.started = true
			task.spawn(function()
				-- 1. Unpicked path must be denied!
				local _, e_unpicked = files.read("/etc/hosts")
				if e_unpicked == nil then st.result = "FAIL:unpicked_read" return end

				-- 2. User picks a read-only file: read succeeds, write & delete MUST be denied!
				local r1, ep1 = files.pick({{}})
				if ep1 ~= nil or r1.cancelled then st.result = "FAIL:pick" return end
				local content, er = files.read(r1.uris[1])
				if er ~= nil or content ~= "secret-read" then st.result = "FAIL:read" return end
				local wok, ew = files.write(r1.uris[1], "hacked")
				if wok or ew == nil then st.result = "FAIL:ro_write" return end
				local dok, ed = files.delete(r1.uris[1])
				if dok or ed == nil then st.result = "FAIL:ro_delete" return end

				-- 3. User picks a workspace folder: create_file, write, list_dir (omits symlink), traversal blocked!
				local r2, ep2 = files.pick_dir({{}})
				if ep2 ~= nil or r2.cancelled then st.result = "FAIL:pick_dir" return end
				local dir_uri = r2.uris[1]

				local _, e_trav = files.create_file(dir_uri, "../escape.txt")
				if e_trav == nil then st.result = "FAIL:traversal" return end

				local child, ec = files.create_file(dir_uri, "note.txt", "text/plain")
				if ec ~= nil or child == nil then st.result = "FAIL:create" return end
				local okw, ew2 = files.write(child, "hello-tree")
				if not okw or ew2 ~= nil then st.result = "FAIL:tree_write" return end
				local got, eg = files.read(child)
				if eg ~= nil or got ~= "hello-tree" then st.result = "FAIL:tree_read" return end

				local list, el = files.list_dir(dir_uri)
				if el ~= nil or #list ~= 1 then st.result = "FAIL:list_symlink_leak:" .. tostring(list and #list or -1) return end

				-- Direct read of symlink inside workspace must still be denied!
				local _, e_sym = files.read(%q)
				if e_sym == nil then st.result = "FAIL:symlink_read" return end

				local okd, ed2 = files.delete(child)
				if not okd or ed2 ~= nil then st.result = "FAIL:tree_delete" return end

				st.result = "OK"
			end)
		end
		chiib.log(st.result)
	end,
}}
`, evil_link)

	mod_id, lerr := luau.load_module(&rt, "files_sec.luau", src, {files_picker_only = true})
	testing.expect_value(t, lerr.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	for step in 0 ..< 50 {
		ui.begin_frame(&ctx, {400, 300}, 1, i64(step) * 16)
		if ui.column_scope(&ctx, ui.Options{width = ui.fill(), height = ui.fill()}) {
			rerr := luau.render(&rt, &ctx, mod_id, .Return)
			testing.expect_value(t, rerr.kind, luau.Error_Kind.None)
		}
		ui.end_frame(&ctx)
		if logged != "pending" { break }
		time.sleep(2 * time.Millisecond)
	}
	testing.expect_value(t, logged, "OK")
}
