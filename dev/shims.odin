package dev

// Prebuilt native shim download/cache helpers for `chiib:dev`.
//
// Release builds publish `chiib-shims-linux-x86_64.tar.gz` containing the
// ThorVG vector shim, desktop/Android Luau shims, and Android FreeType +
// HarfBuzz archives at paths matching the repo layout. `chiib-ctl` extracts
// the cached archive into a fresh `vendor/chiib` so first runs skip the local
// C/C++ build; when unavailable/offline it falls back to building from source.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private = "file")
release_tag_for_version :: proc(version: string) -> string {
	v := strings.trim_space(version)
	if len(v) == 0 { return "" }
	if strings.has_prefix(v, "v") { return v }
	return fmt.aprintf("v%s", v, allocator = context.temp_allocator)
}

// shim_archive_url returns the release URL (or `$CHIIB_SHIMS_URL` override)
// for the prebuilt shim archive matching `CHIIB_VERSION`.
shim_archive_url :: proc(version: string, allocator := context.allocator) -> string {
	if u, ok := os.lookup_env("CHIIB_SHIMS_URL", context.temp_allocator); ok && len(u) > 0 {
		return strings.clone(u, allocator)
	}
	tag := release_tag_for_version(version)
	if len(tag) == 0 { return "" }
	return fmt.aprintf(
		"https://github.com/goddrinksjava/chiib/releases/download/%s/chiib-shims-linux-x86_64.tar.gz",
		tag, allocator = allocator,
	)
}

@(private = "file")
shim_cache_path :: proc(version: string, allocator := context.allocator) -> string {
	base := ""
	if xdg, ok := os.lookup_env("XDG_CACHE_HOME", context.temp_allocator); ok && len(xdg) > 0 {
		base = fmt.tprintf("%s/chiib", xdg)
	} else if home, ok := os.lookup_env("HOME", context.temp_allocator); ok && len(home) > 0 {
		base = fmt.tprintf("%s/.cache/chiib", home)
	}
	if len(base) == 0 { return "" }
	return fmt.aprintf("%s/chiib-shims-%s-linux-x86_64.tar.gz", base, version, allocator = allocator)
}

@(private = "file")
download_url_to_file :: proc(url, dest: string) -> bool {
	if curl, ok := find_tool_binary("curl", context.temp_allocator); ok {
		st, _, _, perr := os.process_exec(os.Process_Desc{
			command = {curl, "-fsSL", "--connect-timeout", "10", "--max-time", "180", "-o", dest, url},
		}, context.temp_allocator)
		return perr == nil && st.exit_code == 0
	}
	if wget, ok := find_tool_binary("wget", context.temp_allocator); ok {
		st, _, _, perr := os.process_exec(os.Process_Desc{
			command = {wget, "-q", "-O", dest, url},
		}, context.temp_allocator)
		return perr == nil && st.exit_code == 0
	}
	return false
}

// fetch_prebuilt_shims downloads (if not already cached) and extracts the
// prebuilt shim archive for `CHIIB_VERSION` into `chiib_root`. Returns true
// when extraction succeeded; callers re-check the required archives and fall
// back to a local build when files are still missing.
fetch_prebuilt_shims :: proc(chiib_root: string) -> bool {
	if len(chiib_root) == 0 { return false }
	if skip, ok := os.lookup_env("CHIIB_NO_SHIM_DOWNLOAD", context.temp_allocator); ok && len(skip) > 0 {
		return false
	}
	version := CHIIB_VERSION
	url := shim_archive_url(version, context.temp_allocator)
	if len(url) == 0 { return false }

	archive := shim_cache_path(version, context.temp_allocator)
	cleanup_archive := ""
	if len(archive) > 0 {
		if !os.exists(archive) {
			dir := filepath.dir(archive)
			_ = os.make_directory_all(dir)
			tmp := fmt.tprintf("%s.tmp.%d", archive, os.get_pid())
			fmt.printf("chiib: downloading prebuilt native shims (%s)...\n", release_tag_for_version(version))
			if !download_url_to_file(url, tmp) {
				_ = os.remove(tmp)
				return false
			}
			if os.rename(tmp, archive) != nil {
				_ = os.remove(tmp)
				return false
			}
		}
	} else {
		// No cache dir available (unusual): download to a temporary file.
		archive = fmt.tprintf("%s/.chiib-shims.%d.tar.gz", chiib_root, os.get_pid())
		cleanup_archive = archive
		fmt.printf("chiib: downloading prebuilt native shims (%s)...\n", release_tag_for_version(version))
		if !download_url_to_file(url, archive) {
			_ = os.remove(archive)
			return false
		}
	}
	defer if len(cleanup_archive) > 0 { _ = os.remove(cleanup_archive) }

	tar_bin, ok := find_tool_binary("tar", context.temp_allocator)
	if !ok { return false }
	st, _, _, perr := os.process_exec(os.Process_Desc{
		command = {tar_bin, "-xzf", archive, "-C", chiib_root},
	}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		if len(cleanup_archive) == 0 { _ = os.remove(archive) }
		return false
	}
	return true
}
