local function zed_programs()
    local programs = { "zed" }

    local home = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""
    if home ~= "" then
        programs[#programs + 1] = home .. "/.local/bin/zed"
    end

    -- Windows GUI binary ignores CLI arguments; bin/zed.exe is the CLI.
    local local_app_data = tern.getenv("LOCALAPPDATA") or ""
    if local_app_data ~= "" then
        programs[#programs + 1] = local_app_data .. "/Programs/Zed/bin/zed.exe"
        programs[#programs + 1] = local_app_data .. "/Programs/Zed Editor Preview/bin/zed.exe"
    end

    return programs
end

local function start_zed(cwd)
    local last_error = nil
    for _, program in ipairs(zed_programs()) do
        if program == "zed" or tern.fs.exists(program) then
            local started, err = pcall(tern.process.run, { program, cwd }, { cwd = cwd }, function(result, cbx)
                if result.status ~= 0 and cbx then
                    local detail = result.stderr ~= "" and result.stderr or "exit status " .. result.status
                    cbx:toast("error", "Zed failed to open", detail:gsub("%s+$", ""))
                end
            end)
            if started then
                return true
            end
            last_error = err
        end
    end

    return false, last_error or "zed was not found"
end

local function focused_cwd(cx)
    local id = cx.session:focused()
    if id == nil then
        return nil
    end

    local pane = cx.session:pane(id)
    if pane == nil or pane.cwd == nil or pane.cwd == "" then
        return nil
    end

    return pane.cwd
end

tern.command({
    id = "zed",
    title = "Open folder in Zed",
    icon = "code",
    group = "Editor",
    run = function(cx)
        local cwd = focused_cwd(cx)
        if cwd == nil then
            cx:toast("error", "Open in Zed: no folder in the focused pane")
            return
        end

        local started, err = start_zed(cwd)
        if not started then
            cx:toast("error", "Could not start Zed", tostring(err))
        end
    end,
})

