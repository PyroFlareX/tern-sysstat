-- Month grid arithmetic; pure, no os.* calls.
local M = {}

local MONTHS = {
	"January", "February", "March", "April", "May", "June",
	"July", "August", "September", "October", "November", "December",
}

function M.month_name(month)
	return MONTHS[month]
end

local function leap(y)
	return (y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0
end

function M.days_in_month(y, m)
	if m == 2 then
		return leap(y) and 29 or 28
	end
	return (m == 4 or m == 6 or m == 9 or m == 11) and 30 or 31
end

--- Day of week, 0 = Sunday (Sakamoto).
function M.weekday(y, m, d)
	local t = { 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 }
	if m < 3 then
		y = y - 1
	end
	return (y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400) + t[m] + d) % 7
end

--- Shifts (y, m) by `delta` months.
function M.shift(y, m, delta)
	local idx = y * 12 + (m - 1) + delta
	return math.floor(idx / 12), idx % 12 + 1
end

--- Names of the weekdays in column order.
function M.day_names(week_start)
	local all = { "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" }
	local out = {}
	for i = 0, 6 do
		out[#out + 1] = all[(week_start + i) % 7 + 1]
	end
	return out
end

--- Weeks of the month as rows of 7 cells `{day, month, year, current}`; days around the month come
--- from its neighbours so every row is full. `week_start` is 0 (Sunday) or 1 (Monday).
function M.grid(y, m, week_start)
	local lead = (M.weekday(y, m, 1) - week_start) % 7
	local py, pm = M.shift(y, m, -1)
	local ny, nm = M.shift(y, m, 1)
	local cells = {}
	local pdays = M.days_in_month(py, pm)
	for i = lead, 1, -1 do
		cells[#cells + 1] = { day = pdays - i + 1, month = pm, year = py, current = false }
	end
	for d = 1, M.days_in_month(y, m) do
		cells[#cells + 1] = { day = d, month = m, year = y, current = true }
	end
	local n = 1
	while #cells % 7 ~= 0 do
		cells[#cells + 1] = { day = n, month = nm, year = ny, current = false }
		n = n + 1
	end
	local weeks = {}
	for i = 1, #cells, 7 do
		local week = {}
		for j = i, i + 6 do
			week[#week + 1] = cells[j]
		end
		weeks[#weeks + 1] = week
	end
	return weeks
end

return M
