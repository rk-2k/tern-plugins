--!strict

tern.command({
    id = "guard",
    title = "Prevent accidental window close",
    group = "Editing",
    run = function(cx)
        local focused = cx.session:focused()
        local pane = focused and cx.session:pane(focused)
        if pane and (pane.kind == "terminal" or pane.kind == "agent" or pane.kind == "plugin") then
            cx:run(pane.pane, "\23")
        end
    end,
})
