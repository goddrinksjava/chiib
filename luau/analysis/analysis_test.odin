package luau_analysis

import "core:strings"
import "core:testing"

@(test)
test_valid_chiib_script_typechecks_clean :: proc(t: ^testing.T) {
	ck: Checker
	testing.expect(t, checker_init(&ck), "checker_init loads chiib.d.luau")
	defer checker_deinit(&ck)

	src := `
--!strict
local function frame(state: { count: number })
	ui.column({ width = ui.fill(), height = ui.fill(), pad = ui.pad(12), gap = 8 }, function()
		wdg.text("Count: " .. tostring(state.count), "title")
		if wdg.button(ui.key("inc"), "Increment") then
			state.count += 1
		end
		wdg.progress(ui.key("p"), 0.5)
	end)
end
return { frame = frame }
`
	diags := check(&ck, "valid.luau", src)
	defer diagnostics_destroy(diags)
	testing.expect(t, !has_errors(diags), "valid chiib script has zero type errors")
}

@(test)
test_typed_schema_and_state_typecheck_clean :: proc(t: ^testing.T) {
	ck: Checker
	testing.expect(t, checker_init(&ck))
	defer checker_deinit(&ck)

	src := `
--!strict
type Item = { title: string }
type State = {
	count: number,
	items: { Item },
	selected: string?,
	tag: number | string,
}

local s = chiib.schema
local item_schema: Schema<Item> = s.object({ title = s.string("") })
local schema: Schema<State> = s.object({
	count = s.number(0),
	items = s.array(item_schema),
	selected = s.nullable(s.string()),
	tag = s.union(s.number(1), s.string("")),
})

local initial: State = s.default(schema)
local migrated: State = s.migrate(schema, {})

local function frame(state: State)
	state.count += initial.count + migrated.count
	wdg.text(tostring(state.count))
end

return { schema = schema, frame = frame }
`
	diags := check(&ck, "typed_schema.luau", src)
	defer diagnostics_destroy(diags)
	testing.expect(t, !has_errors(diags), "typed schema and State typecheck clean")
	for d in diags {
		if d.severity == .Error {
			testing.expectf(t, false, "unexpected diagnostic: %s", d.message)
		}
	}

	bad_src := `
--!strict
local s = chiib.schema
local schema = s.array(s.string())
local n: number = s.default(schema)
`
	bad_diags := check(&ck, "bad_schema_value_type.luau", bad_src)
	defer diagnostics_destroy(bad_diags)
	testing.expect(t, has_errors(bad_diags), "schema.default carries its element type")
}

@(test)
test_catches_hallucinated_option_and_wrong_arg_type :: proc(t: ^testing.T) {
	ck: Checker
	testing.expect(t, checker_init(&ck))
	defer checker_deinit(&ck)

	bad_src := `
--!strict
local function frame()
	ui.column({ width = ui.fill(), padding = 12 }, function()
		wdg.progress(ui.key("p"), "not-a-number")
	end)
end
return { frame = frame }
`
	diags := check(&ck, "bad.luau", bad_src)
	defer diagnostics_destroy(diags)
	testing.expect(t, has_errors(diags), "bad script produces static type errors")
	found_type_err := false
	for d in diags {
		if d.severity == .Error && (strings.contains(d.message, "string") || strings.contains(d.message, "padding")) {
			found_type_err = true
		}
	}
	testing.expect(t, found_type_err, "diagnostic mentions mismatched type or property")
}
