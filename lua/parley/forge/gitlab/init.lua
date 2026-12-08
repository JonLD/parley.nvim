-- `threads` is adapted from atlas.nvim's lua/atlas/pulls/providers/gitlab/api/comments.lua
-- (`fetch_review_comments`), under the MIT licence in ../ATLAS-LICENSE.
local Api = require("parley.forge.gitlab.api")
local Map = require("parley.forge.gitlab.map")

---@type parley.Forge
local M = {
    title = "GitLab",
    noun = "merge request",
    label = "GL",
    words = { thread = "MR discussion", draft = "MR draft, not posted" },
}

---@param conn parley.Conn
---@return string
local function project(conn)
    return "/projects/" .. Api.encode(conn.repo)
end

---@param number integer
---@return string
function M.ref(number)
    return ("!%d"):format(number)
end

--- True for gitlab.com and any host with "gitlab" in its name.
---@param host string
---@return boolean
function M.serves(host)
    return host:lower():find("gitlab", 1, true) ~= nil
end

--- `$GITLAB_TOKEN`, for the host of `$GITLAB_URL`, or for gitlab.com when that is not set.
---@param host string
---@return string|nil
function M.env_token(host)
    local token = vim.env.GITLAB_TOKEN
    if not token or token == "" then
        return nil
    end
    local url = vim.env.GITLAB_URL
    local env_host = "gitlab.com"
    if url and url ~= "" then
        env_host = url:match("^%a[%w+.-]*://([^/?#]*)") or url:match("^[^/?#]*")
        env_host = env_host:gsub("^.*@", ""):gsub(":%d*$", "")
    end
    return host:lower() == env_host:lower() and token or nil
end

---@param conn parley.Conn
---@param cb fun(username: string|nil, err: string|nil, status: integer|nil)
function M.user(conn, cb)
    Api.get(conn, "/user", function(user, err, status)
        if err then
            return cb(nil, err, status)
        elseif type(user) ~= "table" or type(user.username) ~= "string" then
            return cb(nil, "the answer named no user")
        end
        cb(user.username)
    end)
end

---@param conn parley.Conn
---@param branch string
---@param cb parley.ForgeRequestsCb
function M.open_requests(conn, branch, cb)
    local path = ("%s/merge_requests?state=opened&source_branch=%s&per_page=100"):format(
        project(conn),
        Api.encode(branch)
    )
    Api.get(conn, path, function(list, err, status)
        if err then
            return cb(nil, err, status)
        elseif type(list) ~= "table" then
            return cb(nil, "the answer was not a list")
        end
        cb(vim.tbl_map(Map.request, list))
    end)
end

---@param conn parley.Conn
---@param number integer
---@param cb parley.ForgeRequestCb
function M.request(conn, number, cb)
    Api.get(conn, ("%s/merge_requests/%d"):format(project(conn), number), function(mr, err, status)
        if err then
            return cb(nil, err, status)
        elseif type(mr) ~= "table" then
            return cb(nil, "the answer was not an object")
        end
        cb(Map.request(mr))
    end)
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param me string the user's username
---@param cb parley.ForgeThreadsCb
function M.threads(conn, request, me, cb)
    local path = ("%s/merge_requests/%d/discussions"):format(project(conn), request.number)
    Api.pages(conn, path, function(discussions, err, status)
        if err then
            return cb(nil, err, status)
        end
        local ctx = { forge = M.name, host = conn.host, repo = conn.repo, number = request.number, me = me }
        local threads = {}
        for _, discussion in ipairs(discussions) do
            local thread = type(discussion) == "table" and Map.thread(discussion, ctx) or nil
            if thread then
                table.insert(threads, thread)
            end
        end
        cb(threads)
    end)
end

return M
