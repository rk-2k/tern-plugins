tern.command({
    id = "open",
    title = "Open git graph in new tab",
    icon = "git",
    group = "Git",
    run = function(cx)
        local focused = cx.session:focused()
        if focused == nil then
            cx:toast("info", "Open a terminal in a Git repository first")
            return
        end

        cx.git:open(focused, { how = "tab" }):next(function(_pane, err, cx)
            if err then
                tern.log.warn("Git graph open failed:", err)
                if cx == nil then
                    return
                end

                local message = err:lower()
                if message:find("not a git repository", 1, true)
                    or message:find("could not find repository", 1, true)
                    or message:find("no git repository", 1, true)
                then
                    cx:toast("info", "Git graph unavailable here")
                else
                    cx:toast("error", "Could not open the git graph", err)
                end
            end
        end)
    end,
})
