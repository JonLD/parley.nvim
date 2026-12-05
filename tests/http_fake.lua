-- A stand-in for `Http.request`, for tests of the code that calls it. It answers from the routes given to `install`,
-- on the main loop, and lists each request in `Fake.requests`.
local Http = require("parley.forge.http")

local Fake = {}

---@type fun(req: parley.HttpRequest, cb: fun(res: parley.HttpResult))|nil
local real

--- Each request asked, in order, headers and body included.
---@type parley.HttpRequest[]
Fake.requests = {}

--- Replaces `Http.request`. `routes` maps `"<METHOD> <url>"`, the url exactly as asked, to the result to give,
--- such as `{ status = 200, json = ... }` or `{ status = 500, err = "..." }`; any other request answers 404.
---@param routes table<string, parley.HttpResult>
function Fake.install(routes)
    real = real or Http.request
    Fake.requests = {}
    Http.request = function(req, cb)
        table.insert(Fake.requests, vim.deepcopy(req))
        local res = routes[("%s %s"):format(req.method, req.url)] or { status = 404, err = "HTTP 404" }
        res = vim.deepcopy(res)
        vim.schedule(function()
            cb(res)
        end)
    end
end

--- Puts the real `Http.request` back.
function Fake.uninstall()
    if real then
        Http.request = real
        real = nil
    end
    Fake.requests = {}
end

return Fake
