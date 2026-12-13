-- Settings: KEY=value lines (optional `export`, optional quotes, `#` comments), parsed, never executed.
-- Precedence: process environment, then $SYSSTAT_ENV, then <plugin data dir>/env, then <plugin dir>/.env.
local M = {}

local function unquote(v)
	v = v:gsub("^%s+", ""):gsub("%s+$", "")
	local q = v:sub(1, 1)
	if #v >= 2 and (q == '"' or q == "'") and v:sub(-1) == q then
		return v:sub(2, -2)
	end
	return (v:gsub("%s+#.*$", ""))
end

--- Parses env-file text into a table.
function M.parse(text)
	local out = {}
	for raw in (text or ""):gmatch("[^\r\n]+") do
		local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
		if line ~= "" and line:sub(1, 1) ~= "#" then
			line = line:gsub("^export%s+", "")
			local key, value = line:match("^([%a_][%w_]*)%s*=(.*)$")
			if key then
				out[key] = unquote(value)
			end
		end
	end
	return out
end

--- Merges layers, first wins. A blank value means "no opinion": it never masks a lower layer.
function M.merge(layers)
	local out = {}
	for i = #layers, 1, -1 do
		for k, v in pairs(layers[i]) do
			if v ~= nil and tostring(v):match("%S") then
				out[k] = v
			end
		end
	end
	return out
end

--- Reads the layers through the Tern runtime. `keys` lists the environment variables to pick up.
function M.load(tern, keys)
	local function read(path)
		local ok, text = pcall(tern.fs.read, path)
		return ok and text or nil
	end
	local env = {}
	for _, k in ipairs(keys) do
		env[k] = tern.getenv(k)
	end
	local layers = { env }
	local file = tern.getenv("SYSSTAT_ENV")
	if file and file ~= "" then
		table.insert(layers, M.parse(read(file)))
	end
	table.insert(layers, M.parse(read(tern.plugin.data .. "/env")))
	table.insert(layers, M.parse(read(tern.plugin.dir .. "/.env")))
	return M.merge(layers)
end

--- Every setting the plugin reads, for `load`.
M.KEYS = {
	"SYSSTAT_ENV", "SYSSTAT_HOSTNAME", "SYSSTAT_DISK_PATH", "SYSSTAT_CPU_SENSOR", "SYSSTAT_BATTERY",
	"SYSSTAT_GPU", "SYSSTAT_NET_IFACE", "SYSSTAT_NET_MAX_MBPS", "SYSSTAT_NET_INFO", "SYSSTAT_PUBLIC_IP_URL",
	"SYSSTAT_TASK_MANAGER", "SYSSTAT_CORNER", "SYSSTAT_DEMO", "SYSSTAT_WEEK_START", "SYSSTAT_INTERVAL",
	"SYSSTAT_COLOR_OK", "SYSSTAT_COLOR_WARN", "SYSSTAT_COLOR_CRIT",
	"LLM_USAGE_URL", "LLM_USAGE_TOKEN", "LLM_USAGE_TOKEN_FILE", "LLM_USAGE_TIMEOUT", "LLM_USAGE_PROVIDERS",
	"LLM_USAGE_FIXTURE", "LLM_USAGE_INTERVAL",
}

function M.get(cfg, key, default)
	local v = cfg[key]
	if v == nil or v == "" then
		return default
	end
	return v
end

function M.flag(cfg, key)
	local v = (cfg[key] or ""):lower()
	return v == "1" or v == "true" or v == "yes" or v == "on"
end

return M
