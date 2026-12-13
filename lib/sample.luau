-- Parsers for /proc, sysfs and command output. Pure string -> value functions: the host half
-- reads the files and feeds them in.
local util = require("./util")

local M = {}

--- Aggregate jiffies of the first `cpu` line of /proc/stat: busy and total, else nil.
function M.parse_cpu(stat)
	local line = (stat or ""):match("^cpu%s+([^\n]+)")
	if not line then
		return nil
	end
	local f = {}
	for n in line:gmatch("%d+") do
		f[#f + 1] = tonumber(n)
	end
	if #f < 4 then
		return nil
	end
	local total = 0
	for i = 1, math.min(#f, 8) do -- user..steal; guest time is already inside user
		total = total + f[i]
	end
	local idle = f[4] + (f[5] or 0)
	return { busy = total - idle, total = total }
end

--- CPU percentage between two `parse_cpu` samples, 0 when there is no interval.
function M.cpu_percent(prev, cur)
	if not prev or not cur then
		return 0
	end
	local dt = cur.total - prev.total
	if dt <= 0 then
		return 0
	end
	return util.clamp(100 * (cur.busy - prev.busy) / dt, 0, 100)
end

--- Memory in bytes from /proc/meminfo: total, used (total - available), swap total and used.
function M.parse_meminfo(text)
	local kb = {}
	for k, v in (text or ""):gmatch("(%w+):%s+(%d+)") do
		kb[k] = tonumber(v) * 1024
	end
	local total = kb.MemTotal or 0
	local avail = kb.MemAvailable or kb.MemFree or 0
	local swap_total = kb.SwapTotal or 0
	return {
		total = total,
		used = math.max(0, total - avail),
		swap_total = swap_total,
		swap_used = math.max(0, swap_total - (kb.SwapFree or 0)),
	}
end

--- `stat -f -c "%S %b %f" PATH` (fragment size, blocks, free blocks) -> used, total bytes, or nil.
--- This is statvfs, which stays right on Btrfs where df-style accounting is not. A zero fragment
--- size or a free count past the block count is treated as no sample: both would make the disk
--- gauge divide by zero or report negative usage.
function M.parse_statfs(text)
	local frsize, blocks, free = (text or ""):match("^%s*(%d+)%s+(%d+)%s+(%d+)")
	frsize, blocks, free = tonumber(frsize), tonumber(blocks), tonumber(free)
	if not frsize or frsize <= 0 or not blocks or blocks == 0 or not free or free > blocks then
		return nil
	end
	return { used = (blocks - free) * frsize, total = blocks * frsize }
end

--- Seconds from /proc/uptime.
function M.parse_uptime(text)
	return tonumber((text or ""):match("^(%d+)"))
end

--- Default-route interface name from /proc/net/route: a zero destination with RTF_UP set.
--- RTF_UP is bit 0 (0x1); a zero-destination route without it is not usable.
function M.default_iface(route)
	local first = true
	for line in (route or ""):gmatch("[^\n]+") do
		if first then
			first = false
		else
			local f = {}
			for w in line:gmatch("%S+") do
				f[#f + 1] = w
			end
			local flags = tonumber(f[4] or "", 16)
			if f[2] == "00000000" and flags and flags % 2 == 1 then
				return f[1]
			end
		end
	end
	return nil
end

--- Negotiated Wi-Fi bitrate in Mbit/s from `iw dev X link`, the larger of rx and tx.
function M.parse_iw_bitrate(text)
	local best
	for text_rate in (text or ""):gmatch("bitrate:%s*([%d.]+)%s*MBit/s") do
		local rate = tonumber(text_rate)
		if rate and (not best or rate > best) then
			best = rate
		end
	end
	return best
end

--- Network ring: the busier direction as a percentage of the link capacity (bytes/s).
function M.net_percent(down, up, capacity_bytes)
	if capacity_bytes <= 0 then
		return 0
	end
	return util.clamp(100 * math.max(down, up) / capacity_bytes, 0, 100)
end

--- First local IPv4 from `ip -4 -o addr show IFACE`.
function M.parse_ip(text)
	return (text or ""):match("inet (%d+%.%d+%.%d+%.%d+)")
end

--- nvidia-smi csv rows (`name,util,mem.used MiB,mem.total MiB,temp`) -> list of GPU tables.
function M.parse_nvidia(text)
	local out = {}
	for line in (text or ""):gmatch("[^\n]+") do
		local f = {}
		for part in (line .. ","):gmatch("%s*([^,]*),") do
			f[#f + 1] = util.trim(part)
		end
		if #f >= 5 and tonumber(f[2]) and tonumber(f[3]) and tonumber(f[4]) and tonumber(f[4]) > 0 then
			local used, total = tonumber(f[3]) * 1048576, tonumber(f[4]) * 1048576
			local temp = tonumber(f[5])
			out[#out + 1] = {
				name = f[1],
				util = tonumber(f[2]),
				vram_used = used,
				vram_total = total,
				-- %d needs an integer-representable value; nvidia-smi can report fractions.
				temp = temp and string.format("%d°C", math.floor(temp + 0.5)) or "",
			}
		end
	end
	return out
end

--- "55°C" from a hwmon reading in millidegrees; "" when there is none.
function M.temp_label(milli)
	if not milli then
		return ""
	end
	return string.format("%d°C", math.floor(milli / 1000 + 0.5))
end

return M
