tern.command({
    id = "toggle",
    title = "Toggle task-manager popup",
    icon = "cpu",
    group = "Tools",
    available = function(cx)
        return cx.session:focused() ~= nil
    end,
    run = function(cx)
        local focused = cx.session:focused()
        local tab = cx.session:tab_of(focused)
        for _, pane in ipairs(cx.session:panes()) do
            if pane.kind == "procs" and pane.floating and pane.tab == tab then
                cx.layout:close(pane.pane)
                return
            end
        end

        cx:command("new_task_manager_block")
        local pane = cx.session:focused()
        if pane == focused then
            cx:toast("error", "Could not open the task manager")
            return
        end

        local floated, err = cx.layout:float(pane)
        if floated then
            cx.layout:focus(pane)
        else
            cx.layout:close(pane)
            cx:toast("error", "Could not float the task manager", err)
        end
    end,
})
