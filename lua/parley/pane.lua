local Store = require("parley.store")

local M = {}

local is_windows = vim.fn.has("win32") == 1

-- buf -> { name = buffer name when answered, info = answer or false, key = what diffview said of it, if anything }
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

-- Diffview's panes of a two-way diff: "a" on the left holds the old side, "b" on the right the new one.
local SIDES = { a = "old", b = "new" }

---@class parley.DiffviewFile
---@field buf integer
---@field side "old"|"new"
---@field path string relative to `toplevel`
---@field toplevel string
---@field commit? string the full commit id the pane shows, nil for the index or the working tree

-- Whether a layout whose files are `files` shows a two-way diff, in both panes or in "b" alone. A merge layout's panes
-- (ours, the result, theirs, the base) are not sides of one diff. Each pane is its file's `symbol`, as
-- `diffview_entry` reads its side.
local function two_way(files)
    if type(files) ~= "table" or #files == 0 then
        return false
    end
    for _, file in ipairs(files) do
        if type(file) ~= "table" or not SIDES[file.symbol] then
            return false
        end
    end
    return true
end

-- The commit a diffview file shows, or nil for the index, the working tree, or a file or a diffview whose revisions
-- are not what is read here.
---@return string|nil
local function diffview_commit(file)
    local Rev = package.loaded["diffview.vcs.rev"]
    local commit_type = type(Rev) == "table" and type(Rev.RevType) == "table" and Rev.RevType.COMMIT
    local rev = type(file.rev) == "table" and file.rev
    return commit_type and rev and rev.type == commit_type and rev.commit or nil
end

---@return parley.DiffviewFile|nil
local function diffview_entry(file)
    local ok, entry = pcall(function()
        return {
            buf = file.bufnr,
            side = SIDES[file.symbol],
            path = file.path,
            toplevel = file.adapter.ctx.toplevel,
            commit = diffview_commit(file),
        }
    end)
    if ok and type(entry.buf) == "number" and entry.side and type(entry.path) == "string" then
        if type(entry.commit) ~= "string" then
            entry.commit = nil
        end
        return type(entry.toplevel) == "string" and entry or nil
    end
    return nil
end

-- The files of the current entry of every two-way diffview view, when diffview is loaded. It is never loaded from
-- here, and a view or file whose internals differ from what is read here is left out.
---@return parley.DiffviewFile[]
local function diffview_files()
    local lib = package.loaded["diffview.lib"]
    local out = {}
    if type(lib) ~= "table" or type(lib.views) ~= "table" then
        return out
    end
    for _, view in ipairs(lib.views) do
        local ok, files = pcall(function()
            local layout = view.cur_entry and view.cur_entry.layout
            local all = layout and layout:files()
            return two_way(all) and all or {}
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

---@return parley.DiffviewFile|nil
local function diffview_file(buf)
    for _, file in ipairs(diffview_files()) do
        if file.buf == buf then
            return file
        end
    end
    return nil
end

-- What diffview says of a buffer that is not a file buffer, as one string: "" when it does not show it.
local function diffview_key(file)
    return file and table.concat({ file.side, file.path, file.toplevel, file.commit or "" }, "\n") or ""
end

-- A buffer diffview made for a revision: the side is the pane diffview put it in.
local function resolve_diffview(file)
    local info = file and Store.locate(file.toplevel)
    if not info then
        return nil
    end
    info.path = vim.fs.normalize(file.path)
    info.side = file.side
    info.commit = file.commit
    return info
end

--- Whether `buf` is a file buffer: a normal buffer ('buftype' empty) that is not one diffview made for a revision.
--- Diffview names a revision's buffer before it sets its 'buftype', and the original diffview (sindrets) leaves the
--- index's buffer normal.
---@param buf integer
---@return boolean
function M.is_file(buf)
    return vim.bo[buf].buftype == "" and not vim.startswith(vim.api.nvim_buf_get_name(buf), "diffview://")
end

---@return parley.Pane|nil info, string|nil key what diffview said of a buffer that is not a file buffer
local function resolve(buf)
    if not M.is_file(buf) then
        local file = diffview_file(buf)
        return resolve_diffview(file), diffview_key(file)
    end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then
        return nil
    end
    local path = real_file(vim.fs.normalize(vim.fn.fnamemodify(name, ":p")))
    if not path or vim.fn.isdirectory(path) == 1 then
        return nil
    end
    local info = Store.locate(vim.fs.dirname(path))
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
---@field commit? string the full commit id a diffview pane shows; nil for a file buffer, the index or any pane
---    diffview gives no commit for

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
        local info, key = resolve(buf)
        hit = { name = name, info = info or false, key = key }
        cache[buf] = hit
    end
    return hit.info or nil
end

--- Answers again for `buf` when it is not a file buffer and diffview says something else of it than when it was last
--- answered: that it shows it, or in another pane, path, checkout or commit. A file buffer's answer never depends on
--- diffview.
---@return boolean changed
function M.recheck(buf)
    if not vim.api.nvim_buf_is_valid(buf) or M.is_file(buf) then
        return false
    end
    local hit = cache[buf]
    if hit and hit.name == vim.api.nvim_buf_get_name(buf) and hit.key == diffview_key(diffview_file(buf)) then
        return false
    end
    cache[buf] = nil
    M.of(buf)
    return true
end

--- Whether file names `a` and `b` name the same file.
---@return boolean
function M.same_file(a, b)
    local function path(name)
        return name ~= "" and real_file(vim.fs.normalize(vim.fn.fnamemodify(name, ":p"))) or nil
    end
    local pa, pb = path(a), path(b)
    return pa ~= nil and pb ~= nil and fold(pa) == fold(pb)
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
