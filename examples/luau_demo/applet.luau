--!strict
-- Embedded Luau applet for examples/luau_demo (script-owned state).
-- Edit and save this file while luau_demo is running, then push it explicitly
-- with `chiib push examples/luau_demo/applet.luau` (or click Reload in the app).
-- State is preserved via `chiib.schema`, and syntax/runtime errors are isolated
-- without crashing Odin.

type State = {
	count: number,
	name: string,
	dark_badge: boolean,
	progress: number,
	greeting: string?,
	ping_count: number,
}

local s = chiib.schema
local schema: Schema<State> = s.object({
	count      = s.number(0),
	name       = s.string("chiib"),
	dark_badge = s.boolean(true),
	progress   = s.number(0.35),
	greeting   = s.nullable(s.string()),
	ping_count = s.number(0),
})

local function frame(state: State)
	ui.column({ width = ui.fill(), height = ui.fill(), pad = ui.pad(16), gap = 12 }, function()
		wdg.text("Luau Applet (edit examples/luau_demo/applet.luau live!)", "title")

		wdg.card(ui.key("counter_card"), function()
			ui.column({ width = ui.fill(), gap = 10 }, function()
				ui.row({ width = ui.fill(), gap = 8, cross = "center" }, function()
					wdg.text("Count: " .. tostring(state.count))
					ui.spacer()
					if wdg.button(ui.key("dec"), "-1") then state.count -= 1 end
					if wdg.button(ui.key("inc"), "+1") then state.count += 1 end
					if wdg.button(ui.key("reset"), "Reset") then state.count = 0 end
				end)

				local next_name, _changed, _committed = wdg.text_input(ui.key("name_in"), state.name, { placeholder = "Your name..." })
				state.name = next_name

				local next_prog, _ = wdg.slider(ui.key("prog_sl"), state.progress, 0, 1)
				state.progress = next_prog
				wdg.progress(ui.key("prog_bar"), state.progress)

				local next_chk, _ = wdg.checkbox(ui.key("badge_chk"), "Show accent status badge", state.dark_badge)
				state.dark_badge = next_chk

				ui.row({ width = ui.fill(), gap = 8, cross = "center" }, function()
					if wdg.button(ui.key("greet"), "Call Plugin: host.greet") then
						local res, err = plugin.call("host", "greet", state.name)
						if err ~= nil then
							state.greeting = "Denied: " .. err
						else
							state.greeting = tostring(res)
						end
					end

					if wdg.button(ui.key("delay_ping"), "Timer (+500ms)") then
						task.delay(500, function(st: State)
							st.ping_count += 1
						end)
					end

					if state.dark_badge then
						wdg.badge("Timers fired: " .. tostring(state.ping_count), "accent")
					end
				end)

				if state.greeting ~= nil then
					wdg.text(state.greeting, "caption")
				end
			end)
		end)

		-- Custom Odin widget invoked directly from Luau:
		chiib.call("odin_status_pill", "Odin widget called from Luau", state.count)
	end)
end

return {
	schema = schema,
	frame  = frame,
}
