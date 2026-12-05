-- Adapted from atlas.nvim's lua/atlas/providers/url.lua, under the MIT licence in ATLAS-LICENSE.
local M = {}

--- Where a checkout's code is hosted.
---@class parley.Remote
---@field host string lower case
---@field project string "group/sub/repo"

---@param value string
---@return string
local function decode(value)
    return (value:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

--- The host and project of a remote URL: `user@host:path`, or an `ssh://`, `http://` or `https://` URL. Errors never
--- hold the URL, which may carry credentials.
---@param url string
---@return parley.Remote|nil, string|nil err
function M.parse(url)
    if url == "" then
        return nil, "the remote has no URL"
    end

    local host, path = url:match("^[^/@:]+@([^/:]+):(.+)$")
    if not host then
        local scheme, authority
        scheme, authority, path = url:match("^([%a][%w+.-]*)://([^/?#]+)([^?#]*)")
        scheme = scheme and scheme:lower()
        if scheme ~= "ssh" and scheme ~= "http" and scheme ~= "https" then
            return nil, "the remote is not an ssh or https URL"
        end
        host = authority:match("@([^@]+)$") or authority
        if scheme == "ssh" then
            host = host:gsub(":%d+$", "")
        end
    end

    local project = decode(path):gsub("^/+", ""):gsub("/+$", ""):gsub("%.git$", "")
    if not project:find("/", 1, true) then
        return nil, "the remote's path names no group or owner"
    end
    return { host = host:lower(), project = project }
end

--- The host and project of the checkout's `origin` remote, or nil and why not. Notifies nothing.
---@param toplevel string
---@return parley.Remote|nil, string|nil err
function M.of(toplevel)
    local ok, proc = pcall(vim.system, { "git", "-C", toplevel, "remote", "get-url", "origin" }, { text = true })
    if not ok then
        return nil, ("could not run git: %s"):format((tostring(proc):gsub("^.-:%d+: ", "")))
    end
    local res = proc:wait()
    -- git remote exits 2 when the remote does not exist.
    if res.code == 2 then
        return nil, "this checkout has no origin remote"
    elseif res.code ~= 0 then
        return nil, ("could not read the origin remote: %s"):format(vim.trim(res.stderr or ""))
    end
    return M.parse(vim.trim(res.stdout or ""))
end

return M
