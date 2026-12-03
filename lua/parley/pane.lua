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

local SIDES = { a = "old", b = "new" }

---@class parley.DiffviewFile
---@field buf integer
---@field symbol string "a" for the left pane, "b" for the right one
---@field path string relative to `toplevel`
---@field toplevel string

---@return parley.DiffviewFile|nil
local function diffview_entry(file)
    local ok, entry = pcall(function()
        return { buf = file.bufnr, symbol = file.symbol, path = file.path, toplevel = file.adapter.ctx.toplevel }
    end)
    if
        ok
        and type(entry.buf) == "number"
        and type(entry.symbol) == "string"
        and type(entry.path) == "string"
        and type(entry.toplevel) == "string"
    then
        return entry
    end
    return nil
end

-- The files of the current entry of every diffview view, when diffview is loaded. It is never loaded from here, and
-- a view or file whose internals differ from what is read here is left out.
---@return parley.DiffviewFile[]
local function diffview_files()
    local lib = package.loaded["diffview.lib"]
    local out = {}
    if not lib or type(lib.views) ~= "table" then
        return out
    end
    for _, view in ipairs(lib.views) do
        local ok, files = pcall(function()
            return view.cur_entry and view.cur_entry.layout:files() or {}
        end)
        for _, file in ipairs(ok and type(files) == "table" and files or {}) do
            local entry = diffview_entry(file)
            if entry then
                table.insert(out, entry)
            end
        end
    end
    return out
end

-- A buffer diffview made for a revision: the side is the pane diffview put it in.
local function resolve_diffview(buf)
    for _, file in ipairs(diffview_files()) do
        if file.buf == buf then
            local side = SIDES[file.symbol]
            local info = side and store.locate(file.toplevel)
            if not info then
                return nil
            end
            info.path = vim.fs.normalize(file.path)
            info.side = side
            return info
        end
    end
    return nil
end

local function resolve(buf)
    if vim.bo[buf].buftype ~= "" then
        return resolve_diffview(buf)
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

--- The loaded buffers diffview shows in its views, sorted.
---@return integer[]
function M.diffview_bufs()
    local seen, list = {}, {}
    for _, file in ipairs(diffview_files()) do
        local buf = file.buf
        if not seen[buf] and vim.api.nvim_buf_is_loaded(buf) then
            seen[buf] = true
            table.insert(list, buf)
        end
    end
    table.sort(list)
    return list
end

return M
