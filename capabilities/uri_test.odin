package capabilities

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"
import "core:time"
import plug "chiib:plugin"

@(test)
test_uri_grant_set_exact_and_rw_separation :: proc(t: ^testing.T) {
	gs: Uri_Grant_Set
	uri_grant_set_init(&gs)
	defer uri_grant_set_destroy(&gs)

	// Open_File grants .Read only — never .Read_Write.
	uri_grant_add(&gs, "/tmp/work/a.txt", .Read)
	testing.expect(t, uri_grant_check(&gs, "/tmp/work/a.txt", .Read))
	testing.expect(t, !uri_grant_check(&gs, "/tmp/work/a.txt", .Read_Write))

	// Exact match only: no prefix matching!
	uri_grant_add(&gs, "/tmp/work", .Read_Write)
	testing.expect(t, uri_grant_check(&gs, "/tmp/work", .Read_Write))
	testing.expect(t, !uri_grant_check(&gs, "/tmp/work2/secret.txt", .Read))
	testing.expect(t, !uri_grant_check(&gs, "/tmp/work/other.txt", .Read))
	testing.expect(t, !uri_grant_check(&gs, "/tmp/work/../etc/passwd", .Read))

	// Upgrade .Read -> .Read_Write succeeds; downgrade is ignored.
	uri_grant_add(&gs, "/tmp/work/a.txt", .Read_Write)
	testing.expect(t, uri_grant_check(&gs, "/tmp/work/a.txt", .Read_Write))
	uri_grant_add(&gs, "/tmp/work/a.txt", .Read)
	testing.expect(t, uri_grant_check(&gs, "/tmp/work/a.txt", .Read_Write))

	// Revoke removes grant.
	uri_grant_revoke(&gs, "/tmp/work/a.txt")
	testing.expect(t, !uri_grant_check(&gs, "/tmp/work/a.txt", .Read))
}

@(test)
test_uri_posix_tree_ops_and_child_name_validation :: proc(t: ^testing.T) {
	testing.expect(t, validate_child_name("notes.txt"))
	testing.expect(t, !validate_child_name(""))
	testing.expect(t, !validate_child_name("."))
	testing.expect(t, !validate_child_name(".."))
	testing.expect(t, !validate_child_name("a/b"))
	testing.expect(t, !validate_child_name("a\\b"))

	root := fmt.tprintf("/tmp/chiib-uri-test-%d", time.now()._nsec)
	_ = os.make_directory_all(root)
	defer _ = os.remove_all(root)

	h: Host
	host_init(&h)
	defer host_destroy(&h)

	// Create child dir & file.
	sub_dir, derr := uri_create_dir(&h, root, "sub", context.allocator, reject_symlinks = true)
	testing.expect_value(t, derr.kind, plug.Error_Kind.None)
	defer delete(sub_dir)

	child, cerr := uri_create_file(&h, sub_dir, "hello.txt", "text/plain", context.allocator, reject_symlinks = true)
	testing.expect_value(t, cerr.kind, plug.Error_Kind.None)
	defer delete(child)

	// Traversal names must be rejected.
	_, bad_err := uri_create_file(&h, sub_dir, "../escape.txt", "text/plain", context.allocator, reject_symlinks = true)
	testing.expect_value(t, bad_err.kind, plug.Error_Kind.Invalid_Args)

	// Write, stat, read back.
	werr := uri_write_all(&h, child, transmute([]u8)string("hello saf"), reject_symlinks = true)
	testing.expect_value(t, werr.kind, plug.Error_Kind.None)

	st, serr := uri_stat(&h, child, context.allocator, reject_symlinks = true)
	testing.expect_value(t, serr.kind, plug.Error_Kind.None)
	defer uri_stat_destroy(&st)
	testing.expect_value(t, st.display_name, "hello.txt")
	testing.expect_value(t, st.size, i64(9))
	testing.expect(t, !st.is_dir)

	raw, rerr := uri_read_all(&h, child, 0, context.allocator, reject_symlinks = true)
	testing.expect_value(t, rerr.kind, plug.Error_Kind.None)
	defer delete(raw)
	testing.expect_value(t, string(raw), "hello saf")

	// Symlink placed inside sub_dir must be omitted from list_dir and rejected by uri_open when reject_symlinks=true.
	link_path, _ := filepath.join({sub_dir, "evil_link"}, context.temp_allocator)
	_ = os.symlink("/etc/hosts", link_path)

	entries, lerr := uri_list_dir(&h, sub_dir, context.allocator, reject_symlinks = true)
	testing.expect_value(t, lerr.kind, plug.Error_Kind.None)
	defer uri_entries_destroy(&entries)
	testing.expect_value(t, len(entries), 1)
	if len(entries) == 1 {
		testing.expect_value(t, entries[0].display_name, "hello.txt")
	}

	_, sym_err := uri_read_all(&h, link_path, 0, context.allocator, reject_symlinks = true)
	testing.expect_value(t, sym_err.kind, plug.Error_Kind.Policy_Denied)

	// Delete file.
	testing.expect_value(t, uri_delete(&h, child, reject_symlinks = true).kind, plug.Error_Kind.None)
}

@(test)
test_async_picker_hook_and_wake :: proc(t: ^testing.T) {
	woke := 0
	h: Host
	host_init(&h, {
		hooks = {
			pick_launch = proc(user: rawptr, host: ^Host, id: Pick_Request_Id, kind: Pick_Kind, opts: Pick_Options) -> plug.Error {
				_, _ = user, opts
				pick_complete(host, id, kind, false, {"content://com.android.providers/doc/1"})
				return {}
			},
		},
		on_wake = proc(u: rawptr) {
			(cast(^int)u)^ += 1
		},
		wake_user = &woke,
	})
	defer host_destroy(&h)

	id, err := pick_dir_async(&h, {persist_permission = true})
	testing.expect_value(t, err.kind, plug.Error_Kind.None)
	testing.expect_value(t, woke, 1)

	res, ok := pick_take(&h, id)
	testing.expect(t, ok)
	defer pick_result_destroy(&res)
	testing.expect(t, !res.cancelled)
	testing.expect_value(t, res.kind, Pick_Kind.Open_Directory)
	testing.expect_value(t, len(res.uris), 1)
	testing.expect_value(t, res.uris[0], "content://com.android.providers/doc/1")
}
