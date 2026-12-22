-- Renders the unified usage snapshot the window half stores in tern.kv:
-- ChatGPT Plus/Codex, Google AI Pro/Antigravity, and OpenRouter credits & analytics.

local ui = tern.ui
local SNAPSHOT = "snapshot"
local WANT = "want_refresh"
local WANT_CODEX_RESET = "want_codex_reset"
local WANT_OR_RANGE = "want_or_range"
local OR_RANGE_KEY = "openrouter_range"
local POLL_MS = 1000
local CLOCK_RERENDER_MS = 30000
local RESET_STATUS_TTL_MS = 5 * 60 * 1000
local DEFAULT_OR_RANGE = "1M"

local OR_RANGE_OPTIONS = {
    { value = "15m", label = "Last 15m", detail = "15m", group = "Rolling" },
    { value = "30m", label = "Last 30m", detail = "30m", group = "Rolling" },
    { value = "1h", label = "Last 1h", detail = "1h", group = "Rolling" },
    { value = "3h", label = "Last 3h", detail = "3h", group = "Rolling" },
    { value = "24h", label = "Last 24h", detail = "24h", group = "Rolling" },
    { value = "48h", label = "Last 48h", detail = "48h", group = "Rolling" },
    { value = "1w", label = "Last 1w", detail = "7d", group = "Rolling" },
    { value = "1M", label = "Last 1M", detail = "30d", group = "Rolling" },
    { value = "2M", label = "Last 2M", detail = "2M", group = "Rolling" },
    { value = "3M", label = "Last 3M", detail = "3M", group = "Rolling" },
    { value = "4M", label = "Last 4M", detail = "4M", group = "Rolling" },
    { value = "5M", label = "Last 5M", detail = "5M", group = "Rolling" },
    { value = "6M", label = "Last 6M", detail = "6M", group = "Rolling" },
    { value = "yesterday", label = "Yesterday", detail = "24h", group = "Calendar" },
    { value = "prev_week", label = "Previous Week", detail = "1w", group = "Calendar" },
    { value = "this_month", label = "This Month", detail = "MTD", group = "Calendar" },
    { value = "prev_month", label = "Previous Month", detail = "1M", group = "Calendar" },
    { value = "this_year", label = "This Year", detail = "Jan 1", group = "Calendar" },
    { value = "prev_year", label = "Previous Year", detail = "Jan 1 – Dec 31", group = "Calendar" },
}

local VALID_OR_RANGES = {}
for _, opt in ipairs(OR_RANGE_OPTIONS) do
    VALID_OR_RANGES[opt.value] = opt.label
end

local function pane_running(pane)
    for _, info in tern.pane.list() do
        if info.pane == pane then
            return true
        end
    end
    return false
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
    return nil
end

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

local function block_tone(fraction)
    if fraction <= 0.10 then
        return "error"
    end
    if fraction <= 0.25 then
        return "warning"
    end
    return "success"
end

local function span_tone(fraction)
    if fraction <= 0.10 then
        return "error strong num"
    end
    if fraction <= 0.25 then
        return "warning strong num"
    end
    return "num"
end

local function short_limit_label(id_or_window, fallback)
    local w = string.lower(tostring(id_or_window or ""))
    if w == "5h" or string.find(w, "5 hour", 1, true) then
        return "5h"
    end
    if w == "7d" or w == "weekly" or string.find(w, "7 day", 1, true) or string.find(w, "week", 1, true) then
        return "7d"
    end
    return tostring(fallback or id_or_window or "Limit")
end

local function meter_node(fraction, label_text, resets_at_ms, now_ms)
    local f = clamp01(fraction)
    local spans = {
        ui.span(label_text, "strong"),
        ui.span(" " .. tostring(pct_int(f)) .. "% left", span_tone(f)),
    }
    local reset_str = format_reset(resets_at_ms, now_ms)
    if reset_str then
        spans[#spans + 1] = ui.span(" · resets in " .. reset_str, "muted")
    elseif f >= 0.999 then
        spans[#spans + 1] = ui.span(" · full", "muted")
    end
    return ui.node("row", { gap = "md", align = "center" }, {
        ui.node("text", {
            spans = spans,
            min = { w = "28ch" },
            max = { w = "28ch" },
            shrink = 0,
        }),
        ui.node("meter", {
            value = f,
            tone = block_tone(f),
            size = "md",
            grow = 1,
        }),
    })
end

local function provider_meta(entry, refreshing, now_ms, prefix)
    local parts = {}
    if prefix and prefix ~= "" then
        parts[#parts + 1] = prefix
    end
    if refreshing then
        parts[#parts + 1] = "refreshing…"
    elseif type(entry) == "table" and type(entry.fetched_at) == "number" and entry.fetched_at > 0 then
        local age = ago(now_ms - entry.fetched_at)
        if entry.status == "error" then
            parts[#parts + 1] = "stale · " .. age
        else
            parts[#parts + 1] = age
        end
    elseif type(entry) == "table" and entry.status == "error" then
        parts[#parts + 1] = "error"
    else
        parts[#parts + 1] = "pending"
    end
    return { ui.span(table.concat(parts, " · "), "muted") }
end

local function capitalize(s)
    if type(s) ~= "string" or s == "" then
        return nil
    end
    return string.upper(string.sub(s, 1, 1)) .. string.sub(s, 2)
end

local function render_codex_card(codex, refreshing, now_ms, reset_ui)
    local plan_raw = type(codex) == "table" and type(codex.plan_type) == "string" and codex.plan_type or nil
    local plan = capitalize(plan_raw)
    local title = (plan_raw == nil or plan_raw == "plus") and "ChatGPT Plus / Codex" or "ChatGPT / Codex"
    local meta = provider_meta(codex, refreshing, now_ms, plan)
    local body = {}

    if type(codex) ~= "table" then
        body[#body + 1] = ui.text({ ui.span(refreshing and "Fetching Codex usage…" or "No Codex data yet. Press r to refresh.", "muted") })
        return ui.card({ ui.span(title, "strong") }, body, { key = "codex", icon = "provider-openai", meta = meta })
    end

    if codex.error then
        body[#body + 1] = ui.text({ ui.span(tostring(codex.error), "error") })
    end

    if type(codex.limits) == "table" and #codex.limits > 0 then
        for _, lim in ipairs(codex.limits) do
            if type(lim.remaining_fraction) == "number" then
                body[#body + 1] = meter_node(
                    lim.remaining_fraction,
                    short_limit_label(lim.id, lim.label),
                    lim.resets_at_ms,
                    now_ms
                )
            end
        end
    elseif not codex.error then
        body[#body + 1] = ui.text({ ui.span("No Codex limit windows reported.", "muted") })
    end

    local has_credits = type(codex.reset_credits) == "number" and codex.reset_credits > 0
    local reset_pending = reset_ui and reset_ui.pending or false
    local reset_armed = has_credits and not reset_pending and reset_ui and reset_ui.armed or false
    local reset_notice = reset_ui and reset_ui.notice or nil

    if has_credits or reset_pending or reset_notice then
        body[#body + 1] = ui.rule("")
    end

    if reset_pending then
        body[#body + 1] = ui.node("row", { gap = "sm" }, {
            ui.button("Resetting…", {
                size = "sm",
                busy = true,
            }),
            ui.text({ ui.span("Redeeming Codex reset credit…", "muted") }),
        })
    elseif has_credits then
        local noun = codex.reset_credits == 1 and "reset credit" or "reset credits"
        local credit_spans = {
            ui.span(tostring(codex.reset_credits) .. " " .. noun .. " available", "muted"),
        }
        local exp_str = format_reset(codex.reset_expires_at_ms, now_ms)
        if exp_str then
            credit_spans[#credit_spans + 1] = ui.span(" · expires in " .. exp_str, "muted")
        end

        if reset_armed then
            body[#body + 1] = ui.node("col", { gap = "xs" }, {
                ui.text({
                    ui.span("Spend 1 reset credit to reset Codex limits now?", "warning strong"),
                }),
                ui.node("row", { gap = "sm" }, {
                    ui.button("Confirm reset", {
                        size = "sm",
                        variant = "danger",
                        actions = { click = "codex_reset_confirm" },
                    }),
                    ui.button("Cancel", {
                        size = "sm",
                        variant = "quiet",
                        actions = { click = "codex_reset_cancel" },
                    }),
                }),
            })
        else
            body[#body + 1] = ui.node("row", { gap = "sm" }, {
                ui.text(credit_spans),
                ui.button("Use reset credit", {
                    size = "sm",
                    variant = "default",
                    actions = { click = "codex_reset_arm" },
                }),
            })
        end
    end

    if reset_notice then
        local tone_cls = reset_notice.status == "ok" and "success" or "error"
        body[#body + 1] = ui.text({ ui.span(reset_notice.message, tone_cls) })
    end

    return ui.card({ ui.span(title, "strong") }, body, {
        key = "codex",
        icon = "provider-openai",
        meta = meta,
    })
end

local function sort_buckets(buckets)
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

local function bucket_label(bucket)
    return short_limit_label(bucket.window, bucket.name)
end

local function group_header_node(name)
    local lower = string.lower(tostring(name or ""))
    local row_items = {}
    if string.find(lower, "gemini", 1, true) then
        row_items[#row_items + 1] = ui.node("icon", { name = "provider-gemini" })
    elseif string.find(lower, "claude", 1, true) then
        row_items[#row_items + 1] = ui.node("icon", { name = "provider-anthropic" })
        if string.find(lower, "gpt", 1, true) then
            row_items[#row_items + 1] = ui.node("icon", { name = "provider-openai" })
        end
    end
    row_items[#row_items + 1] = ui.text({ ui.span(tostring(name or "Models"), "strong") })
    return ui.node("row", { gap = "xs" }, row_items)
end

local function render_antigravity_card(agy, refreshing, now_ms)
    local meta = provider_meta(agy, refreshing, now_ms, nil)
    local body = {}

    if type(agy) ~= "table" then
        body[#body + 1] = ui.text({ ui.span(refreshing and "Fetching Antigravity usage…" or "No Antigravity data yet. Press r to refresh.", "muted") })
        return ui.card({ ui.span("Google AI Pro / Antigravity", "strong") }, body, {
            key = "antigravity",
            icon = "provider-google",
            meta = meta,
        })
    end

    if agy.error then
        body[#body + 1] = ui.text({ ui.span(tostring(agy.error), "error") })
    end

    if type(agy.groups) == "table" and #agy.groups > 0 then
        for i, group in ipairs(agy.groups) do
            if i > 1 then
                body[#body + 1] = ui.rule("")
            end
            body[#body + 1] = group_header_node(group.name)
            if type(group.buckets) == "table" then
                for _, bucket in ipairs(sort_buckets(group.buckets)) do
                    if type(bucket.remaining_fraction) == "number" then
                        body[#body + 1] = meter_node(
                            bucket.remaining_fraction,
                            bucket_label(bucket),
                            bucket.resets_at_ms,
                            now_ms
                        )
                    end
                end
            end
        end
    elseif not agy.error then
        body[#body + 1] = ui.text({ ui.span("No Antigravity quota groups reported.", "muted") })
    end

    return ui.card({ ui.span("Google AI Pro / Antigravity", "strong") }, body, {
        key = "antigravity",
        icon = "provider-google",
        meta = meta,
    })
end

local function short_model_name(full_name)
    local s = tostring(full_name or "unknown")
    local slash = string.find(s, "/", 1, true)
    local name = slash and string.sub(s, slash + 1) or s
    if #name > 28 then
        return string.sub(name, 1, 27) .. "…"
    end
    return name
end

local function format_count(n)
    local v = math.floor((tonumber(n) or 0) + 0.5)
    local s = tostring(v)
    local out = ""
    local len = #s
    for i = 1, len do
        out = out .. string.sub(s, i, i)
        local rem = len - i
        if rem > 0 and rem % 3 == 0 then
            out = out .. ","
        end
    end
    return out
end

local function openrouter_tiles(entry, range_label)
    local items = {}
    if type(entry.credits) == "number" and type(entry.usage) == "number" then
        local balance = entry.credits - entry.usage
        local tone = nil
        if balance <= 0 then
            tone = "error"
        elseif balance < 5 then
            tone = "warning"
        end
        items[#items + 1] = {
            label = "Credit balance",
            value = money(balance),
            sub = money(entry.usage) .. " of " .. money(entry.credits) .. " used",
            tone = tone,
        }
    end
    local sub_range = entry.range or range_label
    if type(entry.spend_total) == "number" or type(entry.labels) == "table" then
        items[#items + 1] = {
            label = "OpenRouter spend",
            value = money(entry.spend_total or 0),
            sub = sub_range,
        }
        items[#items + 1] = {
            label = "BYOK",
            value = money(entry.byok_total or 0),
            sub = "billed to your provider keys",
        }
        if type(entry.requests) == "number" then
            items[#items + 1] = {
                label = "Requests",
                value = format_count(entry.requests),
                sub = sub_range,
            }
        end
    end
    if #items == 0 then
        return nil
    end
    return ui.stats(items)
end

local function openrouter_chart(entry, range_label)
    local gran = entry.granularity == "minute" and "Per-minute"
        or (entry.granularity == "hour" and "Hourly" or "Daily")
    local suffix = entry.source == "activity" and " (completed UTC days)" or ""
    return ui.node("chart", {
        kind = "area",
        size = "lg",
        unit = "$",
        labels = entry.labels,
        series = {
            { label = "OpenRouter spend", token = "info", values = entry.spend },
            { label = "BYOK", token = "warning", values = entry.byok },
        },
        summary = gran .. " OpenRouter spend against BYOK · " .. tostring(entry.range or range_label) .. suffix,
    })
end

local function openrouter_models_chart(entry, range_label)
    local models = type(entry.models) == "table" and entry.models or nil
    if not models or #models == 0 then
        return nil
    end

    local total_spend = 0
    local total_reqs = 0
    for _, m in ipairs(models) do
        if type(m) == "table" then
            total_spend = total_spend + (tonumber(m.spend) or 0) + (tonumber(m.byok) or 0)
            total_reqs = total_reqs + (tonumber(m.requests) or 0)
        end
    end
    if total_spend <= 0 and total_reqs <= 0 then
        return nil
    end

    local use_spend = total_spend > 0
    local total = use_spend and total_spend or total_reqs
    local max_slices = 6
    local series = {}
    local other_val = 0
    local other_reqs = 0
    local other_count = 0

    for i, m in ipairs(models) do
        if type(m) == "table" then
            local val = use_spend and ((tonumber(m.spend) or 0) + (tonumber(m.byok) or 0)) or (tonumber(m.requests) or 0)
            local reqs = tonumber(m.requests) or 0
            if val > 0 then
                if #series < max_slices then
                    local share = total > 0 and (val / total * 100) or 0
                    local val_str = use_spend and string.format("$%.4f", val) or (format_count(val) .. " req")
                    series[#series + 1] = {
                        label = short_model_name(m.model),
                        value = use_spend and (math.floor(val * 10000 + 0.5) / 10000) or val,
                        title = string.format(
                            "%s · %s (%.1f%%) · %s req",
                            tostring(m.model),
                            val_str,
                            share,
                            format_count(reqs)
                        ),
                    }
                else
                    other_val = other_val + val
                    other_reqs = other_reqs + reqs
                    other_count = other_count + 1
                end
            end
        end
    end

    if other_val > 0 then
        local share = total > 0 and (other_val / total * 100) or 0
        local val_str = use_spend and string.format("$%.4f", other_val) or (format_count(other_val) .. " req")
        series[#series + 1] = {
            label = "Other (" .. tostring(other_count) .. ")",
            value = use_spend and (math.floor(other_val * 10000 + 0.5) / 10000) or other_val,
            token = "muted",
            title = string.format(
                "%d other models · %s (%.1f%%) · %s req",
                other_count,
                val_str,
                share,
                format_count(other_reqs)
            ),
        }
    end

    if #series == 0 then
        return nil
    end

    return ui.node("chart", {
        kind = "donut",
        size = "md",
        unit = use_spend and "$" or "req",
        total = use_spend and money(total_spend) or format_count(total_reqs),
        caption = use_spend and "by model" or "req / model",
        series = series,
        summary = "Usage by model · " .. tostring(entry.range or range_label),
    })
end

local function render_openrouter_card(entry, refreshing, now_ms, range_id, select_open)
    local range_label = VALID_OR_RANGES[range_id] or "Last 1M"
    local meta = provider_meta(entry, refreshing, now_ms, nil)
    local range_select = ui.node("select", {
        key = "end",
        variant = "field",
        size = "sm",
        value = range_id,
        open = select_open,
        options = OR_RANGE_OPTIONS,
    })
    local body = { range_select }

    if type(entry) ~= "table" then
        body[#body + 1] = ui.text({ ui.span(refreshing and "Fetching OpenRouter usage…" or "No OpenRouter data yet. Press r to refresh.", "muted") })
        return ui.card({ ui.span("OpenRouter", "strong") }, body, {
            key = "openrouter",
            icon = "provider-openrouter",
            meta = meta,
            ["end"] = "main.openrouter.end",
        })
    end

    if entry.error then
        body[#body + 1] = ui.text({ ui.span(tostring(entry.error), "error") })
        if entry.has_key == false then
            body[#body + 1] = ui.text({ ui.span("Run “Set OpenRouter management key” from the palette, then press r.", "muted") })
        end
    end

    local stats_node = openrouter_tiles(entry, range_label)
    if stats_node then
        body[#body + 1] = stats_node
    end

    local has_activity = (tonumber(entry.requests) or 0) > 0
        or (tonumber(entry.spend_total) or 0) > 0
        or (tonumber(entry.byok_total) or 0) > 0

    if has_activity and type(entry.labels) == "table" and #entry.labels > 0 then
        body[#body + 1] = openrouter_chart(entry, range_label)
    elseif not entry.error then
        body[#body + 1] = ui.text({ ui.span("No OpenRouter activity in " .. tostring(entry.range or range_label) .. ".", "muted") })
    end

    local models_chart = openrouter_models_chart(entry, range_label)
    if models_chart then
        body[#body + 1] = ui.rule("")
        body[#body + 1] = models_chart
    end

    return ui.card({ ui.span("OpenRouter", "strong") }, body, {
        key = "openrouter",
        icon = "provider-openrouter",
        meta = meta,
        ["end"] = "main.openrouter.end",
    })
end

local IN_FLIGHT_MAX_MS = 35000

local function provider_refreshing(snap, key, requested, now_ms)
    if requested then
        return true
    end
    if type(snap) ~= "table" or type(snap.in_flight) ~= "table" then
        return false
    end
    if not snap.in_flight[key] then
        return false
    end
    local started = tonumber(snap.refresh_started_at) or tonumber(snap.updated_at) or 0
    return (now_ms - started) < IN_FLIGHT_MAX_MS
end

local function any_refreshing(snap, requested, now_ms)
    return provider_refreshing(snap, "codex", requested, now_ms)
        or provider_refreshing(snap, "antigravity", requested, now_ms)
        or provider_refreshing(snap, "openrouter", requested, now_ms)
end

local function build_codex_reset_ui(state, snap, now_ms)
    local cr = type(snap) == "table" and type(snap.codex_reset) == "table" and snap.codex_reset or nil
    local pending = state.codex_reset_requested
    if not pending and cr and cr.status == "pending" then
        local started = tonumber(cr.started_at) or 0
        if (now_ms - started) < IN_FLIGHT_MAX_MS then
            pending = true
        end
    end

    local notice = nil
    if not pending and cr and (cr.status == "ok" or cr.status == "error") and type(cr.message) == "string" and cr.message ~= "" then
        local done_at = tonumber(cr.completed_at) or 0
        if done_at > 0 and (now_ms - done_at) < RESET_STATUS_TTL_MS then
            notice = { status = cr.status, message = cr.message }
        end
    end

    return {
        armed = state.codex_reset_armed,
        pending = pending,
        notice = notice,
    }
end

local function render(state)
    local snap = state.snapshot
    local requested = state.refreshing
    local now_ms = epoch_now_ms()
    local reset_ui = build_codex_reset_ui(state, snap, now_ms)
    local or_busy = state.or_loading or provider_refreshing(snap, "openrouter", requested, now_ms)
    return ui.col({
        render_codex_card(snap and snap.codex or nil, provider_refreshing(snap, "codex", requested, now_ms), now_ms, reset_ui),
        render_antigravity_card(
            snap and snap.antigravity or nil,
            provider_refreshing(snap, "antigravity", requested, now_ms),
            now_ms
        ),
        render_openrouter_card(
            snap and snap.openrouter or nil,
            or_busy,
            now_ms,
            state.or_range,
            state.or_select_open
        ),
    })
end

local function trigger_refresh(state)
    local prev_want = tonumber(kv_get(WANT)) or 0
    local next_want = math.max(epoch_now_ms(), prev_want + 1)
    pcall(tern.kv.set, WANT, next_want)
    state.refreshing = true
end

local function trigger_codex_reset(state)
    if not state.codex_reset_armed then
        return
    end
    local codex = type(state.snapshot) == "table" and type(state.snapshot.codex) == "table" and state.snapshot.codex or nil
    if not codex or type(codex.reset_credits) ~= "number" or codex.reset_credits <= 0 then
        state.codex_reset_armed = false
        return
    end
    local prev = kv_get(WANT_CODEX_RESET)
    local prev_id = type(prev) == "table" and (tonumber(prev.id) or 0) or 0
    local next_id = math.max(epoch_now_ms(), prev_id + 1)
    state.codex_reset_armed = false
    state.codex_reset_requested = true
    pcall(tern.kv.set, WANT_CODEX_RESET, {
        id = next_id,
        credential_id = codex.credential_id,
        credit_id = codex.reset_credit_id,
    })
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

local function set_or_range(state, range_id)
    local valid = normalize_or_range(range_id)
    state.or_range = valid
    state.or_select_open = false
    state.or_loading = true
    pcall(tern.kv.set, OR_RANGE_KEY, valid)
    local prev = kv_get(WANT_OR_RANGE)
    local prev_id = type(prev) == "table" and (tonumber(prev.id) or 0) or 0
    local next_id = math.max(epoch_now_ms(), prev_id + 1)
    pcall(tern.kv.set, WANT_OR_RANGE, { id = next_id, range = valid })
end

local usage = {
    font = "sans",
    init = function(cx, _args, saved)
        local initial_range = nil
        if type(saved) == "table" and (saved.or_range or saved.or_period) then
            initial_range = saved.or_range or saved.or_period
        else
            initial_range = kv_get(OR_RANGE_KEY) or kv_get("openrouter_period")
        end
        local snap = load_snapshot()
        local norm_range = normalize_or_range(initial_range)
        local state = {
            snapshot = snap,
            refreshing = false,
            or_loading = false,
            or_select_open = false,
            codex_reset_armed = false,
            codex_reset_requested = false,
            unmounted = false,
            last_render_at = tern.now(),
            or_range = norm_range,
        }
        -- If snapshot was fetched for a different range, trigger a range fetch immediately
        local snap_or = type(snap) == "table" and type(snap.openrouter) == "table" and snap.openrouter or nil
        if snap_or and snap_or.range_id ~= norm_range then
            set_or_range(state, norm_range)
        end
        local function poll()
            if state.unmounted or not pane_running(cx.pane) then
                return
            end
            local now = tern.now()
            local fresh = load_snapshot()
            local updated = fresh and tonumber(fresh.updated_at) or 0
            local known = state.snapshot and tonumber(state.snapshot.updated_at) or 0
            if fresh and updated ~= known then
                state.snapshot = fresh
                state.refreshing = false
                local fresh_or = type(fresh.openrouter) == "table" and fresh.openrouter or nil
                local or_in_flight = type(fresh.in_flight) == "table" and fresh.in_flight.openrouter or false
                if not or_in_flight and (not fresh_or or fresh_or.range_id == state.or_range or fresh_or.status == "error") then
                    state.or_loading = false
                end
                local cr = type(fresh.codex_reset) == "table" and fresh.codex_reset or nil
                if not cr or cr.status ~= "pending" then
                    state.codex_reset_requested = false
                end
                local cx_data = type(fresh.codex) == "table" and fresh.codex or nil
                if not cx_data or type(cx_data.reset_credits) ~= "number" or cx_data.reset_credits <= 0 then
                    state.codex_reset_armed = false
                end
                state.last_render_at = now
                cx:render()
            elseif now - state.last_render_at >= CLOCK_RERENDER_MS then
                state.last_render_at = now
                cx:render()
            end
            tern.timer(POLL_MS, poll)
        end
        tern.timer(POLL_MS, poll)
        return state
    end,
    unmount = function(state, _cx)
        state.unmounted = true
    end,
    view = function(state, _cx)
        local now_ms = epoch_now_ms()
        local busy = state.or_loading or any_refreshing(state.snapshot, state.refreshing, now_ms)
        return {
            main = render(state),
            dock = ui.row({
                ui.button("Refresh", {
                    icon = "repeat",
                    size = "sm",
                    busy = busy,
                    actions = { click = "refresh" },
                }),
                ui.text({
                    ui.span("r", "key"),
                    ui.span(" refresh · ", "muted"),
                    ui.span("q", "key"),
                    ui.span(" close", "muted"),
                }),
            }),
        }
    end,
    key = function(state, key, cx)
        if key.name == "r" and not key.ctrl and not key.meta and not key.alt then
            trigger_refresh(state)
            return true
        end
        if key.name == "escape" and state.or_select_open then
            state.or_select_open = false
            return true
        end
        if key.name == "escape" and state.codex_reset_armed then
            state.codex_reset_armed = false
            return true
        end
        if key.name == "q" or key.name == "escape" then
            cx:exit()
            return true
        end
        return false
    end,
    event = function(state, ev, _cx)
        if ev.ev == "action" then
            if ev.act == "refresh" then
                trigger_refresh(state)
            elseif ev.act == "codex_reset_arm" then
                state.codex_reset_armed = true
            elseif ev.act == "codex_reset_cancel" then
                state.codex_reset_armed = false
            elseif ev.act == "codex_reset_confirm" then
                trigger_codex_reset(state)
            end
        elseif ev.ev == "toggle" and ev.open ~= nil then
            state.or_select_open = ev.open == true
        elseif ev.ev == "change" and type(ev.value) == "string" and VALID_OR_RANGES[ev.value] then
            set_or_range(state, ev.value)
        end
    end,
    save = function(state)
        return { or_range = state.or_range }
    end,
    title = function(_state)
        return "Usage"
    end,
}

tern.block.define("usage", usage)
