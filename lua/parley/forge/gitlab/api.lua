-- Adapted from atlas.nvim's lua/atlas/providers/gitlab/client.lua and lua/atlas/core/utils.lua, under the MIT licence
-- in ../ATLAS-LICENSE.
local Http = require("parley.forge.http")

local M = {}

local PER_PAGE = 100

--- `s` percent-encoded for a url, every character but letters, digits and `-_.~` escaped, so `/` is `%2F`.
---@param s string
---@return string
function M.encode(s)
    return (s:gsub("[^%w%-_.~]", function(char)
        return ("%%%02X"):format(char:byte())
    end))
end

--- Sends `method` to `https://<host>/api/v4<path>` with the token in the `PRIVATE-TOKEN` header and `body`, when
--- given, as JSON. `cb` gets the decoded answer (nil for an empty one), or nil, the error, its HTTP status and whether
--- the request certainly never reached the forge (`parley.HttpResult.unsent`), on the main loop. Notifies nothing.
---@param conn parley.Conn
---@param method parley.HttpMethod
---@param path string
---@param body table|nil
---@param cb fun(json: any|nil, err: string|nil, status: integer|nil, unsent: boolean|nil)
function M.request(conn, method, path, body, cb)
    Http.request({
        method = method,
        url = ("https://%s/api/v4%s"):format(conn.host, path),
        headers = { ["PRIVATE-TOKEN"] = conn.token },
        body = body,
    }, function(res)
        if res.err then
            return cb(nil, res.err, res.status, res.unsent)
        end
        cb(res.json)
    end)
end

--- `request` with GET and no body.
---@param conn parley.Conn
---@param path string
---@param cb fun(json: any|nil, err: string|nil, status: integer|nil, unsent: boolean|nil)
function M.get(conn, path, cb)
    M.request(conn, "GET", path, nil, cb)
end

--- `get` for a list: asks for its pages of 100 in turn until one has fewer, and gives every item of them, or nil, the
--- error and its HTTP status when a page fails.
---@param conn parley.Conn
---@param path string
---@param cb fun(list: table[]|nil, err: string|nil, status: integer|nil)
function M.pages(conn, path, cb)
    local items = {}
    local joiner = path:find("?", 1, true) and "&" or "?"

    local function page(n)
        M.get(conn, ("%s%sper_page=%d&page=%d"):format(path, joiner, PER_PAGE, n), function(list, err, status)
            if err then
                return cb(nil, err, status)
            elseif type(list) ~= "table" then
                return cb(nil, "the answer was not a list")
            end
            vim.list_extend(items, list)
            if #list < PER_PAGE then
                return cb(items)
            end
            page(n + 1)
        end)
    end

    page(1)
end

return M
