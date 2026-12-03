local store = require("parley.store")

local M = {}

local is_windows = vim.fn.has("win32") == 1

-- buf -> { name = buffer name when answered, info = answer or false }
local cache = {}

local function real(path)
    local resolved = vim.uv.fs_realpath(path)
    return resolved and vim.fs.normalize(resolved) or nil
end

--- The real path of `name`; for a file that does not exist yet, its folder's real path and the file name.
local function real_file(name)
    local path = real(name)
    if path then
        return path
    end
    local folder = real(vim.fs.dirname(name))
    return folder and vim.fs.joinpath(folder, vim.fs.basename(name)) or nil
end

local function fold(s)
    return is_windows and s:lower() or s
end

local function resolve(buf)
    if vim.bo[buf].buftype ~= "" then
        return nil
    end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then
        return nil
    end
    local path = real_file(vim.fs.normalize(vim.fn.fnamemodify(name, ":p")))
    if not path or vim.fn.isdirectory(path) == 1 then
        return nil
    end
    local info = store.locate(vim.fs.dirname(path))
    if not info then
        return nil
    end
    local prefix = info.toplevel:gsub("/$", "") .. "/"
    if fold(path:sub(1, #prefix)) ~= fold(prefix) then
        return nil
    end
    info.path = path:sub(#prefix + 1)
    info.side = "new"
    return info
end

--- A code buffer's place in a repo.
---@class parley.Pane: parley.Repo
---@field path string relative to `toplevel`, forward slashes
---@field side "new"|"old"

---@return parley.Pane|nil
function M.of(buf)
    if buf == 0 then
        buf = vim.api.nvim_get_current_buf()
    end
    if not vim.api.nvim_buf_is_valid(buf) then
        return nil
    end
    local name = vim.api.nvim_buf_get_name(buf)
    local hit = cache[buf]
    if not hit or hit.name ~= name then
        hit = { name = name, info = resolve(buf) or false }
        cache[buf] = hit
    end
    return hit.info or nil
end

function M.forget(buf)
    if buf == 0 then
        buf = vim.api.nvim_get_current_buf()
    end
    cache[buf] = nil
end

--- Forgets every buffer's answer.
function M.forget_all()
    cache = {}
end

return M
