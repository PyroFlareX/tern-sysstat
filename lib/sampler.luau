-- The shared sampler: one timer loop for the whole host VM, however many panels are open.
-- Fast values (CPU, RAM, GPU, network rates) refresh every `interval` ms; slow ones (disk, battery,
-- temperature, uptime, link speed, network info) every 30 s; the quota card on its own period.
local util = require("./util")
local config = require("./config")
local sample = require("./sample")
local quota = require("./quota")

local M = {}

local SLOW_MS = 30000
local PUBLIC_IP_MS = 600000

local cfg = {}
local state = {
	ready = false,
	host = "",
	uptime = "",
	cpu = 0,
	cpu_temp = "",
	mem = { total = 0, used = 0, swap_total = 0, swap_used = 0 },
	disk = nil,
	battery = nil,
	gpu = nil,
	net = nil,
	quota = nil, -- nil: card hidden; else { windows = ... } from quota.build
	quota_busy = false,
}
local subscribers = {} -- block state -> true
local running = false
local last_slow = -math.huge
local last_quota = -math.huge
local cpu_prev
local net_prev
local nvidia_ok = true
local nvidia_busy = false
local disk_busy = false
local link_mbps
local demo -- set when SYSSTAT_DEMO names a readable JSON snapshot: no sampling, fixed values
local net_extra = { iface = "", name = "", ip = "", public = "", public_at = -math.huge }

local function read(path)
	local ok, text = pcall(tern.fs.read, path, 262144)
	if ok then
		return text
	end
	return nil
end

local function read_int(path)
	local t = read(path)
	return t and tonumber(util.trim(t)) or nil
end

local function list(path)
	local ok, names = pcall(tern.fs.list, path)
	return ok and names or {}
end

--- Runs argv; calls cb(stdout) on success, nothing on any failure.
local function run(argv, cb, timeout_ms)
	pcall(tern.process.run, argv, { timeout_ms = timeout_ms or 3000 }, function(res)
		if res.status == 0 then
			cb(res.stdout)
		end
	end)
end

function M.config()
	return cfg
end

function M.state()
	return state
end

--- Loads settings. Called once per host VM start and again on `reload`.
function M.configure()
	cfg = config.load(tern, config.KEYS)
	local h = config.get(cfg, "SYSSTAT_HOSTNAME")
	state.host = h or util.trim(read("/proc/sys/kernel/hostname") or "")
	link_mbps = tonumber(config.get(cfg, "SYSSTAT_NET_MAX_MBPS", ""))
	local path = config.get(cfg, "SYSSTAT_DEMO")
	demo = nil
	if path then
		local text = read(path)
		local ok, snap = pcall(tern.json.decode, text or "")
		if ok and type(snap) == "table" and not snap[1] then
			demo = snap
		else
			tern.log.warn("sysstat: SYSSTAT_DEMO is not readable JSON: " .. path)
		end
	end
end

--- Applies a `SYSSTAT_DEMO` snapshot: preview and screenshot data with no machine values in it.
local function apply_demo()
	local d = demo
	if not d then
		return
	end
	if d.host then
		state.host = d.host
	end
	state.uptime = d.uptime or state.uptime
	state.cpu = d.cpu or 0
	state.cpu_temp = d.cpu_temp or ""
	if type(d.mem) == "table" then
		state.mem = d.mem
	end
	state.disk = d.disk
	state.battery = d.battery
	state.gpu = d.gpu
	state.net = d.net
	state.ready = true
end

local function sample_cpu_temp()
	local wanted = config.get(cfg, "SYSSTAT_CPU_SENSOR")
	local names = wanted and { wanted } or { "k10temp", "coretemp", "zenpower", "cpu_thermal" }
	local by_name = {}
	for _, dir in ipairs(list("/sys/class/hwmon")) do
		local name = read("/sys/class/hwmon/" .. dir .. "/name")
		if name and by_name[util.trim(name)] == nil then
			by_name[util.trim(name)] = "/sys/class/hwmon/" .. dir
		end
	end
	for _, name in ipairs(names) do
		if by_name[name] then
			return sample.temp_label(read_int(by_name[name] .. "/temp1_input"))
		end
	end
	return ""
end

local function sample_battery()
	local root = "/sys/class/power_supply"
	local wanted = config.get(cfg, "SYSSTAT_BATTERY")
	local names = {}
	if wanted then
		names[1] = wanted
	else
		for _, n in ipairs(list(root)) do
			if n:match("^BAT") then
				names[#names + 1] = n
			end
		end
	end
	for _, n in ipairs(names) do
		local cap = read_int(root .. "/" .. n .. "/capacity")
		local status = read(root .. "/" .. n .. "/status")
		if cap and status then
			return { percent = cap, status = util.trim(status) }
		end
	end
	return nil
end

local function sample_amdgpu()
	local wanted = config.get(cfg, "SYSSTAT_GPU")
	local best
	for _, card in ipairs(list("/sys/class/drm")) do
		if card:match("^card%d+$") and (not wanted or wanted == card) then
			local dev = "/sys/class/drm/" .. card .. "/device"
			local busy = read_int(dev .. "/gpu_busy_percent")
			local total = read_int(dev .. "/mem_info_vram_total")
			local used = read_int(dev .. "/mem_info_vram_used")
			if busy and total and total > 0 and used and (not best or total > best.vram_total) then
				local temp = ""
				for _, hw in ipairs(list(dev .. "/hwmon")) do
					local milli = read_int(dev .. "/hwmon/" .. hw .. "/temp1_input")
					if milli then
						temp = sample.temp_label(milli)
						break
					end
				end
				best = { name = card, util = busy, vram_used = used, vram_total = total, temp = temp }
			end
		end
	end
	return best
end

local function poll_nvidia()
	if not nvidia_ok or nvidia_busy then
		return
	end
	nvidia_busy = true
	local ok = pcall(tern.process.run, {
		"nvidia-smi",
		"--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu",
		"--format=csv,noheader,nounits",
	}, { timeout_ms = 3000 }, function(res)
		nvidia_busy = false
		local gpus = res.status == 0 and sample.parse_nvidia(res.stdout) or {}
		local want = tonumber(config.get(cfg, "SYSSTAT_GPU", "0")) or 0
		state.gpu = gpus[want + 1]
		if not state.gpu and #gpus == 0 then
			nvidia_ok = false
		end
	end)
	if not ok then
		nvidia_busy = false
		nvidia_ok = false
	end
end

local function net_iface()
	return config.get(cfg, "SYSSTAT_NET_IFACE") or sample.default_iface(read("/proc/net/route") or "")
end

local function sample_net(now)
	local iface = net_iface()
	if not iface then
		state.net = nil
		net_prev = nil
		return
	end
	local rx = read_int("/sys/class/net/" .. iface .. "/statistics/rx_bytes")
	local tx = read_int("/sys/class/net/" .. iface .. "/statistics/tx_bytes")
	if not rx or not tx then
		state.net = nil
		net_prev = nil
		return
	end
	local down, up = 0, 0
	if net_prev and net_prev.iface == iface and now > net_prev.at then
		local dt = (now - net_prev.at) / 1000
		down, up = math.max(0, rx - net_prev.rx) / dt, math.max(0, tx - net_prev.tx) / dt
	end
	net_prev = { iface = iface, rx = rx, tx = tx, at = now }
	local capacity = (link_mbps or 1000) * 1e6 / 8
	state.net = {
		iface = iface,
		down = down,
		up = up,
		percent = sample.net_percent(down, up, capacity),
		info = state.net and state.net.iface == iface and state.net.info or "",
	}
end

local function refresh_link_speed()
	if config.get(cfg, "SYSSTAT_NET_MAX_MBPS") then
		return
	end
	local iface = state.net and state.net.iface
	if not iface then
		return
	end
	local speed = read_int("/sys/class/net/" .. iface .. "/speed")
	if speed and speed > 0 then
		link_mbps = speed
		return
	end
	link_mbps = nil
	run({ "iw", "dev", iface, "link" }, function(out)
		link_mbps = sample.parse_iw_bitrate(out)
	end, 2000)
end

local function refresh_net_info(now)
	if not config.flag(cfg, "SYSSTAT_NET_INFO") or not state.net then
		if state.net then
			state.net.info = ""
		end
		return
	end
	local iface = state.net.iface
	-- Name and IP belong to the interface they were sampled on: a failed or late command must not
	-- label a new interface with the previous one's values.
	if net_extra.iface ~= iface then
		net_extra = { iface = iface, name = "", ip = "", public = "", public_at = -math.huge }
	end
	run({ "nmcli", "-t", "-g", "GENERAL.CONNECTION", "device", "show", iface }, function(out)
		local name = util.trim(out)
		net_extra.name = (name ~= "" and name ~= "--") and name or iface
	end, 2000)
	run({ "ip", "-4", "-o", "addr", "show", iface }, function(out)
		net_extra.ip = sample.parse_ip(out) or ""
	end, 2000)
	if now - net_extra.public_at >= PUBLIC_IP_MS then
		net_extra.public_at = now
		local url = config.get(cfg, "SYSSTAT_PUBLIC_IP_URL", "https://api.ipify.org")
		tern.fetch(url, { timeout_ms = 3000 }, function(res)
			if res.status == 200 then
				net_extra.public = util.trim(res.body:sub(1, 64))
			end
		end)
	end
	local parts = {}
	for _, p in ipairs({ net_extra.name, net_extra.ip, net_extra.public }) do
		if p ~= "" then
			parts[#parts + 1] = p
		end
	end
	if state.net then
		state.net.info = table.concat(parts, "  ·  ")
	end
end

local function sample_disk()
	if disk_busy then
		return
	end
	disk_busy = true
	local path = config.get(cfg, "SYSSTAT_DISK_PATH", "/")
	local ok = pcall(tern.process.run, { "stat", "-f", "-c", "%S %b %f", path }, { timeout_ms = 3000 }, function(res)
		disk_busy = false
		state.disk = res.status == 0 and sample.parse_statfs(res.stdout) or nil
	end)
	if not ok then
		disk_busy = false
		state.disk = nil
	end
end

local function slow(now)
	local up = sample.parse_uptime(read("/proc/uptime") or "")
	state.uptime = up and util.uptime(up) or ""
	state.cpu_temp = sample_cpu_temp()
	state.battery = sample_battery()
	sample_disk()
	refresh_link_speed()
	refresh_net_info(now)
end

local function parse_payload(text)
	local ok, payload = pcall(tern.json.decode, text)
	if ok and type(payload) == "table" and not payload[1] then
		return payload
	end
	return nil
end

local function token()
	local t = config.get(cfg, "LLM_USAGE_TOKEN")
	local file = config.get(cfg, "LLM_USAGE_TOKEN_FILE")
	if not t and file then
		if file:sub(1, 2) == "~/" then
			file = (tern.getenv("HOME") or "") .. file:sub(2)
		end
		local text = read(file)
		t = text and util.trim(text:match("[^\r\n]*") or "") or nil
	end
	return t
end

--- Fetches the quota payload and stores the card model; a no-op without a URL or fixture.
function M.refresh_quota()
	local fixture = config.get(cfg, "LLM_USAGE_FIXTURE")
	local url = config.get(cfg, "LLM_USAGE_URL")
	if not fixture and not url then
		state.quota = nil
		return
	end
	local renames = quota.renames(config.get(cfg, "LLM_USAGE_PROVIDERS", ""))
	local function done(payload)
		state.quota_busy = false
		state.quota = quota.build(payload, os.time() * 1000, renames)
		M.notify()
	end
	if fixture then
		local text = read(fixture)
		done(text and parse_payload(text) or { reports = {}, error = "fixture" })
		return
	end
	if state.quota_busy then
		return
	end
	state.quota_busy = true
	local headers = { Accept = "application/json" }
	local t = token()
	if t then
		headers.Authorization = "Bearer " .. t
	end
	local timeout = (tonumber(config.get(cfg, "LLM_USAGE_TIMEOUT", "5")) or 5) * 1000
	local ok = pcall(tern.fetch, url, { headers = headers, timeout_ms = timeout }, function(res)
		if res.error then
			done({ reports = {}, error = "endpoint" })
		elseif res.status == 401 or res.status == 403 then
			done({ reports = {}, error = "auth" })
		elseif res.status ~= 200 then
			done({ reports = {}, error = "endpoint" })
		else
			done(parse_payload(res.body) or { reports = {}, error = "endpoint" })
		end
	end)
	if not ok then
		done({ reports = {}, error = "endpoint" })
	end
end

local function fast(now)
	local cur = sample.parse_cpu(read("/proc/stat") or "")
	if cur then
		state.cpu = sample.cpu_percent(cpu_prev, cur)
		cpu_prev = cur
	end
	state.mem = sample.parse_meminfo(read("/proc/meminfo") or "")
	sample_net(now)
	local amd = sample_amdgpu()
	if amd then
		state.gpu = amd
	else
		poll_nvidia()
	end
end

--- Whether `pane` still exists on this host. Unknown (the call failed) counts as alive, so a
--- transient error never silently unsubscribes a live panel.
local function pane_alive(pane)
	local ok, panes = pcall(tern.pane.list)
	if not ok then
		return true
	end
	for _, p in ipairs(panes) do
		if p.pane == pane then
			return true
		end
	end
	return false
end

--- Re-renders every subscribed panel. A panel whose block is gone drops out; a live panel that
--- failed once is kept and retried on the next tick.
function M.notify()
	for sub in pairs(subscribers) do
		local ok, err = pcall(sub.cx.render, sub.cx)
		if not ok then
			if pane_alive(sub.cx.pane) then
				tern.log.warn("sysstat: render failed, keeping panel: " .. tostring(err))
			else
				subscribers[sub] = nil
				if sub.on_gone then
					pcall(sub.on_gone)
				end
			end
		end
	end
end

local function interval()
	return util.clamp(tonumber(config.get(cfg, "SYSSTAT_INTERVAL", "2000")) or 2000, 500, 60000)
end

local function tick()
	if next(subscribers) == nil then
		running = false
		return
	end
	local now = tern.now()
	pcall(fast, now)
	if now - last_slow >= SLOW_MS then
		last_slow = now
		pcall(slow, now)
	end
	local period = util.clamp(tonumber(config.get(cfg, "LLM_USAGE_INTERVAL", "120")) or 120, 5, 86400) * 1000
	if now - last_quota >= period then
		last_quota = now
		pcall(M.refresh_quota)
	end
	state.ready = true
	M.notify()
	if next(subscribers) == nil then
		running = false
		return
	end
	tern.timer(interval(), tick)
end

--- Registers a panel and makes sure the loop runs. The first tick is immediate.
--- In demo mode nothing is sampled: the snapshot is applied and only the quota card still refreshes.
function M.subscribe(sub)
	subscribers[sub] = true
	if running then
		-- The loop is already ticking; give the new panel the current state without waiting a period.
		tern.timer(0, M.notify)
		return
	end
	running = true
	M.configure()
	last_slow, last_quota = -math.huge, -math.huge
	if demo then
		pcall(apply_demo)
		pcall(M.refresh_quota)
		M.notify()
		return
	end
	tern.timer(0, tick)
end

function M.unsubscribe(sub)
	subscribers[sub] = nil
end

--- Re-reads settings and refreshes the slow values and the quota now.
function M.refresh_all()
	M.configure()
	last_slow, last_quota = -math.huge, -math.huge
end

return M
