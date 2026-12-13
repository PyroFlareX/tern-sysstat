"""Tests for lib/*.luau pure modules, run under a stock Lua VM via lupa (currently Lua 5.5).

    python3 -m venv .venv && .venv/bin/pip install lupa pytest
    .venv/bin/pytest tests
"""
from pathlib import Path

import pytest
from lupa import LuaRuntime

LIB = Path(__file__).resolve().parent.parent / "lib"


@pytest.fixture()
def lua():
    rt = LuaRuntime(unpack_returned_tuples=True)
    rt.eval(
        """
        function(libdir)
          local cache = {}
          function require(name)
            local base = name:gsub("^%./", "")
            if not cache[base] then
              local f = assert(loadfile(libdir .. "/" .. base .. ".luau"))
              cache[base] = f()
            end
            return cache[base]
          end
        end
        """
    )(str(LIB))
    return rt


def mod(lua, name):
    return lua.eval(f'require("./{name}")')


def test_level_thresholds(lua):
    u = mod(lua, "util")
    assert [u.level(x) for x in (0, 69.9, 70, 89.9, 90, 100)] == ["ok", "ok", "warn", "warn", "crit", "crit"]


def test_battery_warns_only_while_discharging(lua):
    u = mod(lua, "util")
    assert u.battery_level(10, "Charging") == "ok"
    assert u.battery_level(10, "Discharging") == "crit"
    assert u.battery_level(30, "Discharging") == "warn"
    assert u.battery_level(31, "Discharging") == "ok"


def test_uptime_and_durations(lua):
    u = mod(lua, "util")
    assert u.uptime(7 * 60) == "up 7m"
    assert u.uptime(5 * 3600 + 12 * 60) == "up 5h 12m"
    assert u.uptime(3 * 86400 + 4 * 3600) == "up 3d 4h"
    assert u.until_ms(1_000_000 + 12 * 60_000, 1_000_000) == "12m"
    assert u.until_ms(1_000_000 + 3 * 3_600_000 + 5 * 60_000, 1_000_000) == "3h 5m"
    assert u.until_ms(0, 1_000_000) == "0m"


def test_rate_and_num(lua):
    u = mod(lua, "util")
    assert u.rate(12) == "12B" and u.rate(1500) == "1.5K" and u.rate(2_500_000) == "2.5M"
    assert u.num(3.0, 1) == "3" and u.num(3.25, 1) == "3.3" and u.num(10, 0) == "10"
    # trailing zeros are only trimmed after a decimal separator, never from integers
    assert u.num(100, 0) == "100" and u.num(20.0, 2) == "20"


def test_round_is_symmetric_for_negative_values(lua):
    u = mod(lua, "util")
    assert u.round(-1.5, 0) == -2 and u.round(1.5, 0) == 2
    assert u.round(-1.25, 1) == -1.3 and u.round(1.25, 1) == 1.3


def test_network_identity_requires_explicit_opt_in(lua):
    config = mod(lua, "config")
    for value in ("", "false", "0", "off", "no", "unexpected"):
        assert not config.flag(lua.table(SYSSTAT_NET_INFO=value), "SYSSTAT_NET_INFO")
    assert not config.flag(lua.table(), "SYSSTAT_NET_INFO")
    assert config.flag(lua.table(SYSSTAT_NET_INFO="YES"), "SYSSTAT_NET_INFO")


def test_env_credentials_are_literal_not_shell_expanded(lua):
    config = mod(lua, "config")
    parsed = config.parse('export LLM_USAGE_TOKEN="$(hostname) # $USER=a=b"\r\n')
    assert parsed.LLM_USAGE_TOKEN == "$(hostname) # $USER=a=b"


def test_config_parse_and_precedence(lua):
    c = mod(lua, "config")
    parsed = c.parse('# c\nexport A="x y"\nB=2 # note\n\nC=\'q\'\nbad line\n')
    assert (parsed.A, parsed.B, parsed.C) == ("x y", "2", "q")
    lua.globals().hi = lua.table(A="env")
    lua.globals().lo = lua.table(A="file", B="b", C="")
    merged = lua.eval("require('./config').merge({hi, lo})")
    assert (merged.A, merged.B, merged.C) == ("env", "b", None)
    # a blank value in a higher layer means "unset": it must not mask a lower layer's value
    lua.globals().blank = lua.table(B="")
    lua.globals().lower = lua.table(B="kept")
    assert lua.eval("require('./config').merge({blank, lower})").B == "kept"


def test_cpu_percent(lua):
    s = mod(lua, "sample")
    a = s.parse_cpu("cpu  100 0 100 700 100 0 0 0 0 0\ncpu0 1 1 1 1")
    b = s.parse_cpu("cpu  200 0 200 750 150 0 0 0 0 0\n")
    assert (a.busy, a.total) == (200, 1000)
    assert s.cpu_percent(a, b) == pytest.approx(100 * 200 / 300)
    assert s.cpu_percent(a, a) == 0 and s.cpu_percent(None, b) == 0


def test_meminfo(lua):
    s = mod(lua, "sample")
    m = s.parse_meminfo("MemTotal: 1000 kB\nMemFree: 100 kB\nMemAvailable: 400 kB\nSwapTotal: 200 kB\nSwapFree: 50 kB\n")
    assert (m.total, m.used, m.swap_total, m.swap_used) == (1024000, 614400, 204800, 153600)


def test_statfs_and_default_route(lua):
    s = mod(lua, "sample")
    d = s.parse_statfs("4096 1000 250\n")
    assert (d.used, d.total) == (750 * 4096, 1000 * 4096)
    assert s.parse_statfs("4096 0 0") is None and s.parse_statfs("garbage") is None
    # a zero fragment size or free > blocks would divide by zero or report negative usage
    assert s.parse_statfs("0 1000 250") is None and s.parse_statfs("4096 1000 2000") is None
    route = (
        "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\n"
        "tun0\t0000010A\t00000000\t0001\t0\t0\t0\t00FFFFFF\n"
        "eth0\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\n"
    )
    assert s.default_iface(route) == "eth0"
    # a zero-destination route without RTF_UP (0x0002 is gateway-only) is not usable
    down_first = (
        "Iface\tDestination\tGateway\tFlags\n"
        "tun0\t00000000\t00000000\t0002\t0\t0\t0\t00000000\n"
        "eth0\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\n"
    )
    assert s.default_iface(down_first) == "eth0"
    assert s.default_iface("Iface\tDestination\tGateway\tFlags\n") is None


def test_wifi_bitrate_and_net_percent(lua):
    s = mod(lua, "sample")
    assert s.parse_iw_bitrate("rx bitrate: 866.7 MBit/s\n\ttx bitrate: 433.3 MBit/s") == pytest.approx(866.7)
    assert s.parse_iw_bitrate("Not connected.") is None
    assert s.net_percent(62_500_000, 0, 125_000_000) == 50
    assert s.net_percent(9e9, 0, 125_000_000) == 100 and s.net_percent(1, 1, 0) == 0


def test_nvidia_rows(lua):
    s = mod(lua, "sample")
    g = s.parse_nvidia("NVIDIA RTX 3060, 37, 1024, 12288, 61\n")[1]
    assert (g.name, g.util, g.vram_used, g.vram_total, g.temp) == ("NVIDIA RTX 3060", 37, 1024 * 1048576, 12288 * 1048576, "61°C")
    assert len(list(s.parse_nvidia("No devices were found").values())) == 0
    # nvidia-smi can report a fractional temperature; %d would raise on it
    assert s.parse_nvidia("GPU, 3, 1, 2, 61.5")[1].temp == "62°C"


def test_calendar_grid(lua):
    c = mod(lua, "calendar")
    assert c.weekday(2026, 11, 1) == 0  # a Sunday
    assert c.days_in_month(2024, 2) == 29 and c.days_in_month(2100, 2) == 28
    weeks = c.grid(2026, 11, 0)
    assert len(list(weeks.values())) == 5 and weeks[1][1].day == 1 and weeks[1][1].current
    weeks_mon = c.grid(2026, 11, 1)
    assert weeks_mon[1][1].day == 26 and not weeks_mon[1][1].current and weeks_mon[1][7].day == 1
    assert all(len(list(w.values())) == 7 for w in weeks_mon.values())
    y, m = c.shift(2026, 1, -1)
    assert (y, m) == (2025, 12)
    y, m = c.shift(2026, 12, 1)
    assert (y, m) == (2027, 1)
    assert list(c.day_names(1).values())[:2] == ["Mo", "Tu"]


def test_calendar_six_week_month(lua):
    c = mod(lua, "calendar")
    # May 2021 starts on a Saturday and spans six weeks
    weeks = c.grid(2021, 5, 0)
    assert len(list(weeks.values())) == 6
    assert all(len(list(w.values())) == 7 for w in weeks.values())
    first, last = weeks[1][1], weeks[6][7]
    assert (first.day, first.month, first.year, first.current) == (25, 4, 2021, False)
    assert (last.day, last.month, last.year, last.current) == (5, 6, 2021, False)


def test_quota_remaining_and_rows(lua):
    q = mod(lua, "quota")
    assert q.remaining(lua.table(remainingFraction=0.25)) == 0.25
    assert q.remaining(lua.table(usedFraction=0.18)) == pytest.approx(0.82)
    assert q.remaining(lua.table(used=30, limit=120)) == 0.75
    assert q.remaining(lua.table()) is None
    payload = lua.eval(
        """{ reports = {
          { provider = "anthropic", limits = { { label = "5 hours", status = "ok",
              window = { id = "5h", resetsAt = 2000000 + 90 * 60000 }, amount = { usedFraction = 0.18 } } } },
          { provider = "anthropic", limits = { { label = "5 hours", status = "ok",
              window = { id = "5h", resetsAt = 2000000 + 30 * 60000 }, amount = { usedFraction = 0.93 } } } },
        } }"""
    )
    out = q.build(payload, 2000000, q.renames("anthropic=Claude"))
    w5, w7 = out.windows[1], out.windows[2]
    assert w5.resets == "resets 30m"
    assert len(list(w5.rows.values())) == 1  # two accounts collapse to the tightest
    row = w5.rows[1]
    assert (row.name, row.used, row.level) == ("Claude", 93, "critical")
    assert w7.reason == "No limits" and len(list(w7.rows.values())) == 0


def test_quota_repeated_provider_rows_are_distinguished(lua):
    q = mod(lua, "quota")
    payload = lua.eval(
        """{ reports = {
          { provider = "anthropic", limits = {
              { label = "7 days", window = { id = "7d", resetsAt = 9999999 }, amount = { usedFraction = 0.74 } },
              { label = "7 days opus", window = { id = "7d", resetsAt = 9999999 }, amount = { usedFraction = 0.09 } } } },
          { provider = "openai-codex", limits = {
              { label = "7 days", window = { id = "7d", resetsAt = 9999999 }, amount = { usedFraction = 0.53 } } } },
        } }"""
    )
    rows = q.build(payload, 0, q.renames("anthropic=Claude,openai-codex=Codex")).windows[2].rows
    assert [r.name for r in rows.values()] == ["Claude · 7 days", "Claude · 7 days opus", "Codex"]


def test_quota_errors(lua):
    q = mod(lua, "quota")
    out = q.build(lua.table(reports=lua.table(), error="auth"), 0, lua.table())
    assert out.windows[1].reason == "Quota unavailable: token rejected"
    out = q.build(lua.table(), 0, lua.table())
    assert out.windows[1].reason == "Quota unavailable: endpoint"


def test_ring_svg(lua):
    r = mod(lua, "ring")
    full = r.svg(100, "#fff")
    assert "stroke-dasharray" in full and "#fff" in full
    assert "stroke-dasharray" not in r.svg(0, "#fff")
    assert r.svg(250, "#fff") == r.svg(100, "#fff")
