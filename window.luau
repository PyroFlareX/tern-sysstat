-- Window half: palette commands that open the panel, and the Task Manager hook.
local config = require("./lib/config")

local KIND = "sysstat.panel"

--- The panel's pane in the tab that has focus, if one is open. `panes()` spans the session, so the
--- tab has to be matched explicitly or toggle would close a panel on another tab.
local function find_panel(cx)
	local focused = cx.session:focused()
	local tab = focused and cx.session:tab_of(focused) or nil
	for _, p in ipairs(cx.session:panes()) do
		if p.kind == "plugin" and p.block == KIND then
			local ptab = cx.session:tab_of(p.pane)
			if tab == nil or ptab == nil or ptab == tab then
				return p.pane
			end
		end
	end
	return nil
end

local function corner()
	local cfg = config.load(tern, { "SYSSTAT_CORNER" })
	local c = config.get(cfg, "SYSSTAT_CORNER", "br")
	if c == "tl" or c == "tr" or c == "bl" or c == "br" then
		return c
	end
	return "br"
end

--- Opens the panel floating over the focused pane, or closes it when already open.
local function toggle(cx)
	local open = find_panel(cx)
	if open then
		cx.layout:close(open)
		return
	end
	local pane = cx:new_block(KIND, {}, "default", { focus = true })
	if not pane then
		cx:toast("error", "Sysstat panel is unavailable", "The host half of the plugin did not load.")
		return
	end
	local ok, err = cx.layout:float(pane, nil, corner(), { size = { 0.34, 0.9 } })
	if not ok then
		tern.log.warn("sysstat: could not float the panel: " .. tostring(err))
	end
end

tern.command({
	id = "toggle",
	title = "Sysstat: toggle panel",
	icon = "cpu",
	-- No default chord: every free one I tried collides with a preset. Bind one in settings (README).
	run = toggle,
})

tern.command({
	id = "split",
	title = "Sysstat: open beside",
	icon = "cpu",
	run = function(cx)
		cx:new_block(KIND, {}, "beside", { focus = true })
	end,
})

--- The panel's Task Manager button opens `sysstat://task-manager`. SYSSTAT_TASK_MANAGER replaces
--- Tern's own Processes block; it is split on whitespace (no shell, no quoting) into argv.
tern.route.link(function(link, cx)
	if link.url ~= "sysstat://task-manager" then
		return nil
	end
	local cfg = config.load(tern, { "SYSSTAT_TASK_MANAGER" })
	local cmd = config.get(cfg, "SYSSTAT_TASK_MANAGER")
	if cmd then
		local argv = {}
		for word in cmd:gmatch("%S+") do
			argv[#argv + 1] = word
		end
		-- A missing program raises; a program that runs and fails only reports in the callback.
		local ok, err = pcall(tern.process.run, argv, function(res)
			if res.status ~= 0 then
				tern.log.warn("sysstat: SYSSTAT_TASK_MANAGER exited " .. tostring(res.status))
			end
		end)
		if not ok then
			cx:toast("error", "Task Manager failed to start", tostring(err))
		end
	else
		cx.procs:open()
	end
	return { handled = true }
end)

-- Fill widths for the bars: host.luau cannot set inline styles, so it picks one of these classes.
do
	local rules = {}
	for i = 0, 100 do
		rules[#rules + 1] = string.format(".sysstat .bar .fill.w%d{width:%d%%}", i, i)
	end
	tern.css("widths", table.concat(rules, "\n"))
end
