tern.chrome.tab_title(function(tab)
    if tab.name and tab.name ~= "" then
        return tab.name
    end
    if not tab.cwd or tab.cwd == "" then
        return nil
    end

    local path = tab.cwd:gsub("[/\\]+$", "")
    return path:match("[^/\\]+$") or tab.cwd
end)
