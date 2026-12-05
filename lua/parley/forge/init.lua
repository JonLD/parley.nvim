local Config = require("parley.config")

local M = {}

---@class parley.Conn: parley.Remote
---@field token string

---@class parley.ForgeRequest a merge request or pull request
---@field number integer
---@field title string
---@field url string its web page
---@field state "open"|"merged"|"closed"
---@field refs? table the forge's own commit ids for it

---@class parley.ForgeThread: the fields of one inline discussion, for Format.new
---@field id string the thread id to use when the discussion has no file yet
---@field path string
---@field side "new"|"old"
---@field first integer
---@field last integer
---@field base parley.Base
---@field resolved boolean
---@field comments parley.Comment[] authors already "You" for the user
---@field forge parley.ForgeRef

--- What a provider module returns. `threads` gives every inline discussion or nil: never a part of them. Every `cb`
--- runs on the main loop, and gives the HTTP status with an error that has one.
---@class parley.Forge
---@field name string its key in `M.forges` and in thread files
---@field title string the forge's name for messages
---@field noun string what the forge calls a request to merge a branch
---@field ref fun(number: integer): string how the forge writes a request's number
---@field serves fun(host: string): boolean whether a host is this forge's without being told
---@field env_token fun(host: string): string|nil a token for the host from the environment
---@field user fun(conn: parley.Conn, cb: fun(username: string|nil, err: string|nil, status: integer|nil))
---@field open_requests fun(conn: parley.Conn, branch: string, cb: parley.ForgeRequestsCb)
---@field request fun(conn: parley.Conn, number: integer, cb: parley.ForgeRequestCb)
---@field threads fun(conn: parley.Conn, request: parley.ForgeRequest, me: string, cb: parley.ForgeThreadsCb)

---@alias parley.ForgeRequestsCb fun(list: parley.ForgeRequest[]|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeRequestCb fun(request: parley.ForgeRequest|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeThreadsCb fun(list: parley.ForgeThread[]|nil, err: string|nil, status: integer|nil)

--- Each forge's name and the module that provides it, required when first asked for.
---@type table<string, string>
M.forges = {
    gitlab = "parley.forge.gitlab",
}

--- The forge registered as `name`, or nil.
---@param name string
---@return parley.Forge|nil
function M.get(name)
    local module = M.forges[name]
    return module and require(module) or nil
end

--- The forge of `host`: the one `forge.hosts` names for it, else the first, by name, that serves it.
---@param host string
---@return parley.Forge|nil
function M.of(host)
    host = host:lower()
    for named, name in pairs(Config.forge.hosts) do
        if named:lower() == host then
            return M.get(name)
        end
    end
    local names = vim.tbl_keys(M.forges)
    table.sort(names)
    for _, name in ipairs(names) do
        local forge = M.get(name)
        if forge and forge.serves(host) then
            return forge
        end
    end
end

return M
