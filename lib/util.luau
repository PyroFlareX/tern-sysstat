-- Pure helpers shared by both plugin halves. Plain Lua: no Tern globals, no Luau-only syntax,
-- so tests/ can run it under stock Lua.
local M = {}

local GIB = 1073741824

function M.trim(s)
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.clamp(n, lo, hi)
	if n < lo then
		return lo
	end
	if n > hi then
		return hi
	end
	return n
end

--- Round half away from zero to `d` decimals.
function M.round(n, d)
	local m = 10 ^ (d or 0)
	local scaled = n * m
	if scaled < 0 then
		return -math.floor(-scaled + 0.5) / m
	end
	return math.floor(scaled + 0.5) / m
end

--- `n` with at most `d` decimals and no trailing zeros: 3.0 -> "3", 3.25 -> "3.3" (d = 1).
--- The trim is separator-agnostic because `string.format` follows the numeric locale.
function M.num(n, d)
	local s = string.format("%." .. (d or 0) .. "f", M.round(n, d or 0))
	if s:find("[,%.]") then
		s = s:gsub("0+$", ""):gsub("[,%.]$", "")
	end
	return s
end

function M.gib(bytes, d)
	return M.num(bytes / GIB, d or 0)
end

--- Ring/bar level for a 0-100 percentage: ok, warn from 70, crit from 90.
function M.level(pct)
	if pct >= 90 then
		return "crit"
	end
	if pct >= 70 then
		return "warn"
	end
	return "ok"
end

--- Battery ring level. It only warns while discharging, at 30% and 15%.
function M.battery_level(percent, status)
	if status ~= "Discharging" then
		return "ok"
	end
	if percent <= 15 then
		return "crit"
	end
	if percent <= 30 then
		return "warn"
	end
	return "ok"
end

--- "up 3d 4h", "up 5h 12m", "up 7m".
function M.uptime(seconds)
	seconds = math.floor(seconds)
	local d = math.floor(seconds / 86400)
	local h = math.floor(seconds % 86400 / 3600)
	local m = math.floor(seconds % 3600 / 60)
	if d > 0 then
		return string.format("up %dd %dh", d, h)
	end
	if h > 0 then
		return string.format("up %dh %dm", h, m)
	end
	return string.format("up %dm", m)
end

--- Time from `now_ms` until `at_ms`: "12m", "3h 5m", "2d 4h". Past times are "0m".
function M.until_ms(at_ms, now_ms)
	local seconds = math.max(0, math.floor((at_ms - now_ms) / 1000))
	if seconds < 3600 then
		return string.format("%dm", math.floor(seconds / 60))
	end
	if seconds < 86400 then
		return string.format("%dh %dm", math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
	end
	return string.format("%dd %dh", math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600))
end

--- Bytes per second as "1.5M", "320K", "12B".
function M.rate(bps)
	if bps >= 1e9 then
		return string.format("%.1fG", bps / 1e9)
	end
	if bps >= 1e6 then
		return string.format("%.1fM", bps / 1e6)
	end
	if bps >= 1e3 then
		return string.format("%.1fK", bps / 1e3)
	end
	return string.format("%.0fB", bps)
end

return M
