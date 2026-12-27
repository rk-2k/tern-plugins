-- Fetches ChatGPT Plus/Codex (via omp), Google AI Pro/Antigravity (via agy),
-- and OpenRouter credits/activity (via keychain management key), then stores a
-- shared snapshot in tern.kv and offers the footer widget and palette commands.
-- The OpenRouter management key stays in the system keychain; never write secrets to tern.kv.

local SECRET = "management_key"
local SNAPSHOT = "snapshot"
local WANT = "want_refresh"
local WANT_CODEX_RESET = "want_codex_reset"
local WANT_OR_RANGE = "want_or_range"
local OR_RANGE_KEY = "openrouter_range"
local BLOCK = "usage-display.usage"
local ACTIVITY_URL = "https://openrouter.ai/api/v1/activity"
local ANALYTICS_URL = "https://openrouter.ai/api/v1/analytics/query"
local CREDITS_URL = "https://openrouter.ai/api/v1/credits"
local STALE_MS = 5 * 60 * 1000
local TICK_MS = 1000
local DOUBLE_CLICK_MS = 280
local CLOCK_REFRESH_MS = 60 * 1000
local RESET_REQ_MAX_AGE_MS = 30 * 1000
local OMP_TIMEOUT_MS = 25000
local CODEX_FALLBACK_TIMEOUT_MS = 20000
local AGY_TIMEOUT_MS = 30000
local HTTP_TIMEOUT_MS = 20000
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local DEFAULT_OR_RANGE = "1M"
local VALID_OR_RANGES = {
    ["15m"] = "Last 15m",
    ["30m"] = "Last 30m",
    ["1h"] = "Last 1h",
    ["3h"] = "Last 3h",
    ["24h"] = "Last 24h",
    ["48h"] = "Last 48h",
    ["1w"] = "Last 1w",
    ["1M"] = "Last 1M",
    ["2M"] = "Last 2M",
    ["3M"] = "Last 3M",
    ["4M"] = "Last 4M",
    ["5M"] = "Last 5M",
    ["6M"] = "Last 6M",
    ["yesterday"] = "Yesterday",
    ["prev_week"] = "Previous Week",
    ["this_month"] = "This Month",
    ["prev_month"] = "Previous Month",
    ["this_year"] = "This Year",
    ["prev_year"] = "Previous Year",
}

local unloaded = false
local active_codex_child = nil
local active_codex_reset_child = nil
local in_flight = {
    codex = false,
    codex_reset = false,
    antigravity = false,
    openrouter = false,
}
local pending_or_range = nil
local last_want_seen = 0
local last_reset_seen = 0
local last_or_range_seen = 0
local last_chrome_tick = 0
local current_snapshot = nil

local function clamp01(value)
    if type(value) ~= "number" or value ~= value then
        return 0
    end
    if value < 0 then
        return 0
    end
    if value > 1 then
        return 1
    end
    return value
end

local function pct_int(fraction)
    return math.floor(clamp01(fraction) * 100 + 0.5)
end

local function money(amount)
    if type(amount) ~= "number" then
        return "—"
    end
    return string.format("$%.2f", amount)
end

local function truncate(text, max_len)
    local s = tostring(text or "")
    if #s <= max_len then
        return s
    end
    return string.sub(s, 1, max_len - 1) .. "…"
end

local function first_line(text)
    if type(text) ~= "string" then
        return ""
    end
    for line in string.gmatch(text, "[^\r\n]+") do
        local trimmed = string.match(line, "^%s*(.-)%s*$")
        if trimmed and trimmed ~= "" then
            return truncate(trimmed, 160)
        end
    end
    return ""
end

local function days_from_civil(y, m, d)
    if m <= 2 then
        y = y - 1
    end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local function civil_from_days(z)
    z = z + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp + (mp < 10 and 3 or -9)
    if m <= 2 then
        y = y + 1
    end
    return y, m, d
end

local function parse_date_ymd(date)
    if type(date) ~= "string" then
        return nil
    end
    local y, m, d = string.match(date, "^(%d%d%d%d)-(%d%d)-(%d%d)")
    if not y then
        return nil
    end
    return tonumber(y), tonumber(m), tonumber(d)
end

local function day_number(date)
    local y, m, d = parse_date_ymd(date)
    if not y then
        return nil
    end
    return days_from_civil(y, m, d)
end

local function parse_iso8601_ms(iso)
    if type(iso) ~= "string" or iso == "" then
        return nil
    end
    local y, mo, d, h, mi, s, rest = string.match(iso, "^(%d%d%d%d)-(%d%d)-(%d%d)[Tt ](%d%d):(%d%d):(%d%d)(.*)$")
    if not y then
        return nil
    end
    local days = days_from_civil(tonumber(y), tonumber(mo), tonumber(d))
    local secs = days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
    local sign, oh, om = string.match(rest or "", "([+-])(%d%d):?(%d%d)$")
    if sign and oh and om then
        local offset = tonumber(oh) * 3600 + tonumber(om) * 60
        if sign == "+" then
            secs = secs - offset
        else
            secs = secs + offset
        end
    end
    return secs * 1000
end

local function format_reset(resets_at_ms, now_ms)
    if type(resets_at_ms) ~= "number" then
        return nil
    end
    local diff_s = math.floor((resets_at_ms - now_ms) / 1000)
    if diff_s <= 0 then
        return "now"
    end
    if diff_s < 60 then
        return "<1m"
    end
    local mins = math.floor(diff_s / 60)
    if mins < 60 then
        return string.format("%dm", mins)
    end
    local hours = math.floor(mins / 60)
    local rem_mins = mins % 60
    if hours < 24 then
        if rem_mins > 0 then
            return string.format("%dh %dm", hours, rem_mins)
        end
        return string.format("%dh", hours)
    end
    local days = math.floor(hours / 24)
    local rem_hours = hours % 24
    if rem_hours > 0 then
        return string.format("%dd %dh", days, rem_hours)
    end
    return string.format("%dd", days)
end

local function ago(milliseconds)
    local seconds = math.max(math.floor(milliseconds / 1000), 0)
    if seconds < 60 then
        return tostring(seconds) .. "s ago"
    end
    local minutes = math.floor(seconds / 60)
    if minutes < 60 then
        return tostring(minutes) .. "m ago"
    end
    return tostring(math.floor(minutes / 60)) .. "h ago"
end

local function kv_get(key)
    local ok, value = pcall(tern.kv.get, key)
    if ok then
        return value
    end
    return nil
end

local function epoch_now_ms()
    return os.time() * 1000
end

local function load_snapshot()
    local value = kv_get(SNAPSHOT)
    if type(value) == "table" then
        return value
    end
    return { updated_at = 0 }
end

local function shallow_copy(tbl)
    local out = {}
    if type(tbl) == "table" then
        for k, v in pairs(tbl) do
            out[k] = v
        end
    end
    return out
end

local function is_refreshing()
    return in_flight.codex or in_flight.antigravity or in_flight.openrouter
end

local update_card_css = nil

local function refresh_chrome()
    if unloaded then
        return
    end
    if update_card_css then
        pcall(update_card_css)
    end
    pcall(tern.chrome.refresh)
end

local function next_stamp(prev)
    local now = epoch_now_ms()
    local last = tonumber(prev) or 0
    if now <= last then
        return last + 1
    end
    return now
end

local function commit_snapshot_flags()
    local disk = load_snapshot()
    local stamp = next_stamp(disk.updated_at)
    disk.in_flight = {
        codex = in_flight.codex,
        antigravity = in_flight.antigravity,
        openrouter = in_flight.openrouter,
    }
    disk.refresh_started_at = epoch_now_ms()
    disk.updated_at = stamp
    current_snapshot = disk
    local ok, err = pcall(tern.kv.set, SNAPSHOT, disk)
    if not ok then
        tern.log.error("could not store usage refresh state: " .. tostring(err))
    end
    refresh_chrome()
end

local function commit_provider(provider_key, entry)
    local disk = load_snapshot()
    disk[provider_key] = entry
    disk.in_flight = {
        codex = in_flight.codex,
        antigravity = in_flight.antigravity,
        openrouter = in_flight.openrouter,
    }
    disk.updated_at = next_stamp(disk.updated_at)
    current_snapshot = disk
    local ok, err = pcall(tern.kv.set, SNAPSHOT, disk)
    if not ok then
        tern.log.error("could not store usage snapshot: " .. tostring(err))
    end
    refresh_chrome()
end

local function fail_provider(provider_key, message, extras)
    local prev = current_snapshot and current_snapshot[provider_key]
    local entry = shallow_copy(prev)
    entry.status = "error"
    entry.checked_at = epoch_now_ms()
    entry.error = truncate(message or "Unknown error", 160)
    if type(extras) == "table" then
        for k, v in pairs(extras) do
            entry[k] = v
        end
    end
    commit_provider(provider_key, entry)
end

local function decode_json_output(raw)
    if type(raw) ~= "string" or raw == "" then
        return nil, "Empty output"
    end
    local ok, decoded = pcall(tern.json.decode, raw)
    if ok and type(decoded) == "table" then
        return decoded, nil
    end
    local start_idx = string.find(raw, "{", 1, true)
    if start_idx and start_idx > 1 then
        local ok2, decoded2 = pcall(tern.json.decode, string.sub(raw, start_idx))
        if ok2 and type(decoded2) == "table" then
            return decoded2, nil
        end
    end
    return nil, "Unreadable JSON output"
end

-- ChatGPT Plus / Codex via `omp usage --provider openai-codex --json`
local function parse_codex_output(decoded)
    local reports = type(decoded.reports) == "table" and decoded.reports or nil
    local report = nil
    if reports then
        for _, item in ipairs(reports) do
            if type(item) == "table" and item.provider == "openai-codex" then
                report = item
                break
            end
        end
        if not report and type(reports[1]) == "table" then
            report = reports[1]
        end
    end
    if not report then
        return nil, "No Codex usage report available (check omp login)"
    end

    local limits = {}
    if type(report.limits) == "table" then
        for _, lim in ipairs(report.limits) do
            if type(lim) == "table" then
                local amount = type(lim.amount) == "table" and lim.amount or {}
                local win = type(lim.window) == "table" and lim.window or {}
                local remaining = tonumber(amount.remainingFraction)
                if remaining == nil and tonumber(amount.usedFraction) ~= nil then
                    remaining = 1 - tonumber(amount.usedFraction)
                elseif remaining == nil and tonumber(amount.remaining) ~= nil and tonumber(amount.limit) ~= nil and tonumber(amount.limit) > 0 then
                    remaining = tonumber(amount.remaining) / tonumber(amount.limit)
                end
                if remaining ~= nil then
                    local clamped = clamp01(remaining)
                    local used = tonumber(amount.usedFraction)
                    if used == nil then
                        used = 1 - clamped
                    end
                    limits[#limits + 1] = {
                        id = tostring(win.id or lim.id or lim.label or ""),
                        label = tostring(lim.label or win.label or lim.id or "Limit"),
                        remaining_fraction = clamped,
                        used_fraction = clamp01(used),
                        resets_at_ms = tonumber(win.resetsAt),
                        status = tostring(lim.status or "ok"),
                    }
                end
            end
        end
    end

    if #limits == 0 then
        return nil, "Codex report contained no limit windows"
    end

    local now = epoch_now_ms()
    local meta = type(report.metadata) == "table" and report.metadata or {}
    local reset_credits_tbl = type(report.resetCredits) == "table" and report.resetCredits or nil
    local reset_credits = reset_credits_tbl and tonumber(reset_credits_tbl.availableCount) or nil
    local reset_credit_id = nil
    local reset_expires_at_ms = nil
    if reset_credits_tbl and type(reset_credits_tbl.credits) == "table" then
        for _, credit in ipairs(reset_credits_tbl.credits) do
            if type(credit) == "table" and (credit.status == nil or credit.status == "available") then
                if not reset_credit_id and type(credit.id) == "string" and credit.id ~= "" then
                    reset_credit_id = credit.id
                end
                local exp_ms = parse_iso8601_ms(credit.expiresAt)
                if exp_ms and (not reset_expires_at_ms or exp_ms < reset_expires_at_ms) then
                    reset_expires_at_ms = exp_ms
                end
            end
        end
    end
    local credential_id = nil
    if type(meta.credentialId) == "number" or (type(meta.credentialId) == "string" and meta.credentialId ~= "") then
        credential_id = meta.credentialId
    end
    return {
        status = "ok",
        source = "omp",
        fetched_at = now,
        checked_at = now,
        plan_type = type(meta.planType) == "string" and meta.planType or nil,
        credential_id = credential_id,
        reset_credits = reset_credits,
        reset_credit_id = reset_credit_id,
        reset_expires_at_ms = reset_expires_at_ms,
        limits = tern.json.array(limits),
    }, nil
end

local function format_window_from_mins(mins, fallback_id, fallback_label)
    if type(mins) ~= "number" or mins <= 0 then
        return fallback_id, fallback_label
    end
    if mins == 300 then
        return "5h", "5 hours"
    end
    if mins == 10080 then
        return "7d", "7 days"
    end
    if mins % 1440 == 0 then
        local days = math.floor(mins / 1440)
        return tostring(days) .. "d", tostring(days) .. (days == 1 and " day" or " days")
    end
    if mins % 60 == 0 then
        local hours = math.floor(mins / 60)
        return tostring(hours) .. "h", tostring(hours) .. (hours == 1 and " hour" or " hours")
    end
    return tostring(mins) .. "m", tostring(mins) .. " min"
end

local function normalize_epoch_ms(ts)
    if type(ts) ~= "number" or ts <= 0 then
        return nil
    end
    if ts < 1000000000000 then
        return ts * 1000
    end
    return ts
end

local function parse_codex_app_server_output(result)
    if type(result) ~= "table" then
        return nil, "Empty Codex app-server response"
    end
    local rl = type(result.rateLimits) == "table" and result.rateLimits or nil
    if not rl and type(result.rateLimitsByLimitId) == "table" then
        rl = type(result.rateLimitsByLimitId.codex) == "table" and result.rateLimitsByLimitId.codex or nil
    end
    if not rl then
        return nil, "Codex returned no rateLimits"
    end

    local limits = {}
    local function add_window(win, fallback_id, fallback_label)
        if type(win) ~= "table" then
            return
        end
        local used_pct = tonumber(win.usedPercent)
        if used_pct == nil then
            return
        end
        local used_fraction = clamp01(used_pct / 100)
        local remaining_fraction = clamp01(1 - used_fraction)
        local id, label = format_window_from_mins(tonumber(win.windowDurationMins), fallback_id, fallback_label)
        limits[#limits + 1] = {
            id = id,
            label = label,
            remaining_fraction = remaining_fraction,
            used_fraction = used_fraction,
            resets_at_ms = normalize_epoch_ms(tonumber(win.resetsAt)),
            status = remaining_fraction <= 0 and "exhausted" or "ok",
        }
    end

    add_window(rl.primary, "primary", "Primary")
    add_window(rl.secondary, "secondary", "Secondary")

    if #limits == 0 then
        return nil, "Codex app-server returned no limit windows"
    end

    local now = epoch_now_ms()
    local rc_tbl = type(result.rateLimitResetCredits) == "table" and result.rateLimitResetCredits or nil
    local reset_credits = rc_tbl and tonumber(rc_tbl.availableCount) or nil
    local reset_credit_id = nil
    local reset_expires_at_ms = nil
    if rc_tbl and type(rc_tbl.credits) == "table" then
        for _, credit in ipairs(rc_tbl.credits) do
            if type(credit) == "table" and (credit.status == nil or credit.status == "available") then
                if not reset_credit_id and type(credit.id) == "string" and credit.id ~= "" then
                    reset_credit_id = credit.id
                end
                local exp_ms = type(credit.expiresAt) == "number" and normalize_epoch_ms(credit.expiresAt)
                    or parse_iso8601_ms(credit.expiresAt)
                if exp_ms and (not reset_expires_at_ms or exp_ms < reset_expires_at_ms) then
                    reset_expires_at_ms = exp_ms
                end
            end
        end
    end
    return {
        status = "ok",
        source = "codex",
        fetched_at = now,
        checked_at = now,
        plan_type = type(rl.planType) == "string" and rl.planType or nil,
        reset_credits = reset_credits,
        reset_credit_id = reset_credit_id,
        reset_expires_at_ms = reset_expires_at_ms,
        limits = tern.json.array(limits),
    }, nil
end

local function stop_codex_child(child)
    if not child then
        return
    end
    if active_codex_child == child then
        active_codex_child = nil
    end
    if active_codex_reset_child == child then
        active_codex_reset_child = nil
    end
    pcall(function()
        child:close_stdin()
    end)
    pcall(function()
        child:kill()
    end)
end

-- Fallback via `codex app-server --stdio` JSON-RPC when `omp` fails or is unavailable
local function fetch_codex_via_cli(omp_err)
    local settled = false
    local child = nil
    local sent_rate_limits_req = false

    local function finish_error(codex_err)
        if settled then
            return
        end
        settled = true
        stop_codex_child(child)
        in_flight.codex = false
        if unloaded then
            return
        end
        local combined = "omp: " .. first_line(omp_err)
        if codex_err and codex_err ~= "" then
            combined = combined .. "; codex: " .. first_line(codex_err)
        end
        fail_provider("codex", combined)
    end

    local function finish_ok(entry)
        if settled then
            return
        end
        settled = true
        stop_codex_child(child)
        in_flight.codex = false
        if unloaded then
            return
        end
        commit_provider("codex", entry)
    end

    local ok, spawned = pcall(tern.process.spawn, { "codex", "app-server", "--stdio" }, {
        stdout = function(line)
            if settled or unloaded then
                return
            end
            local dec_ok, msg = pcall(tern.json.decode, line)
            if not dec_ok or type(msg) ~= "table" then
                return
            end
            if msg.id == 1 and not sent_rate_limits_req then
                if msg.error then
                    local err_msg = type(msg.error) == "table" and msg.error.message or tostring(msg.error)
                    finish_error("initialize failed: " .. tostring(err_msg))
                    return
                end
                sent_rate_limits_req = true
                local write_ok, write_err = pcall(function()
                    child:write(tern.json.encode({ jsonrpc = "2.0", method = "initialized", params = {} }) .. "\n")
                    child:write(
                        tern.json.encode({
                            jsonrpc = "2.0",
                            id = 2,
                            method = "account/rateLimits/read",
                            params = {},
                        }) .. "\n"
                    )
                end)
                if not write_ok then
                    finish_error(tostring(write_err))
                end
                return
            end
            if msg.id == 2 then
                if msg.error then
                    local err_msg = type(msg.error) == "table" and msg.error.message or tostring(msg.error)
                    finish_error(tostring(err_msg))
                    return
                end
                local entry, parse_err = parse_codex_app_server_output(msg.result)
                if not entry then
                    finish_error(parse_err)
                    return
                end
                finish_ok(entry)
            end
        end,
        exit = function(res)
            if settled then
                return
            end
            local detail = first_line(res.stderr)
            if detail == "" then
                detail = "exited with status " .. tostring(res.status)
            end
            finish_error(detail)
        end,
    })

    if not ok then
        finish_error("unavailable (" .. first_line(tostring(spawned)) .. ")")
        return
    end

    child = spawned
    active_codex_child = child

    local init_ok, init_err = pcall(function()
        child:write(
            tern.json.encode({
                jsonrpc = "2.0",
                id = 1,
                method = "initialize",
                params = { clientInfo = { name = "usage-display", version = "0.1.0" } },
            }) .. "\n"
        )
    end)
    if not init_ok then
        finish_error(tostring(init_err))
        return
    end

    tern.timer(CODEX_FALLBACK_TIMEOUT_MS, function()
        if not settled then
            finish_error("app-server timed out")
        end
    end)
end

local function fetch_codex()
    if in_flight.codex then
        return
    end
    in_flight.codex = true
    refresh_chrome()

    local ok, spawn_err = pcall(tern.process.run, { "omp", "usage", "--provider", "openai-codex", "--json" }, {
        timeout_ms = OMP_TIMEOUT_MS,
    }, function(result)
        if unloaded then
            in_flight.codex = false
            return
        end
        if result.timed_out then
            fetch_codex_via_cli("omp usage timed out")
            return
        end
        if result.status ~= 0 then
            local detail = first_line(result.stderr)
            if detail == "" then
                detail = first_line(result.stdout)
            end
            if detail == "" then
                detail = "exited with status " .. tostring(result.status)
            end
            fetch_codex_via_cli(detail)
            return
        end
        local decoded, dec_err = decode_json_output(result.stdout)
        if not decoded then
            fetch_codex_via_cli(tostring(dec_err))
            return
        end
        local entry, parse_err = parse_codex_output(decoded)
        if not entry then
            fetch_codex_via_cli(parse_err)
            return
        end
        in_flight.codex = false
        commit_provider("codex", entry)
    end)

    if not ok then
        fetch_codex_via_cli(first_line(tostring(spawn_err)))
    end
end

local function generate_uuid_v4()
    local hex = "0123456789abcdef"
    local parts = {}
    for i = 1, 32 do
        local n = math.random(0, 15)
        if i == 13 then
            n = 4
        elseif i == 17 then
            n = 8 + (n % 4)
        end
        parts[i] = string.sub(hex, n + 1, n + 1)
    end
    return table.concat(parts, "", 1, 8)
        .. "-"
        .. table.concat(parts, "", 9, 12)
        .. "-"
        .. table.concat(parts, "", 13, 16)
        .. "-"
        .. table.concat(parts, "", 17, 20)
        .. "-"
        .. table.concat(parts, "", 21, 32)
end

local function commit_codex_reset_state(reset_entry)
    local disk = load_snapshot()
    disk.codex_reset = reset_entry
    disk.updated_at = next_stamp(disk.updated_at)
    current_snapshot = disk
    local ok, err = pcall(tern.kv.set, SNAPSHOT, disk)
    if not ok then
        tern.log.error("could not store codex reset state: " .. tostring(err))
    end
    refresh_chrome()
end

local function run_codex_reset_via_cli(req, omp_err)
    local settled = false
    local child = nil
    local sent_consume_req = false
    local idempotency_key = generate_uuid_v4()

    local function finish(status, message)
        if settled then
            return
        end
        settled = true
        stop_codex_child(child)
        in_flight.codex_reset = false
        if unloaded then
            return
        end
        commit_codex_reset_state({
            status = status,
            message = truncate(message, 180),
            completed_at = epoch_now_ms(),
        })
        fetch_codex()
    end

    local ok, spawned = pcall(tern.process.spawn, { "codex", "app-server", "--stdio" }, {
        stdout = function(line)
            if settled or unloaded then
                return
            end
            local dec_ok, msg = pcall(tern.json.decode, line)
            if not dec_ok or type(msg) ~= "table" then
                return
            end
            if msg.id == 1 and not sent_consume_req then
                if msg.error then
                    local err_msg = type(msg.error) == "table" and msg.error.message or tostring(msg.error)
                    finish("error", "codex initialize failed: " .. tostring(err_msg))
                    return
                end
                sent_consume_req = true
                local params = { idempotencyKey = idempotency_key }
                if type(req.credit_id) == "string" and req.credit_id ~= "" then
                    params.creditId = req.credit_id
                end
                local write_ok, write_err = pcall(function()
                    child:write(tern.json.encode({ jsonrpc = "2.0", method = "initialized", params = {} }) .. "\n")
                    child:write(
                        tern.json.encode({
                            jsonrpc = "2.0",
                            id = 2,
                            method = "account/rateLimitResetCredit/consume",
                            params = params,
                        }) .. "\n"
                    )
                end)
                if not write_ok then
                    finish("error", "codex: " .. tostring(write_err))
                end
                return
            end
            if msg.id == 2 then
                if msg.error then
                    local err_msg = type(msg.error) == "table" and msg.error.message or tostring(msg.error)
                    finish("error", tostring(err_msg))
                    return
                end
                local outcome = type(msg.result) == "table" and tostring(msg.result.outcome or "") or ""
                if outcome == "reset" then
                    finish("ok", "Codex rate limits reset.")
                elseif outcome == "alreadyRedeemed" then
                    finish("ok", "Reset credit was already redeemed.")
                elseif outcome == "nothingToReset" then
                    finish("error", "No Codex rate-limit window is eligible for a reset.")
                elseif outcome == "noCredit" then
                    finish("error", "No Codex reset credits available.")
                else
                    finish("error", "Unexpected Codex reset outcome: " .. (outcome ~= "" and outcome or "unknown"))
                end
            end
        end,
        exit = function(res)
            if settled then
                return
            end
            local detail = first_line(res.stderr)
            if detail == "" then
                detail = "exited with status " .. tostring(res.status)
            end
            finish("error", "codex: " .. detail)
        end,
    })

    if not ok then
        local detail = "codex unavailable (" .. first_line(tostring(spawned)) .. ")"
        if omp_err and omp_err ~= "" then
            detail = "omp: " .. first_line(omp_err) .. "; " .. detail
        end
        finish("error", detail)
        return
    end

    child = spawned
    active_codex_reset_child = child

    local init_ok, init_err = pcall(function()
        child:write(
            tern.json.encode({
                jsonrpc = "2.0",
                id = 1,
                method = "initialize",
                params = { clientInfo = { name = "usage-display", version = "0.1.0" } },
            }) .. "\n"
        )
    end)
    if not init_ok then
        finish("error", "codex: " .. tostring(init_err))
        return
    end

    tern.timer(CODEX_FALLBACK_TIMEOUT_MS, function()
        if not settled then
            finish("error", "codex reset timed out")
        end
    end)
end

local function run_codex_reset(req)
    if in_flight.codex_reset then
        return
    end
    in_flight.codex_reset = true
    commit_codex_reset_state({
        status = "pending",
        started_at = epoch_now_ms(),
    })

    local cred_id = req.credential_id
    if cred_id == nil and current_snapshot and type(current_snapshot.codex) == "table" then
        cred_id = current_snapshot.codex.credential_id
    end

    if cred_id ~= nil then
        local target = "openai-codex/" .. tostring(cred_id)
        local ok, spawn_err = pcall(tern.process.run, { "omp", "usage", "reset", target }, {
            timeout_ms = OMP_TIMEOUT_MS,
        }, function(result)
            in_flight.codex_reset = false
            if unloaded then
                return
            end
            if result.timed_out then
                commit_codex_reset_state({
                    status = "error",
                    message = "omp usage reset timed out; refreshing limits to check status.",
                    completed_at = epoch_now_ms(),
                })
                fetch_codex()
                return
            end
            if result.status ~= 0 then
                local detail = first_line(result.stderr)
                if detail == "" then
                    detail = first_line(result.stdout)
                end
                if detail == "" then
                    detail = "omp usage reset exited with status " .. tostring(result.status)
                end
                commit_codex_reset_state({
                    status = "error",
                    message = truncate(detail, 180),
                    completed_at = epoch_now_ms(),
                })
                fetch_codex()
                return
            end
            local msg = first_line(result.stdout)
            if msg == "" then
                msg = "Codex rate limits reset."
            end
            commit_codex_reset_state({
                status = "ok",
                message = truncate(msg, 180),
                completed_at = epoch_now_ms(),
            })
            fetch_codex()
        end)

        if not ok then
            run_codex_reset_via_cli(req, first_line(tostring(spawn_err)))
        end
        return
    end

    run_codex_reset_via_cli(req, nil)
end

-- Google AI Pro / Antigravity via `agy usage --json` only (never OMP)
local function parse_antigravity_output(decoded)
    if decoded.status ~= "SUCCESS" then
        local msg = first_line(tostring(decoded.error or decoded.response or ""))
        if msg == "" then
            msg = "agy usage returned status " .. tostring(decoded.status or "unknown")
        end
        return nil, msg
    end

    local cmd = type(decoded.command) == "table" and decoded.command or nil
    local data = cmd and type(cmd.data) == "table" and cmd.data or nil
    local raw_groups = data and type(data.groups) == "table" and data.groups or nil
    if not raw_groups or #raw_groups == 0 then
        return nil, "agy usage returned no quota groups"
    end

    local groups = {}
    for _, raw_group in ipairs(raw_groups) do
        if type(raw_group) == "table" then
            local buckets = {}
            if type(raw_group.buckets) == "table" then
                for _, raw_bucket in ipairs(raw_group.buckets) do
                    if type(raw_bucket) == "table" then
                        local remaining = tonumber(raw_bucket.remaining_fraction)
                        if remaining ~= nil then
                            local reset_time = type(raw_bucket.reset_time) == "string" and raw_bucket.reset_time ~= "" and raw_bucket.reset_time or nil
                            buckets[#buckets + 1] = {
                                id = tostring(raw_bucket.id or ""),
                                name = tostring(raw_bucket.name or raw_bucket.window or "Limit"),
                                window = tostring(raw_bucket.window or ""),
                                remaining_fraction = clamp01(remaining),
                                reset_time = reset_time,
                                resets_at_ms = parse_iso8601_ms(reset_time),
                            }
                        end
                    end
                end
            end
            if #buckets > 0 then
                groups[#groups + 1] = {
                    name = tostring(raw_group.name or "Models"),
                    buckets = tern.json.array(buckets),
                }
            end
        end
    end

    if #groups == 0 then
        return nil, "agy usage returned no limit buckets"
    end

    local now = epoch_now_ms()
    return {
        status = "ok",
        fetched_at = now,
        checked_at = now,
        groups = tern.json.array(groups),
    }, nil
end

local function fetch_antigravity()
    if in_flight.antigravity then
        return
    end
    in_flight.antigravity = true
    refresh_chrome()

    local ok, spawn_err = pcall(tern.process.run, { "agy", "usage", "--json" }, {
        timeout_ms = AGY_TIMEOUT_MS,
    }, function(result)
        in_flight.antigravity = false
        if unloaded then
            return
        end
        if result.timed_out then
            fail_provider("antigravity", "agy usage timed out")
            return
        end
        local decoded, dec_err = decode_json_output(result.stdout)
        if result.status ~= 0 then
            local detail = ""
            if decoded and type(decoded.error) == "string" then
                detail = first_line(decoded.error)
            end
            if detail == "" then
                detail = first_line(result.stderr)
            end
            if detail == "" then
                detail = first_line(result.stdout)
            end
            if detail == "" then
                detail = "agy exited with status " .. tostring(result.status)
            end
            fail_provider("antigravity", detail)
            return
        end
        if not decoded then
            fail_provider("antigravity", "agy: " .. tostring(dec_err))
            return
        end
        local entry, parse_err = parse_antigravity_output(decoded)
        if not entry then
            fail_provider("antigravity", parse_err)
            return
        end
        commit_provider("antigravity", entry)
    end)

    if not ok then
        in_flight.antigravity = false
        fail_provider("antigravity", "Could not run agy: " .. first_line(tostring(spawn_err)))
    end
end

local function utc_today_day()
    local t = os.date("!*t")
    if type(t) == "table" and t.year and t.month and t.day then
        return days_from_civil(t.year, t.month, t.day)
    end
    return math.floor(os.time() / 86400)
end

local function normalize_or_range(value)
    if type(value) ~= "string" then
        return DEFAULT_OR_RANGE
    end
    if VALID_OR_RANGES[value] then
        return value
    end
    if value == "7d" then
        return "1w"
    end
    if value == "14d" or value == "30d" then
        return "1M"
    end
    return DEFAULT_OR_RANGE
end

local function saved_or_range()
    local r = kv_get(OR_RANGE_KEY)
    if type(r) == "string" and r ~= "" then
        return normalize_or_range(r)
    end
    local legacy = kv_get("openrouter_period")
    if type(legacy) == "string" and legacy ~= "" then
        return normalize_or_range(legacy)
    end
    return DEFAULT_OR_RANGE
end

local function local_utc_offset_secs(ref_ts)
    local ts = ref_ts or os.time()
    local u = os.date("!*t", ts)
    local l = os.date("*t", ts)
    if type(u) ~= "table" or type(l) ~= "table" then
        return 0
    end
    local u_sec = days_from_civil(u.year, u.month, u.day) * 86400 + u.hour * 3600 + u.min * 60 + u.sec
    local l_sec = days_from_civil(l.year, l.month, l.day) * 86400 + l.hour * 3600 + l.min * 60 + l.sec
    return l_sec - u_sec
end

local function local_civil_to_utc(y, m, d, h, mi, s)
    local naive = days_from_civil(y, m, d) * 86400 + (h or 0) * 3600 + (mi or 0) * 60 + (s or 0)
    local approx = naive - local_utc_offset_secs(naive)
    return naive - local_utc_offset_secs(approx)
end

local function format_iso_utc(ts)
    local u = os.date("!*t", ts)
    return string.format("%04d-%02d-%02dT%02d:%02d:%02dZ", u.year, u.month, u.day, u.hour, u.min, u.sec)
end

local function format_local_hm(ts)
    local l = os.date("*t", ts)
    return string.format("%02d:%02d", l.hour, l.min)
end

local function format_local_day_hour(ts)
    local l = os.date("*t", ts)
    return MONTHS[l.month] .. " " .. tostring(l.day) .. " " .. string.format("%02d:00", l.hour)
end

local function format_day_label(day_num)
    local y, m, d = civil_from_days(day_num)
    return MONTHS[m] .. " " .. tostring(d), y
end

local function days_in_month(y, m)
    local next_y = m == 12 and (y + 1) or y
    local next_m = m == 12 and 1 or (m + 1)
    return days_from_civil(next_y, next_m, 1) - days_from_civil(y, m, 1)
end

local function subtract_months_day(y, m, d, count)
    local total_m = (y * 12 + (m - 1)) - count
    local ny = math.floor(total_m / 12)
    local nm = (total_m % 12) + 1
    local nd = math.min(d, days_in_month(ny, nm))
    return days_from_civil(ny, nm, nd)
end

local MULTI_MONTH_RANGES = { ["2M"] = 2, ["3M"] = 3, ["4M"] = 4, ["5M"] = 5, ["6M"] = 6 }

local function compute_or_range_spec(range_id)
    local rid = normalize_or_range(range_id)
    local now_ts = os.time()
    local now_local = os.date("*t", now_ts)
    local now_utc = os.date("!*t", now_ts)
    local today_local_day = days_from_civil(now_local.year, now_local.month, now_local.day)
    local today_utc_day = days_from_civil(now_utc.year, now_utc.month, now_utc.day)

    if rid == "15m" then
        local s = now_ts - 15 * 60
        return { id = rid, label = VALID_OR_RANGES[rid], start_ts = s, end_ts = now_ts, granularity = "minute", subtitle = "last 15 min" }
    elseif rid == "30m" then
        local s = now_ts - 30 * 60
        return { id = rid, label = VALID_OR_RANGES[rid], start_ts = s, end_ts = now_ts, granularity = "minute", subtitle = "last 30 min" }
    elseif rid == "1h" then
        local s = now_ts - 3600
        return { id = rid, label = VALID_OR_RANGES[rid], start_ts = s, end_ts = now_ts, granularity = "minute", subtitle = "last 1 hour" }
    elseif rid == "3h" then
        local s = now_ts - 3 * 3600
        return { id = rid, label = VALID_OR_RANGES[rid], start_ts = s, end_ts = now_ts, granularity = "minute", subtitle = "last 3 hours" }
    elseif rid == "24h" then
        local s = now_ts - 24 * 3600
        return { id = rid, label = VALID_OR_RANGES[rid], start_ts = s, end_ts = now_ts, granularity = "hour", subtitle = "last 24 hours" }
    elseif rid == "48h" then
        local s = now_ts - 48 * 3600
        return { id = rid, label = VALID_OR_RANGES[rid], start_ts = s, end_ts = now_ts, granularity = "hour", subtitle = "last 48 hours" }
    elseif rid == "yesterday" then
        local y1, m1, d1 = civil_from_days(today_local_day - 1)
        local y2, m2, d2 = civil_from_days(today_local_day)
        local s = local_civil_to_utc(y1, m1, d1, 0, 0, 0)
        local e = local_civil_to_utc(y2, m2, d2, 0, 0, 0)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = s,
            end_ts = e,
            granularity = "hour",
            subtitle = MONTHS[m1] .. " " .. tostring(d1) .. " (24h)",
        }
    elseif rid == "1w" then
        local start_day = today_utc_day - 6
        local s = start_day * 86400
        local l1 = format_day_label(start_day)
        local l2 = format_day_label(today_utc_day)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = s,
            end_ts = now_ts,
            start_day = start_day,
            end_day = today_utc_day,
            granularity = "day",
            subtitle = l1 .. " – " .. l2,
        }
    elseif rid == "1M" then
        local start_day = today_utc_day - 29
        local s = start_day * 86400
        local l1 = format_day_label(start_day)
        local l2 = format_day_label(today_utc_day)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = s,
            end_ts = now_ts,
            start_day = start_day,
            end_day = today_utc_day,
            granularity = "day",
            subtitle = l1 .. " – " .. l2,
        }
    elseif MULTI_MONTH_RANGES[rid] then
        local start_day = subtract_months_day(now_utc.year, now_utc.month, now_utc.day, MULTI_MONTH_RANGES[rid])
        local l1, y1 = format_day_label(start_day)
        local l2, y2 = format_day_label(today_utc_day)
        local sub = y1 ~= y2 and (l1 .. ", " .. tostring(y1) .. " – " .. l2 .. ", " .. tostring(y2))
            or (l1 .. " – " .. l2)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = start_day * 86400,
            end_ts = now_ts,
            start_day = start_day,
            end_day = today_utc_day,
            granularity = "day",
            subtitle = sub,
        }
    elseif rid == "prev_week" then
        local days_since_mon = (now_local.wday + 5) % 7
        local this_mon = today_local_day - days_since_mon
        local prev_mon = this_mon - 7
        local prev_sun = this_mon - 1
        local l1 = format_day_label(prev_mon)
        local l2 = format_day_label(prev_sun)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = prev_mon * 86400,
            end_ts = this_mon * 86400,
            start_day = prev_mon,
            end_day = prev_sun,
            granularity = "day",
            subtitle = l1 .. " – " .. l2,
        }
    elseif rid == "this_month" then
        local start_day = days_from_civil(now_local.year, now_local.month, 1)
        local end_day = math.max(today_utc_day, start_day)
        local l1 = format_day_label(start_day)
        local l2 = format_day_label(end_day)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = start_day * 86400,
            end_ts = now_ts,
            start_day = start_day,
            end_day = end_day,
            granularity = "day",
            subtitle = l1 .. " – " .. l2,
        }
    elseif rid == "prev_month" then
        local pm_y = now_local.year
        local pm_m = now_local.month - 1
        if pm_m < 1 then
            pm_m = 12
            pm_y = pm_y - 1
        end
        local start_day = days_from_civil(pm_y, pm_m, 1)
        local next_month_day = days_from_civil(now_local.year, now_local.month, 1)
        local end_day = next_month_day - 1
        local l1 = format_day_label(start_day)
        local l2 = format_day_label(end_day)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = start_day * 86400,
            end_ts = next_month_day * 86400,
            start_day = start_day,
            end_day = end_day,
            granularity = "day",
            subtitle = l1 .. " – " .. l2 .. ", " .. tostring(pm_y),
        }
    elseif rid == "this_year" then
        local start_day = days_from_civil(now_local.year, 1, 1)
        local end_day = math.max(today_utc_day, start_day)
        local l1 = format_day_label(start_day)
        local l2 = format_day_label(end_day)
        return {
            id = rid,
            label = VALID_OR_RANGES[rid],
            start_ts = start_day * 86400,
            end_ts = now_ts,
            start_day = start_day,
            end_day = end_day,
            granularity = "day",
            subtitle = l1 .. " – " .. l2 .. ", " .. tostring(now_local.year),
        }
    else -- prev_year
        local py = now_local.year - 1
        local start_day = days_from_civil(py, 1, 1)
        local next_year_day = days_from_civil(now_local.year, 1, 1)
        local end_day = next_year_day - 1
        return {
            id = "prev_year",
            label = VALID_OR_RANGES["prev_year"],
            start_ts = start_day * 86400,
            end_ts = next_year_day * 86400,
            start_day = start_day,
            end_day = end_day,
            granularity = "day",
            subtitle = "Jan 1 – Dec 31, " .. tostring(py),
        }
    end
end

local function parse_utc_bucket_ts(raw)
    if type(raw) ~= "string" then
        return nil
    end
    local ms = parse_iso8601_ms(raw)
    if ms then
        return math.floor(ms / 1000)
    end
    local y, m, d = parse_date_ymd(raw)
    if y then
        return days_from_civil(y, m, d) * 86400
    end
    return nil
end

local function extract_analytics_rows(decoded)
    if type(decoded) ~= "table" then
        return nil
    end
    local outer = decoded.data
    if type(outer) == "table" and type(outer.data) == "table" then
        return outer.data
    end
    if type(outer) == "table" then
        return outer
    end
    return nil
end

local function build_openrouter_models(rows, spend_field, byok_field, req_field)
    local by_model = {}
    if type(rows) == "table" then
        for _, row in ipairs(rows) do
            if type(row) == "table" and type(row.model) == "string" and row.model ~= "" then
                local acc = by_model[row.model]
                if not acc then
                    acc = { model = row.model, spend = 0, byok = 0, requests = 0 }
                    by_model[row.model] = acc
                end
                acc.spend = acc.spend + (tonumber(row[spend_field]) or 0)
                acc.byok = acc.byok + (tonumber(row[byok_field]) or 0)
                acc.requests = acc.requests + (tonumber(row[req_field]) or 0)
            end
        end
    end

    local list = {}
    for _, item in pairs(by_model) do
        if item.spend > 0 or item.byok > 0 or item.requests > 0 then
            list[#list + 1] = item
        end
    end
    table.sort(list, function(a, b)
        local ta = a.spend + a.byok
        local tb = b.spend + b.byok
        if ta ~= tb then
            return ta > tb
        end
        if a.requests ~= b.requests then
            return a.requests > b.requests
        end
        return a.model < b.model
    end)

    local capped = {}
    for i = 1, math.min(#list, 20) do
        capped[i] = list[i]
    end
    return tern.json.array(capped)
end

local function build_openrouter_analytics(series_decoded, models_decoded, spec)
    local series_rows = extract_analytics_rows(series_decoded) or {}
    local models_rows = extract_analytics_rows(models_decoded) or {}

    local labels, spend, byok = {}, {}, {}
    local spend_total, byok_total, requests = 0, 0, 0

    if spec.granularity == "day" then
        local per_day = {}
        for _, row in ipairs(series_rows) do
            if type(row) == "table" then
                local raw_date = row.date__day or row.created_at__day or row.date
                local d = day_number(raw_date)
                if d then
                    local acc = per_day[d]
                    if not acc then
                        acc = { spend = 0, byok = 0, requests = 0 }
                        per_day[d] = acc
                    end
                    acc.spend = acc.spend + (tonumber(row.credits_usage) or tonumber(row.total_usage) or 0)
                    acc.byok = acc.byok + (tonumber(row.byok_usage) or 0)
                    acc.requests = acc.requests + (tonumber(row.request_count) or 0)
                end
            end
        end

        for d = spec.start_day, spec.end_day do
            local acc = per_day[d]
            local s = acc and acc.spend or 0
            local b = acc and acc.byok or 0
            local r = acc and acc.requests or 0
            local lbl = format_day_label(d)
            labels[#labels + 1] = lbl
            spend[#spend + 1] = s
            byok[#byok + 1] = b
            spend_total = spend_total + s
            byok_total = byok_total + b
            requests = requests + r
        end
    else
        local step = spec.granularity == "minute" and 60 or 3600
        local per_bucket = {}
        for _, row in ipairs(series_rows) do
            if type(row) == "table" then
                local raw_ts = row.date__minute
                    or row.created_at__minute
                    or row.date__hour
                    or row.created_at__hour
                local ts = parse_utc_bucket_ts(raw_ts)
                if ts then
                    local bkt = math.floor(ts / step) * step
                    local acc = per_bucket[bkt]
                    if not acc then
                        acc = { spend = 0, byok = 0, requests = 0 }
                        per_bucket[bkt] = acc
                    end
                    acc.spend = acc.spend + (tonumber(row.credits_usage) or tonumber(row.total_usage) or 0)
                    acc.byok = acc.byok + (tonumber(row.byok_usage) or 0)
                    acc.requests = acc.requests + (tonumber(row.request_count) or 0)
                end
            end
        end

        local start_bkt = math.floor(spec.start_ts / step) * step
        local end_bkt = math.floor(math.max(spec.end_ts - 1, spec.start_ts) / step) * step
        local use_day_hour = spec.id == "48h"
        for bkt = start_bkt, end_bkt, step do
            local acc = per_bucket[bkt]
            local s = acc and acc.spend or 0
            local b = acc and acc.byok or 0
            local r = acc and acc.requests or 0
            labels[#labels + 1] = use_day_hour and format_local_day_hour(bkt) or format_local_hm(bkt)
            spend[#spend + 1] = s
            byok[#byok + 1] = b
            spend_total = spend_total + s
            byok_total = byok_total + b
            requests = requests + r
        end
    end

    local models = build_openrouter_models(models_rows, "credits_usage", "byok_usage", "request_count")

    return {
        range_id = spec.id,
        range_label = spec.label,
        granularity = spec.granularity,
        source = "analytics",
        labels = tern.json.array(labels),
        spend = tern.json.array(spend),
        byok = tern.json.array(byok),
        spend_total = spend_total,
        byok_total = byok_total,
        requests = requests,
        range = spec.subtitle,
        models = models,
    }
end

-- Fallback for keys without analytics:view (30 completed UTC days via /api/v1/activity)
local function build_openrouter_activity(activity)
    local per_date = {}
    local rows = type(activity) == "table" and activity.data or nil
    if type(rows) == "table" then
        for _, row in ipairs(rows) do
            local y, m, d = parse_date_ymd(row.date)
            if y then
                local date = string.format("%04d-%02d-%02d", y, m, d)
                local acc = per_date[date]
                if not acc then
                    acc = { usage = 0, byok = 0, requests = 0 }
                    per_date[date] = acc
                end
                acc.usage = acc.usage + (tonumber(row.usage) or 0)
                acc.byok = acc.byok + (tonumber(row.byok_usage_inference) or 0)
                acc.requests = acc.requests + (tonumber(row.requests) or 0)
            end
        end
    end

    local first, last
    for date in pairs(per_date) do
        local day = day_number(date)
        if day then
            if not first or day < first then
                first = day
            end
            if not last or day > last then
                last = day
            end
        end
    end

    local result = {
        range_id = "1M",
        range_label = "Last 30d (activity)",
        granularity = "day",
        source = "activity",
        labels = tern.json.array(),
        spend = tern.json.array(),
        byok = tern.json.array(),
        spend_total = 0,
        byok_total = 0,
        requests = 0,
        range = nil,
        models = build_openrouter_models(rows, "usage", "byok_usage_inference", "requests"),
    }

    if first then
        local end_day = math.max(last, utc_today_day() - 1)
        local start_day = math.min(first, end_day - 29)
        local labels, spend, byok = {}, {}, {}
        for day = start_day, end_day do
            local y, m, d = civil_from_days(day)
            local date = string.format("%04d-%02d-%02d", y, m, d)
            local label = MONTHS[m] .. " " .. tostring(d)
            local acc = per_date[date]
            local own_spend = acc and acc.usage or 0
            local own = acc and acc.byok or 0
            local reqs = acc and acc.requests or 0
            labels[#labels + 1] = label
            spend[#spend + 1] = own_spend
            byok[#byok + 1] = own
            result.spend_total = result.spend_total + own_spend
            result.byok_total = result.byok_total + own
            result.requests = result.requests + reqs
        end
        result.labels = tern.json.array(labels)
        result.spend = tern.json.array(spend)
        result.byok = tern.json.array(byok)
        if #labels > 0 then
            result.range = labels[1] .. " – " .. labels[#labels]
        end
    end

    return result
end

local function describe_http_error(status, body)
    local ok, decoded = pcall(tern.json.decode, body)
    if ok and type(decoded) == "table" and type(decoded.error) == "table" then
        local message = decoded.error.message
        if type(message) == "string" and message ~= "" then
            return first_line(message)
        end
    end
    return "OpenRouter returned HTTP " .. tostring(status)
end

local function fetch_json(url, key, cb)
    tern.fetch(url, {
        headers = { Authorization = "Bearer " .. key, Accept = "application/json" },
        timeout_ms = HTTP_TIMEOUT_MS,
    }):next(function(result, err)
        if err then
            cb(nil, first_line(tostring(err)), nil)
            return
        end
        if result.error then
            cb(nil, first_line(tostring(result.error)), result.status)
            return
        end
        if result.status ~= 200 then
            cb(nil, describe_http_error(result.status, result.body), result.status)
            return
        end
        local ok, decoded = pcall(tern.json.decode, result.body)
        if not ok or type(decoded) ~= "table" then
            cb(nil, "OpenRouter returned unreadable JSON", result.status)
            return
        end
        cb(decoded, nil, result.status)
    end)
end

local function post_json(url, key, payload, cb)
    tern.fetch(url, {
        method = "POST",
        headers = {
            Authorization = "Bearer " .. key,
            Accept = "application/json",
            ["Content-Type"] = "application/json",
        },
        body = tern.json.encode(payload),
        timeout_ms = HTTP_TIMEOUT_MS,
    }):next(function(result, err)
        if err then
            cb(nil, first_line(tostring(err)), nil)
            return
        end
        if result.error then
            cb(nil, first_line(tostring(result.error)), result.status)
            return
        end
        if result.status ~= 200 then
            cb(nil, describe_http_error(result.status, result.body), result.status)
            return
        end
        local ok, decoded = pcall(tern.json.decode, result.body)
        if not ok or type(decoded) ~= "table" then
            cb(nil, "OpenRouter returned unreadable JSON", result.status)
            return
        end
        cb(decoded, nil, result.status)
    end)
end

local function fetch_openrouter(range_override)
    local requested_range = normalize_or_range(range_override or saved_or_range())
    if in_flight.openrouter then
        pending_or_range = requested_range
        return
    end
    in_flight.openrouter = true
    pending_or_range = nil
    refresh_chrome()

    local function drain_pending()
        if unloaded then
            return
        end
        local next_range = pending_or_range
        pending_or_range = nil
        if next_range and next_range ~= requested_range then
            fetch_openrouter(next_range)
        end
    end

    tern.secrets.get(SECRET):next(function(key, err)
        if unloaded then
            in_flight.openrouter = false
            return
        end
        if err then
            in_flight.openrouter = false
            fail_provider("openrouter", "Keychain error: " .. first_line(tostring(err)), { has_key = false })
            drain_pending()
            return
        end
        if not key or key == "" then
            in_flight.openrouter = false
            fail_provider("openrouter", "No OpenRouter management key saved.", { has_key = false })
            drain_pending()
            return
        end

        local spec = compute_or_range_spec(requested_range)
        local time_range = {
            start = format_iso_utc(spec.start_ts),
            ["end"] = format_iso_utc(spec.end_ts),
        }

        local pending = 3
        local credits_data, credits_err = nil, nil
        local series_data, series_err, series_status = nil, nil, nil
        local models_data, models_err = nil, nil

        local function commit_openrouter_result(act, act_err)
            in_flight.openrouter = false
            if unloaded then
                return
            end

            if not credits_data and not act then
                fail_provider("openrouter", credits_err or act_err or "OpenRouter request failed", { has_key = true })
                drain_pending()
                return
            end

            local now = epoch_now_ms()
            local prev = current_snapshot and current_snapshot.openrouter
            local entry = shallow_copy(prev)
            entry.has_key = true
            entry.checked_at = now

            if credits_data then
                local totals = type(credits_data.data) == "table" and credits_data.data or nil
                if totals then
                    local total_credits = tonumber(totals.total_credits)
                    local total_usage = tonumber(totals.total_usage)
                    entry.credits = total_credits
                    entry.usage = total_usage
                    if total_credits ~= nil and total_usage ~= nil then
                        entry.remaining = total_credits - total_usage
                    end
                end
            end

            if act then
                entry.range_id = act.range_id
                entry.range_label = act.range_label
                entry.granularity = act.granularity
                entry.source = act.source
                entry.labels = act.labels
                entry.spend = act.spend
                entry.byok = act.byok
                entry.spend_total = act.spend_total
                entry.byok_total = act.byok_total
                entry.requests = act.requests
                entry.range = act.range
                entry.models = act.models
            end

            if credits_err or act_err then
                entry.status = "error"
                entry.error = truncate(
                    credits_err and ("Credits: " .. credits_err) or ("Analytics: " .. tostring(act_err)),
                    160
                )
                if entry.fetched_at == nil then
                    entry.fetched_at = now
                end
            else
                entry.status = "ok"
                entry.error = nil
                entry.fetched_at = now
            end

            commit_provider("openrouter", entry)
            drain_pending()
        end

        local function finish()
            pending = pending - 1
            if pending > 0 then
                return
            end
            if series_data then
                local act = build_openrouter_analytics(series_data, models_data, spec)
                commit_openrouter_result(act, models_err)
                return
            end
            -- Fall back to /api/v1/activity if the management key lacks analytics permission
            if series_status == 401 or series_status == 403 then
                fetch_json(ACTIVITY_URL, key, function(activity_data, activity_err)
                    if activity_data then
                        local act = build_openrouter_activity(activity_data)
                        commit_openrouter_result(act, nil)
                    else
                        commit_openrouter_result(nil, activity_err or series_err)
                    end
                end)
                return
            end
            commit_openrouter_result(nil, series_err)
        end

        fetch_json(CREDITS_URL, key, function(data, ferr)
            credits_data = data
            credits_err = ferr
            finish()
        end)

        post_json(ANALYTICS_URL, key, {
            metrics = { "credits_usage", "byok_usage", "request_count" },
            granularity = spec.granularity,
            time_range = time_range,
            limit = 500,
        }, function(data, ferr, status)
            series_data = data
            series_err = ferr
            series_status = status
            finish()
        end)

        post_json(ANALYTICS_URL, key, {
            metrics = { "credits_usage", "byok_usage", "request_count" },
            dimensions = { "model" },
            time_range = time_range,
            limit = 100,
        }, function(data, ferr)
            models_data = data
            models_err = ferr
            finish()
        end)
    end)
end

local function refresh_all()
    fetch_codex()
    fetch_antigravity()
    fetch_openrouter()
    commit_snapshot_flags()
end

-- Footer widget formatting (pure, < 4 ms budget)
local function widget_tone_for_fraction(fraction)
    if fraction <= 0.10 then
        return "error"
    end
    if fraction <= 0.25 then
        return "warn"
    end
    return nil
end

local function tone_rank(tone)
    if tone == "error" then
        return 3
    end
    if tone == "warn" then
        return 2
    end
    if tone == "ok" then
        return 1
    end
    return 0
end

local function worst_tone(a, b)
    if tone_rank(b) > tone_rank(a) then
        return b
    end
    return a
end

local function short_group_name(name)
    local lower = string.lower(tostring(name or ""))
    if string.find(lower, "gemini", 1, true) then
        return "Gemini"
    end
    if string.find(lower, "claude", 1, true) then
        return "Claude/GPT"
    end
    return truncate(name, 14)
end

local function short_window_label(window_id, fallback_name)
    local w = string.lower(tostring(window_id or ""))
    if w == "5h" or string.find(w, "5 hour", 1, true) then
        return "5h"
    end
    if w == "weekly" or w == "7d" or string.find(w, "7 day", 1, true) or string.find(w, "week", 1, true) then
        return "7d"
    end
    return truncate(fallback_name or window_id or "", 10)
end

local function sort_buckets_for_display(buckets)
    local ordered = {}
    for _, b in ipairs(buckets) do
        ordered[#ordered + 1] = b
    end
    table.sort(ordered, function(a, b)
        local wa = tostring(a.window or "")
        local wb = tostring(b.window or "")
        if wa == "5h" and wb ~= "5h" then
            return true
        end
        if wb == "5h" and wa ~= "5h" then
            return false
        end
        return tostring(a.id or "") < tostring(b.id or "")
    end)
    return ordered
end

local function css_tone_color(fraction)
    if fraction <= 0.10 then
        return "var(--bad)"
    end
    if fraction <= 0.25 then
        return "var(--warn)"
    end
    return "var(--ok)"
end

local function build_status_row(snap, now)
    local status_text
    if is_refreshing() then
        status_text = "Refreshing…"
    elseif snap and type(snap.updated_at) == "number" and snap.updated_at > 0 then
        status_text = ago(now - snap.updated_at)
    else
        status_text = "No data yet"
    end
    return {
        id = "controls",
        label = "Updated",
        text = status_text,
        tone = "muted",
        actions = {
            { id = "refresh", label = "Refresh" },
            { id = "open", label = "Open" },
        },
    }
end

local function build_provider_cards(snap, now)
    local status_row = build_status_row(snap, now)

    local function make_card_builder()
        local rows = {}
        local bars = {}
        return {
            rows = rows,
            bars = bars,
            add_bar = function(label, fraction, color_override)
                local idx = #rows + 1
                rows[idx] = {
                    label = label,
                    text = " ",
                    tone = widget_tone_for_fraction(fraction),
                }
                bars[#bars + 1] = {
                    idx = idx,
                    pct = pct_int(fraction),
                    color = color_override or css_tone_color(fraction),
                }
            end,
            add_text = function(label, text, tone)
                rows[#rows + 1] = {
                    label = label,
                    text = truncate(text, 180),
                    tone = tone,
                }
            end,
            finish = function()
                rows[#rows + 1] = status_row
            end,
        }
    end

    -- Codex
    local codex_card = make_card_builder()
    local codex_min, codex_has_err = nil, false
    local codex = snap and snap.codex
    if type(codex) == "table" then
        if type(codex.limits) == "table" and #codex.limits > 0 then
            for _, lim in ipairs(codex.limits) do
                local f = tonumber(lim.remaining_fraction)
                if f ~= nil then
                    if codex_min == nil or f < codex_min then
                        codex_min = f
                    end
                    codex_card.add_bar(short_window_label(lim.id, lim.label), f)
                end
            end
        end
        if codex.status == "error" then
            codex_has_err = true
            if codex_min == nil then
                codex_card.add_text("Error", codex.error or "Failed to fetch Codex usage", "error")
            end
        end
    elseif in_flight.codex then
        codex_card.add_text("Status", "Loading…", "muted")
    end
    codex_card.finish()

    -- Gemini (only Gemini Models group)
    local gemini_card = make_card_builder()
    local gemini_min, agy_has_err = nil, false
    local agy = snap and snap.antigravity
    if type(agy) == "table" then
        local chosen_group = nil
        if type(agy.groups) == "table" and #agy.groups > 0 then
            for _, group in ipairs(agy.groups) do
                if type(group) == "table" and string.find(string.lower(tostring(group.name or "")), "gemini", 1, true) then
                    chosen_group = group
                    break
                end
            end
            if not chosen_group then
                chosen_group = agy.groups[1]
            end
        end
        if chosen_group and type(chosen_group.buckets) == "table" then
            for _, bucket in ipairs(sort_buckets_for_display(chosen_group.buckets)) do
                local f = tonumber(bucket.remaining_fraction)
                if f ~= nil then
                    if gemini_min == nil or f < gemini_min then
                        gemini_min = f
                    end
                    gemini_card.add_bar(short_window_label(bucket.window, bucket.name), f)
                end
            end
        end
        if agy.status == "error" then
            agy_has_err = true
            if gemini_min == nil then
                gemini_card.add_text("Error", agy.error or "Failed to fetch Gemini usage", "error")
            end
        end
    elseif in_flight.antigravity then
        gemini_card.add_text("Status", "Loading…", "muted")
    end
    gemini_card.finish()

    -- OpenRouter
    local or_card = make_card_builder()
    local or_remaining, or_fraction, or_tone, or_has_err, or_has_key = nil, nil, nil, false, true
    local openrouter = snap and snap.openrouter
    if type(openrouter) == "table" then
        or_has_key = openrouter.has_key ~= false
        if type(openrouter.remaining) == "number" then
            or_remaining = openrouter.remaining
            if or_remaining <= 0 then
                or_tone = "error"
            elseif or_remaining < 5 then
                or_tone = "warn"
            end
            if type(openrouter.credits) == "number" and openrouter.credits > 0 then
                or_fraction = clamp01(or_remaining / openrouter.credits)
                local bar_color = or_tone == "error" and "var(--bad)"
                    or (or_tone == "warn" and "var(--warn)" or "var(--ok)")
                or_card.add_bar(money(or_remaining), or_fraction, bar_color)
            else
                or_card.add_text("Balance", money(or_remaining), or_tone)
            end
        end
        if openrouter.status == "error" then
            or_has_err = true
            if or_remaining == nil then
                or_card.add_text("Error", openrouter.error or "Failed to fetch OpenRouter usage", "error")
            end
        end
    elseif in_flight.openrouter then
        or_card.add_text("Status", "Loading…", "muted")
    end
    or_card.finish()

    return {
        codex = { min = codex_min, has_err = codex_has_err, card = codex_card.rows, bars = codex_card.bars },
        gemini = { min = gemini_min, has_err = agy_has_err, card = gemini_card.rows, bars = gemini_card.bars },
        openrouter = {
            remaining = or_remaining,
            fraction = or_fraction,
            tone = or_tone,
            has_err = or_has_err,
            has_key = or_has_key,
            card = or_card.rows,
            bars = or_card.bars,
        },
    }
end

update_card_css = function()
    local cards = build_provider_cards(current_snapshot, epoch_now_ms())
    local rules = {}

    local function emit_bars(widget_id, bars)
        local base = ".wgc[data-widget='usage-display/" .. widget_id .. "']"
        for _, b in ipairs(bars) do
            local p = tostring(b.pct) .. "%"
            rules[#rules + 1] = base
                .. " .wgc-plugin-row:nth-child("
                .. tostring(b.idx)
                .. ") .wgc-v { flex: 1; height: 8px; border-radius: 999px; font-size: 0; color: transparent; background-image: linear-gradient(to right, "
                .. b.color
                .. " 0%, "
                .. b.color
                .. " "
                .. p
                .. ", var(--l2) "
                .. p
                .. ", var(--l2) 100%); }"
        end
    end

    emit_bars("codex", cards.codex.bars)
    emit_bars("gemini", cards.gemini.bars)
    emit_bars("openrouter", cards.openrouter.bars)

    pcall(tern.css, "usage-display-card", table.concat(rules, "\n"))
end

local function render_codex_widget(_pane)
    local c = build_provider_cards(current_snapshot, epoch_now_ms()).codex
    local text = is_refreshing() and "…" or "—"
    local tone = nil
    if c.min ~= nil then
        text = tostring(pct_int(c.min)) .. "%" .. (c.has_err and "*" or "")
        tone = c.has_err and worst_tone(widget_tone_for_fraction(c.min), "warn") or widget_tone_for_fraction(c.min)
    elseif c.has_err then
        text = "!"
        tone = "error"
    end
    return {
        text = text,
        tone = tone,
        command = "plugin.usage-display.widget-click",
        value = c.min,
        card = c.card,
    }
end

local function render_gemini_widget(_pane)
    local g = build_provider_cards(current_snapshot, epoch_now_ms()).gemini
    local text = is_refreshing() and "…" or "—"
    local tone = nil
    if g.min ~= nil then
        text = tostring(pct_int(g.min)) .. "%" .. (g.has_err and "*" or "")
        tone = g.has_err and worst_tone(widget_tone_for_fraction(g.min), "warn") or widget_tone_for_fraction(g.min)
    elseif g.has_err then
        text = "!"
        tone = "error"
    end
    return {
        text = text,
        tone = tone,
        command = "plugin.usage-display.widget-click",
        value = g.min,
        card = g.card,
    }
end

local function render_openrouter_widget(_pane)
    local o = build_provider_cards(current_snapshot, epoch_now_ms()).openrouter
    local text = is_refreshing() and "…" or "—"
    local tone = nil
    if o.remaining ~= nil then
        text = money(o.remaining) .. (o.has_err and "*" or "")
        tone = o.has_err and worst_tone(o.tone, "warn") or o.tone
    elseif o.has_err then
        text = o.has_key and "!" or "key?"
        tone = "error"
    end
    return {
        text = text,
        tone = tone,
        command = "plugin.usage-display.widget-click",
        value = o.fraction,
        card = o.card,
    }
end

-- Block navigation & commands
-- A glimpse closes on the press of a click outside it; the widget's click action runs on
-- release, so allow the time a press can last before considering the close part of the click.
local GLIMPSE_DISMISS_CLICK_MS = 500
local pending_widget_click = nil
local active_glimpse_pane = nil
local last_glimpse_closed_at = -1000

local function cancel_pending_widget_click()
    if pending_widget_click then
        pending_widget_click:cancel()
        pending_widget_click = nil
    end
end

tern.on("pane_closed", function(ev)
    if ev.pane ~= nil and ev.pane == active_glimpse_pane then
        active_glimpse_pane = nil
        last_glimpse_closed_at = tern.now()
    end
end)

local function tree_has_pane(node, target)
    if type(node) ~= "table" then
        return false
    end
    if node.pane == target then
        return true
    end
    return tree_has_pane(node[1], target) or tree_has_pane(node[2], target)
end

-- Glimpse panes appear in session:panes() without being in the tab's split tree or floats.
local function is_glimpse_pane(cx, pane_info)
    if pane_info.floating or pane_info.parked or pane_info.tab == nil then
        return false
    end
    local layout = cx.session:layout(pane_info.tab)
    if not layout then
        return false
    end
    if tree_has_pane(layout.root, pane_info.pane) then
        return false
    end
    for _, fl in layout.floats or {} do
        if fl.pane == pane_info.pane then
            return false
        end
    end
    return true
end

local function active_tab(cx)
    local focused = cx.session:focused()
    if focused ~= nil then
        return cx.session:tab_of(focused)
    end
    return nil
end

local function find_usage_panes(cx)
    local current_tab = active_tab(cx)
    local split_any = nil
    local split_current = nil
    local glimpse_any = nil
    local glimpse_current = nil

    for _, pane in cx.session:panes() do
        if pane.block == BLOCK then
            if is_glimpse_pane(cx, pane) then
                if current_tab ~= nil and pane.tab == current_tab then
                    glimpse_current = pane.pane
                elseif glimpse_any == nil then
                    glimpse_any = pane.pane
                end
            else
                if current_tab ~= nil and pane.tab == current_tab then
                    split_current = pane.pane
                elseif split_any == nil then
                    split_any = pane.pane
                end
            end
        end
    end

    return split_current or split_any, glimpse_current, glimpse_any
end

local function ensure_fresh_snapshot()
    local stored = load_snapshot()
    current_snapshot = stored
    local updated = tonumber(stored.updated_at) or 0
    local age = epoch_now_ms() - updated
    if updated == 0 or age < 0 or age > STALE_MS then
        refresh_all()
    else
        refresh_chrome()
    end
end

local function open_split(cx)
    local split_pane, glimpse_current, glimpse_any = find_usage_panes(cx)
    active_glimpse_pane = nil
    last_glimpse_closed_at = -1000
    if glimpse_current then
        cx.layout:close(glimpse_current)
    end
    if glimpse_any then
        cx.layout:close(glimpse_any)
    end
    if split_pane then
        cx.layout:focus(split_pane)
    else
        cx:new_block(BLOCK, nil, "beside")
    end
    ensure_fresh_snapshot()
end

local function toggle_popup(cx)
    local _, glimpse_current, glimpse_any = find_usage_panes(cx)
    active_glimpse_pane = nil
    last_glimpse_closed_at = -1000
    if glimpse_current then
        cx.layout:close(glimpse_current)
        return
    end
    if glimpse_any then
        cx.layout:close(glimpse_any)
    end
    active_glimpse_pane = cx:new_block(BLOCK, nil, "glimpse")
    ensure_fresh_snapshot()
end

local function handle_widget_click(cx)
    if pending_widget_click then
        cancel_pending_widget_click()
        open_split(cx)
        return
    end
    -- Clicking the widget bar while a glimpse is open dismisses the glimpse around the same
    -- click (pane_closed may arrive just before or on the next frame after this handler);
    -- treat a single click as a clean toggle while still letting a fast second click open a split.
    local click_at = tern.now()
    local tracked_glimpse = active_glimpse_pane
    local _, glimpse_at_click = find_usage_panes(cx)
    local dismissed_by_this_click = glimpse_at_click ~= nil
        or tracked_glimpse ~= nil
        or math.abs(last_glimpse_closed_at - click_at) <= GLIMPSE_DISMISS_CLICK_MS
    if dismissed_by_this_click then
        last_glimpse_closed_at = -1000
    end
    pending_widget_click = tern.timer(DOUBLE_CLICK_MS, function(timer_cx)
        pending_widget_click = nil
        if unloaded or not timer_cx then
            return
        end
        if dismissed_by_this_click then
            last_glimpse_closed_at = -1000
            local _, still_open = find_usage_panes(timer_cx)
            local target = still_open
            if target == nil and tracked_glimpse ~= nil then
                for _, pane in timer_cx.session:panes() do
                    if pane.pane == tracked_glimpse and pane.block == BLOCK then
                        target = tracked_glimpse
                        break
                    end
                end
            end
            if target then
                if active_glimpse_pane == target then
                    active_glimpse_pane = nil
                end
                timer_cx.layout:close(target)
            end
            return
        end
        toggle_popup(timer_cx)
    end)
end

tern.chrome.widget("codex", {
    name = "Codex Usage",
    description = "ChatGPT Plus / Codex remaining limit with OpenAI icon",
    icon = "provider-openai",
    styles = { "ring", "bar", "text" },
    render = render_codex_widget,
})

tern.chrome.widget("gemini", {
    name = "Gemini Usage",
    description = "Google AI Pro / Gemini remaining limit with Gemini icon",
    icon = "provider-gemini",
    styles = { "ring", "bar", "text" },
    render = render_gemini_widget,
})

tern.chrome.widget("openrouter", {
    name = "OpenRouter Balance",
    description = "OpenRouter credit balance with OpenRouter icon",
    icon = "provider-openrouter",
    styles = { "text", "bar", "ring" },
    render = render_openrouter_widget,
})

local OUR_WIDGETS = { codex = true, gemini = true, openrouter = true }

tern.on("widget_action", function(ev, cx)
    if not OUR_WIDGETS[ev.widget] or ev.row ~= "controls" then
        return false
    end
    if ev.act == "refresh" then
        refresh_all()
        return true
    end
    if ev.act == "open" and cx then
        open_split(cx)
        return true
    end
    return false
end)

tern.command({
    id = "open",
    title = "Usage display",
    icon = "chart",
    group = "Usage Display",
    run = function(cx)
        open_split(cx)
    end,
})

tern.command({
    id = "popup",
    title = "Usage display popup",
    icon = "chart",
    group = "Usage Display",
    run = function(cx)
        toggle_popup(cx)
    end,
})

tern.command({
    id = "widget-click",
    title = "Usage display widget click",
    icon = "chart",
    group = "Usage Display",
    available = function()
        return false
    end,
    run = function(cx)
        handle_widget_click(cx)
    end,
})

tern.command({
    id = "refresh",
    title = "Refresh usage",
    icon = "repeat",
    group = "Usage Display",
    run = function(cx)
        refresh_all()
        cx:toast("info", "Refreshing usage…")
    end,
})

tern.command({
    id = "set-key",
    title = "Set OpenRouter management key",
    icon = "key",
    group = "Usage Display",
    run = function(cx)
        cx:prompt({
            placeholder = "OpenRouter management key",
            icon = "key",
            action = "save",
        }):next(function(text, _err, fresh)
            local context = fresh or cx
            if not text or text == "" then
                return
            end
            tern.secrets.set(SECRET, text):next(function(_, save_error, saved)
                local target = saved or context
                if save_error then
                    target:toast("error", "Could not save the management key", save_error)
                    return
                end
                target:toast("success", "OpenRouter management key saved")
                fetch_openrouter()
            end)
        end)
    end,
})

tern.on("unload", function()
    unloaded = true
    cancel_pending_widget_click()
    stop_codex_child(active_codex_child)
    stop_codex_child(active_codex_reset_child)
    pcall(tern.css, "usage-display-card", "")
end)

-- Startup hydration & polling loop
current_snapshot = load_snapshot()
last_want_seen = tonumber(kv_get(WANT)) or 0
do
    local existing_reset = kv_get(WANT_CODEX_RESET)
    last_reset_seen = type(existing_reset) == "table" and (tonumber(existing_reset.id) or 0) or 0
    local existing_or_range = kv_get(WANT_OR_RANGE)
    last_or_range_seen = type(existing_or_range) == "table" and (tonumber(existing_or_range.id) or 0) or 0
end
last_chrome_tick = tern.now()
refresh_chrome()

tern.timer(500, function()
    if unloaded then
        return
    end
    local stored = load_snapshot()
    current_snapshot = stored
    local updated = tonumber(stored.updated_at) or 0
    local age = epoch_now_ms() - updated
    if updated == 0 or age < 0 or age > STALE_MS then
        refresh_all()
    else
        refresh_chrome()
    end
end)

local function tick()
    if unloaded then
        return
    end

    local now_epoch = epoch_now_ms()
    local now_mono = tern.now()

    local reset_req = kv_get(WANT_CODEX_RESET)
    local reset_req_id = type(reset_req) == "table" and (tonumber(reset_req.id) or 0) or 0
    if reset_req_id > last_reset_seen then
        last_reset_seen = reset_req_id
        local req_age = now_epoch - reset_req_id
        if req_age >= -5000 and req_age <= RESET_REQ_MAX_AGE_MS then
            run_codex_reset(reset_req)
        end
    end

    local or_range_req = kv_get(WANT_OR_RANGE)
    local or_range_req_id = type(or_range_req) == "table" and (tonumber(or_range_req.id) or 0) or 0
    if or_range_req_id > last_or_range_seen then
        last_or_range_seen = or_range_req_id
        local requested_range = normalize_or_range(or_range_req.range)
        fetch_openrouter(requested_range)
    end

    local wanted = tonumber(kv_get(WANT)) or 0
    if wanted > last_want_seen then
        last_want_seen = wanted
        refresh_all()
    else
        local disk = load_snapshot()
        local disk_updated = tonumber(disk.updated_at) or 0
        local mem_updated = current_snapshot and tonumber(current_snapshot.updated_at) or 0
        if disk_updated > mem_updated then
            current_snapshot = disk
            refresh_chrome()
        end

        local effective_updated = math.max(disk_updated, mem_updated)
        local age = now_epoch - effective_updated
        if not is_refreshing() and (effective_updated == 0 or age < 0 or age >= STALE_MS) then
            refresh_all()
        elseif now_mono - last_chrome_tick >= CLOCK_REFRESH_MS then
            last_chrome_tick = now_mono
            refresh_chrome()
        end
    end

    tern.timer(TICK_MS, tick)
end

tern.timer(TICK_MS, tick)
