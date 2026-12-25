local COLORS = {
    { token = "accent", label = "Accent", row = "warm", h = 190, s = 75, l = 55 },
    { token = "ok", label = "Green", row = "warm", h = 150, s = 65, l = 45 },
    { token = "warn", label = "Amber", row = "warm", h = 38, s = 90, l = 55 },
    { token = "bad", label = "Red", row = "warm", h = 358, s = 85, l = 60 },
    { token = "ansi4", label = "Blue", row = "cool", h = 220, s = 85, l = 60 },
    { token = "live", label = "Purple", row = "cool", h = 266, s = 80, l = 65 },
    { token = "ansi6", label = "Cyan", row = "cool", h = 195, s = 85, l = 55 },
    { token = "ansi5", label = "Magenta", row = "cool", h = 295, s = 75, l = 60 },
}

local BY_TOKEN = {}
for _, color in COLORS do
    BY_TOKEN[color.token] = color
end

local DEFAULTS = { h = 200, s = 80, l = 55 }

local function clamp_int(value, min, max, fallback)
    if type(value) ~= "number" then
        return fallback
    end
    return math.clamp(math.floor(value + 0.5), min, max)
end

local function hsl_to_hex(h, s, l)
    local sat = s / 100
    local light = l / 100
    local c = (1 - math.abs(2 * light - 1)) * sat
    local x = c * (1 - math.abs((h / 60) % 2 - 1))
    local m = light - c / 2
    local r, g, b
    if h < 60 then
        r, g, b = c, x, 0
    elseif h < 120 then
        r, g, b = x, c, 0
    elseif h < 180 then
        r, g, b = 0, c, x
    elseif h < 240 then
        r, g, b = 0, x, c
    elseif h < 300 then
        r, g, b = x, 0, c
    else
        r, g, b = c, 0, x
    end
    local function byte(v)
        return math.floor((v + m) * 255 + 0.5)
    end
    return string.format("#%02x%02x%02x", byte(r), byte(g), byte(b))
end

local mode = "accent"
local custom = { h = DEFAULTS.h, s = DEFAULTS.s, l = DEFAULTS.l }

local read_ok, stored_mode = pcall(tern.kv.get, "color")
if read_ok and type(stored_mode) == "string" and (BY_TOKEN[stored_mode] or stored_mode == "custom") then
    mode = stored_mode
end

local custom_ok, stored_custom = pcall(tern.kv.get, "custom")
if custom_ok and type(stored_custom) == "table" then
    custom.h = clamp_int(stored_custom.h, 0, 360, custom.h)
    custom.s = clamp_int(stored_custom.s, 0, 100, custom.s)
    custom.l = clamp_int(stored_custom.l, 0, 100, custom.l)
end
if mode ~= "custom" then
    local preset = BY_TOKEN[mode]
    custom.h, custom.s, custom.l = preset.h, preset.s, preset.l
end

local CSS = [[
:root {
    --pane-focus-color: %s;
}

.tn-pane.on:not(.pip, .glimpse, .web)::after {
    content: "";
    position: absolute;
    inset: var(--tn-card-in, 0px);
    z-index: 20;
    pointer-events: none;
    border: 2px solid var(--pane-focus-color);
    border-radius: 0;
}

.tn-pane.on:not(.web).edge-t.edge-l::after {
    border-top-left-radius: var(--tn-card-r);
}

.tn-pane.on:not(.web).edge-t.edge-r::after {
    border-top-right-radius: var(--tn-card-r);
}

.tn-pane.on:not(.web).foot.edge-r::after {
    border-bottom-right-radius: var(--tn-card-br, var(--tn-card-r));
}

.tn-pane.on:not(.web).foot.edge-l::after {
    border-bottom-left-radius: var(--tn-card-bl, var(--tn-card-r));
}

.tn-pane.web:not(.pip, .glimpse) > .tn-head {
    border-top: 2px solid transparent;
    border-left: 2px solid transparent;
    border-right: 2px solid transparent;
}

.tn-pane.web:not(.pip, .glimpse) > .tn-body {
    border-left: 2px solid transparent;
    border-right: 2px solid transparent;
    border-bottom: 2px solid transparent;
}

.tn-pane.web:not(.pip, .glimpse, .headed) > .tn-body {
    border-top: 2px solid transparent;
}

.tn-pane.web.on:not(.pip, .glimpse) > .tn-head {
    border-top-color: var(--pane-focus-color);
    border-left-color: var(--pane-focus-color);
    border-right-color: var(--pane-focus-color);
}

.tn-pane.web.on:not(.pip, .glimpse) > .tn-body {
    border-left-color: var(--pane-focus-color);
    border-right-color: var(--pane-focus-color);
    border-bottom-color: var(--pane-focus-color);
}

.tn-pane.web.on:not(.pip, .glimpse, .headed) > .tn-body {
    border-top-color: var(--pane-focus-color);
}

#widgetbar .wg[data-widget='pane-focus/color'] .wg-ico {
    color: var(--pane-focus-color);
}
]]

local function custom_hex()
    return hsl_to_hex(custom.h, custom.s, custom.l)
end

local function active_color()
    if mode == "custom" then
        return custom_hex()
    end
    return "var(--" .. BY_TOKEN[mode].token .. ")"
end

local function active_label()
    if mode == "custom" then
        return custom_hex()
    end
    return BY_TOKEN[mode].label
end

local function apply_color()
    tern.css("pane-focus", string.format(CSS, active_color()))
end

local function persist()
    pcall(tern.kv.set, "color", mode)
    pcall(tern.kv.set, "custom", { h = custom.h, s = custom.s, l = custom.l })
end

local function select_preset(token)
    local preset = BY_TOKEN[token]
    if not preset then
        return false
    end
    mode = token
    custom.h, custom.s, custom.l = preset.h, preset.s, preset.l
    persist()
    apply_color()
    return true
end

local function set_custom(row, value)
    local max = if row == "hue" then 360 else 100
    local n = clamp_int(value, 0, max, nil)
    if n == nil then
        return false
    end
    if row == "hue" then
        custom.h = n
    elseif row == "saturation" then
        custom.s = n
    elseif row == "lightness" then
        custom.l = n
    else
        return false
    end
    mode = "custom"
    persist()
    apply_color()
    return true
end

local function card_rows()
    local rows = {}
    for _, row in ipairs({ "warm", "cool" }) do
        local actions = {}
        for _, color in ipairs(COLORS) do
            if color.row == row then
                table.insert(actions, {
                    id = color.token,
                    label = color.label,
                    selected = mode == color.token,
                })
            end
        end
        table.insert(rows, { id = row, tabs = true, actions = actions })
    end
    table.insert(rows, {
        heading = true,
        text = if mode == "custom" then "Custom " .. custom_hex() else "Custom",
    })
    table.insert(rows, {
        id = "hue",
        label = "Hue",
        slider = { value = custom.h, min = 0, max = 360, step = 1, unit = "°" },
    })
    table.insert(rows, {
        id = "saturation",
        label = "Saturation",
        slider = { value = custom.s, min = 0, max = 100, step = 1, unit = "%" },
    })
    table.insert(rows, {
        id = "lightness",
        label = "Lightness",
        slider = { value = custom.l, min = 0, max = 100, step = 1, unit = "%" },
    })
    return rows
end

apply_color()

tern.chrome.widget("color", {
    name = "Focus border color",
    description = "Color of the focused pane's border",
    icon = "palette",
    render = function()
        local label = active_label()
        return {
            text = label,
            title = "Focus border: " .. label .. " · click to change",
            card = card_rows(),
        }
    end,
})

tern.on("widget_action", function(ev)
    if ev.widget ~= "color" then
        return false
    end
    if ev.row == "hue" or ev.row == "saturation" or ev.row == "lightness" then
        if ev.act == "change" and set_custom(ev.row, ev.value) then
            tern.chrome.refresh()
            return true
        end
        return false
    end
    if select_preset(ev.act) then
        tern.chrome.refresh()
        return true
    end
    return false
end)
