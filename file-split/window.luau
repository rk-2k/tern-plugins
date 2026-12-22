tern.route.open(function(req, _cx)
    if req.origin == "files" and req.how == "glimpse" then
        return { path = req.path, how = "default" }
    end
    return nil
end)
