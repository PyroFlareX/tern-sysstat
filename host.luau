-- Host half: the `panel` block. Sampling lives in lib/sampler.luau and is shared by every panel.
local util = require("./lib/util")
local config = require("./lib/config")
local ring = require("./lib/ring")
local calendar = require("./lib/calendar")
local sampler = require("./lib/sampler")

local COLORS = { ok = "#6cb6ff", warn = "#f0c674", crit = "#f28b82", critical = "#f28b82", unknown = "#8a93a5" }
local blobs = {}


local function color(level)
	local cfg = sampler.config()
	if level == "ok" then
		return config.get(cfg, "SYSSTAT_COLOR_OK", COLORS.ok)
	elseif level == "warn" then
		return config.get(cfg, "SYSSTAT_COLOR_WARN", COLORS.warn)
	end
	return config.get(cfg, "SYSSTAT_COLOR_CRIT", COLORS.crit)
end

local function el(tag, class, text, children)
	return tern.ui.el(tag, { class = class, text = text }, children or {})
end

--- One ring gauge: the ring image with its icon over it, a value and a detail line.
local function gauge(cx, key, pct, level, glyph, value, detail)
	-- Blobs are keyed by (pane, whole percent, color): at most ~100 per color per panel, never one per tick.
	local cache = blobs[cx.pane]
	if not cache then
		cache = {}
		blobs[cx.pane] = cache
	end
	local hue = color(level)
	local ck = math.floor(util.clamp(pct, 0, 100) + 0.5) .. hue
	local blob = cache[ck]
	if not blob then
		blob = cx:blob(ring.svg(math.floor(util.clamp(pct, 0, 100) + 0.5), hue), "image/svg+xml")
		cache[ck] = blob
	end
	return tern.ui.el("div", { class = "gauge " .. level, key = key }, {
		tern.ui.el("div", { class = "ring" }, {
			tern.ui.node("image", { blob = blob, alt = "", w = ring.SIZE, h = ring.SIZE }),
			el("div", "ring-icon", glyph),
		}),
		el("div", "gauge-value", value),
		el("div", "gauge-detail", detail),
	})
end

--- A thin bar. Inline styles are dropped by Tern, so the fill width is a `w0`..`w100` class that
--- window.luau generates (tern.css).
local function bar(pct, level)
	local w = math.floor(util.clamp(pct, 0, 100) + 0.5)
	return tern.ui.el("div", { class = "bar " .. level }, {
		tern.ui.el("div", { class = "fill w" .. w }),
	})
end

local function gauges(cx, s)
	local rows = {}
	local top = {}
	top[#top + 1] = gauge(cx, "cpu", s.cpu, util.level(s.cpu), "CPU", util.num(s.cpu, 0) .. "%",
		s.cpu_temp ~= "" and ("CPU · " .. s.cpu_temp) or "CPU")
	local mem_pct = s.mem.total > 0 and 100 * s.mem.used / s.mem.total or 0
	top[#top + 1] = gauge(cx, "ram", mem_pct, util.level(mem_pct), "RAM", util.gib(s.mem.used, 1) .. "G",
		"of " .. util.gib(s.mem.total, 0) .. "G RAM")
	if s.disk then
		local pct = 100 * s.disk.used / s.disk.total
		top[#top + 1] = gauge(cx, "disk", pct, util.level(pct), "SSD", util.num(pct, 0) .. "%",
			util.gib(s.disk.used, 0) .. "/" .. util.gib(s.disk.total, 0) .. "G")
	else
		top[#top + 1] = gauge(cx, "disk", 0, "ok", "SSD", "—", "Disk n/a")
	end
	if s.battery then
		local lvl = util.battery_level(s.battery.percent, s.battery.status)
		local glyph = s.battery.status == "Charging" and "CHG" or "BAT"
		top[#top + 1] = gauge(cx, "bat", s.battery.percent, lvl, glyph, s.battery.percent .. "%", s.battery.status)
	end
	rows[#rows + 1] = tern.ui.el("div", { class = "gauge-row" }, top)

	local bottom = {}
	if s.gpu then
		local vpct = 100 * s.gpu.vram_used / s.gpu.vram_total
		bottom[#bottom + 1] = gauge(cx, "gpu", s.gpu.util, util.level(s.gpu.util), "GPU", util.num(s.gpu.util, 0) .. "%",
			s.gpu.temp ~= "" and ("GPU · " .. s.gpu.temp) or "GPU")
		bottom[#bottom + 1] = gauge(cx, "vram", vpct, util.level(vpct), "VRAM", util.gib(s.gpu.vram_used, 1) .. "G",
			"of " .. util.gib(s.gpu.vram_total, 0) .. "G VRAM")
	end
	if s.net then
		bottom[#bottom + 1] = gauge(cx, "net", s.net.percent, util.level(s.net.percent), "NET", "↓" .. util.rate(s.net.down),
			"↑" .. util.rate(s.net.up) .. " · " .. s.net.iface)
	end
	if #bottom > 0 then
		rows[#rows + 1] = tern.ui.el("div", { class = "gauge-row" }, bottom)
	end
	if s.net and s.net.info ~= "" then
		rows[#rows + 1] = el("div", "gauge-detail center", s.net.info)
	end
	return tern.ui.el("div", { class = "card gauges" }, rows)
end

local function swap(s)
	if s.mem.swap_total <= 0 then
		return nil
	end
	local pct = 100 * s.mem.swap_used / s.mem.swap_total
	return tern.ui.el("div", { class = "card swap" }, {
		tern.ui.el("div", { class = "line" }, {
			el("div", "row-name", "Swap"),
			el("div", "muted", util.gib(s.mem.swap_used, 1) .. " / " .. util.gib(s.mem.swap_total, 0) .. " GiB"),
		}),
		bar(pct, util.level(pct)),
	})
end

local function quota_card(s)
	if not s.quota then
		return nil
	end
	local kids = {
		tern.ui.el("div", { class = "line" }, {
			el("div", "llm-title", "LLM quota"),
			tern.ui.button("", { icon = "refresh", size = "sm", variant = "quiet", title = "Refresh", actions = { click = "refresh_quota" } }),
		}),
	}
	for _, w in ipairs(s.quota.windows) do
		kids[#kids + 1] = tern.ui.el("div", { class = "line" }, {
			el("div", "llm-section-title", w.title:upper()),
			el("div", "llm-section-title", w.resets),
		})
		if w.reason then
			kids[#kids + 1] = el("div", "llm-unavailable", w.reason)
		end
		for _, r in ipairs(w.rows) do
			local lvl = r.level == "critical" and "crit" or r.level
			kids[#kids + 1] = tern.ui.el("div", { class = "llm-limit", attrs = { title = r.tooltip } }, {
				tern.ui.el("div", { class = "line" }, { el("div", "", r.name), el("div", "llm-val " .. lvl, r.text) }),
				bar(r.used, lvl),
			})
		end
	end
	return tern.ui.el("div", { class = "card quota" }, kids)
end

local function calendar_card(s)
	local ws = tonumber(config.get(sampler.config(), "SYSSTAT_WEEK_START", "0")) or 0
	ws = ws == 1 and 1 or 0
	local weeks = calendar.grid(s.cal.year, s.cal.month, ws)
	local cells = {}
	for _, name in ipairs(calendar.day_names(ws)) do
		cells[#cells + 1] = el("div", "cal-name", name)
	end
	local t = s.today
	for _, week in ipairs(weeks) do
		for _, c in ipairs(week) do
			local cls = "cal-day"
			if not c.current then
				cls = cls .. " other"
			end
			if c.day == t.day and c.month == t.month and c.year == t.year then
				cls = cls .. " today"
			end
			cells[#cells + 1] = el("div", cls, tostring(c.day))
		end
	end
	return tern.ui.el("div", { class = "card calendar" }, {
		tern.ui.el("div", { class = "line" }, {
			tern.ui.button("‹", { size = "sm", variant = "quiet", title = "Previous month", actions = { click = "cal_prev" } }),
			tern.ui.button(calendar.month_name(s.cal.month) .. " " .. s.cal.year,
				{ size = "sm", variant = "quiet", title = "This month", actions = { click = "cal_today" } }),
			tern.ui.button("›", { size = "sm", variant = "quiet", title = "Next month", actions = { click = "cal_next" } }),
		}),
		tern.ui.el("div", { class = "cal-grid" }, cells),
	})
end

local function today()
	local d = os.date("*t")
	return { year = d.year, month = d.month, day = d.day }
end

tern.block.define("panel", {
	font = "sans",

	init = function(cx, args, saved)
		local t = today()
		local s = { cx = cx, today = t, cal = { year = t.year, month = t.month } }
		-- Drop this pane's ring blobs however the panel ends: its Close button, or the sampler
		-- noticing the block is gone.
		s.on_gone = function()
			blobs[cx.pane] = nil
		end
		sampler.subscribe(s)
		return s
	end,

	title = function(s)
		return "Sysstat"
	end,

	view = function(s, cx)
		local st = sampler.state()
		-- Re-read the date every render: a panel left open overnight would otherwise keep marking
		-- yesterday as today. The browsed month (s.cal) is left alone.
		s.today = today()
		-- The view reads sampler state and this panel's calendar month.
		local v = setmetatable({ cal = s.cal, today = s.today }, { __index = st })
		if not st.ready then
			return { main = tern.ui.col({ tern.ui.text({ tern.ui.span("Sampling…", "muted") }) }) }
		end
		local kids = {
			tern.ui.el("div", { class = "line header" }, {
				el("div", "heading", v.host),
				el("div", "muted", v.uptime),
			}),
			gauges(cx, v),
		}
		-- Optional cards are nil when absent; append in a fixed order.
		local swap_card, llm_card = swap(v), quota_card(v)
		if swap_card then
			kids[#kids + 1] = swap_card
		end
		if llm_card then
			kids[#kids + 1] = llm_card
		end
		kids[#kids + 1] = calendar_card(v)
		kids[#kids + 1] = tern.ui.el("div", { class = "line footer" }, {
			tern.ui.button("Task Manager", { icon = "cpu", actions = { click = "task_manager" } }),
			tern.ui.button("Close", { variant = "quiet", actions = { click = "close" } }),
		})
		return { main = tern.ui.col({ tern.ui.el("div", { class = "sysstat" }, kids) }) }
	end,

	event = function(s, ev, cx)
		local act = ev.act
		if act == "cal_prev" then
			s.cal.year, s.cal.month = calendar.shift(s.cal.year, s.cal.month, -1)
		elseif act == "cal_next" then
			s.cal.year, s.cal.month = calendar.shift(s.cal.year, s.cal.month, 1)
		elseif act == "cal_today" then
			s.today = today()
			s.cal = { year = s.today.year, month = s.today.month }
		elseif act == "refresh_quota" then
			pcall(sampler.refresh_quota)
		elseif act == "close" then
			sampler.unsubscribe(s)
			if s.on_gone then
				s.on_gone()
			end
			cx:exit(0)
		elseif act == "task_manager" then
			-- The window half claims this URL (tern.route.link) and opens the task manager.
			cx:open("sysstat://task-manager")
		end
	end,

	save = function(s)
		return nil
	end,
})
