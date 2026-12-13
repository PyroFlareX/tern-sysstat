-- LLM quota card model. Turns the usage endpoint's JSON (see README) into rows; no rendering here.
local util = require("./util")

local M = {}

M.WINDOWS = { { id = "5h", title = "5-hour window" }, { id = "7d", title = "7-day window" } }

local REASONS = {
	auth = "Quota unavailable: token rejected",
	endpoint = "Quota unavailable: endpoint",
	fixture = "Quota unavailable: fixture",
}

local function number(v)
	if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
		return nil
	end
	return v
end

--- Fraction of quota remaining in [0, 1] from whichever amount fields exist, else nil.
function M.remaining(amount)
	local r = number(amount.remainingFraction)
	if r then
		return util.clamp(r, 0, 1)
	end
	local u = number(amount.usedFraction)
	if u then
		return util.clamp(1 - u, 0, 1)
	end
	local used, limit = number(amount.used), number(amount.limit)
	if used and limit and limit > 0 then
		return util.clamp(1 - used / limit, 0, 1)
	end
	return nil
end

--- "anthropic=Claude,openai-codex=Codex" -> { anthropic = "Claude", ... }.
function M.renames(text)
	local out = {}
	for pair in (text or ""):gmatch("[^,]+") do
		local key, label = pair:match("^%s*([^=]-)%s*=%s*(.-)%s*$")
		if key and key ~= "" and label ~= "" then
			out[key] = label
		end
	end
	return out
end

local function array(v)
	return type(v) == "table" and v or {}
end

--- Builds `{ windows = { { id, title, resets, reason, rows = { { name, used, level, tooltip } } } } }`.
--- Several reports for one provider and window (multiple accounts) collapse to the tightest.
function M.build(payload, now_ms, renames)
	renames = renames or {}
	local reports = payload.reports
	local err = payload.error
	if type(reports) ~= "table" then
		reports, err = {}, err or "endpoint"
	end
	local windows = {}
	for _, w in ipairs(M.WINDOWS) do
		local rows, order, resets = {}, {}, {}
		for _, report in ipairs(reports) do
			if type(report) == "table" then
				local provider = tostring(report.provider or "unknown")
				for _, limit in ipairs(array(report.limits)) do
					local window = type(limit) == "table" and limit.window
					if type(window) == "table" and window.id == w.id then
						local reset = number(window.resetsAt)
						if reset then
							resets[#resets + 1] = reset
						end
						local label = tostring(limit.label or limit.id or "quota")
						local row = {
							provider = provider,
							label = label,
							remaining = M.remaining(type(limit.amount) == "table" and limit.amount or {}),
							reset = reset,
							status = tostring(limit.status or ""),
						}
						local key = provider .. "\0" .. label
						local cur = rows[key]
						if cur == nil then
							rows[key] = row
							order[#order + 1] = key
						elseif row.remaining ~= nil and (cur.remaining == nil or row.remaining < cur.remaining) then
							rows[key] = row
						end
					end
				end
			end
		end
		table.sort(order)
		local out, seen = {}, {}
		for _, key in ipairs(order) do
			local r = rows[key]
			local used, text, level
			if r.remaining == nil then
				used, text, level = 0, "?", "unknown"
			else
				used = util.clamp(math.floor(100 * (1 - r.remaining) + 0.5), 0, 100)
				text = used .. "%"
				level = used >= 90 and "critical" or (used >= 50 and "warn" or "ok")
			end
			local reset = r.reset and util.until_ms(r.reset, now_ms) or "unknown"
			local name = renames[r.provider] or r.provider
			seen[name] = (seen[name] or 0) + 1
			out[#out + 1] = {
				name = name,
				label = r.label,
				used = used,
				text = text,
				level = level,
				tooltip = string.format("%s · %s · %s · resets in %s", r.provider, r.label,
					r.status ~= "" and r.status or "unknown", reset),
			}
		end
		-- A provider often reports several limits (e.g. a per-model weekly cap): keep same-named
		-- rows distinguishable instead of drawing two identical rows. Labels often repeat the
		-- provider name ("Claude 7 Day"), so that prefix is dropped.
		for _, row in ipairs(out) do
			if seen[row.name] > 1 and row.label ~= "" then
				local suffix = row.label
				local lower = row.name:lower()
				if suffix:lower():sub(1, #lower) == lower then
					suffix = util.trim(suffix:sub(#lower + 1))
				end
				if suffix ~= "" then
					row.name = row.name .. " · " .. suffix
				end
			end
		end
		local soonest
		for _, t in ipairs(resets) do
			if t > now_ms and (soonest == nil or t < soonest) then
				soonest = t
			end
		end
		windows[#windows + 1] = {
			id = w.id,
			title = w.title,
			resets = soonest and ("resets " .. util.until_ms(soonest, now_ms)) or "",
			rows = out,
			reason = #out == 0 and (REASONS[tostring(err)] or "No limits") or nil,
		}
	end
	return { windows = windows }
end

return M
