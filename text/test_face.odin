package text

// Compiled-in Liberation Sans face (OFL) for headless tests — never a
// system font.

test_face_bytes := #load("testdata/fonts/LiberationSans-Regular.ttf")

// for_tests returns a Cache initialized with system fonts disabled and
// the compiled-in test face declared as Font_Id(1). Caller calls
// deinit(&cache).
for_tests :: proc(allocator := context.allocator) -> (cache: Cache, font: Font_Id) {
	cache.disable_system_fonts = true
	if init(&cache, allocator) != .None { return }
	f, err := declare_font_from_bytes(&cache, test_face_bytes)
	if err != .None {
		deinit(&cache)
		return Cache{}, FONT_NONE
	}
	return cache, f
}
