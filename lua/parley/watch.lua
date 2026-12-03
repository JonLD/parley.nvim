-- Watches the git folder of each checkout that has attached buffers, so a change of HEAD (a checkout, a rebase)
-- moves those buffers to the threads of the branch they are on now, and each thread folder in use, so a thread file
-- changed outside Neovim is taken into its live thread as it happens.
local Util = require("parley.util")

local M = {}

local DEBOUNCE_MS = 100

-- gitdir -> { handle = uv fs_event, timer = uv timer|nil, bufs = { [buf] = true } }
local watched = {}
-- buf -> the gitdir it is tracked under
local tracked = {}
-- thread folder -> { handle = uv fs_event, timer = uv timer|nil, names = { [file name] = true }, all = boolean }:
-- the thread files changed since the folder was last synced, or `all` when an event did not name its file
local folders = {}
local did_subscribe = false

--- The git folders and thread folders that could not be watched and have not been watched since, for :checkhealth.
---@type { path: string, err: string }[]
M.failures = {}

local function failed(path)
    for _, failure in ipairs(M.failures) do
        if failure.path == path then
            return true
        end
    end
    return false
end

--- Runs `fn` on the main loop once `entry` has had no event for `DEBOUNCE_MS`.
local function debounce(entry, fn)
    entry.timer = entry.timer or assert(vim.uv.new_timer())
    entry.timer:stop()
    entry.timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(fn))
end

local function close(entry)
    entry.handle:stop()
    entry.handle:close()
    if entry.timer then
        entry.timer:stop()
        entry.timer:close()
    end
end

--- An fs_event on folder `path` that calls `on_event(err, filename)`. When it cannot be started, that is reported
--- once, as `could not watch <path> <what>`, and kept in `M.failures` until `path` is watched.
---@return uv.uv_fs_event_t|nil
local function open(path, what, on_event)
    local handle, err = vim.uv.new_fs_event()
    local ok = false
    if handle then
        ok, err = handle:start(path, {}, on_event)
        if not ok then
            handle:close()
        end
    end
    if ok then
        M.failures = vim.tbl_filter(function(failure)
            return failure.path ~= path
        end, M.failures)
        return handle
    end
    if not failed(path) then
        err = tostring(err or "unknown error")
        table.insert(M.failures, { path = path, err = err })
        Util.warn(("could not watch %s %s: %s"):format(path, what, err))
    end
    return nil
end

-- Git replaces HEAD by renaming a new file over it, so the folder is watched rather than the file.
local function start(gitdir)
    local entry = { bufs = {} }
    entry.handle = open(gitdir, "for branch changes", function(e, filename)
        if not e and filename == "HEAD" then
            debounce(entry, function()
                if watched[gitdir] == entry then
                    require("parley.threads").head_changed(gitdir)
                end
            end)
        end
    end)
    if not entry.handle then
        return false
    end
    watched[gitdir] = entry
    return true
end

--- Stops tracking `buf`, and stops watching its git folder when no other buffer uses it.
function M.release(buf)
    local gitdir = tracked[buf]
    tracked[buf] = nil
    local entry = gitdir and watched[gitdir]
    if not entry then
        return
    end
    entry.bufs[buf] = nil
    if next(entry.bufs) == nil then
        close(entry)
        watched[gitdir] = nil
    end
end

--- Watches `gitdir` for as long as `buf` uses it.
function M.track(buf, gitdir)
    if tracked[buf] == gitdir and watched[gitdir] then
        return
    end
    M.release(buf)
    if not watched[gitdir] and not start(gitdir) then
        return
    end
    watched[gitdir].bufs[buf] = true
    tracked[buf] = gitdir
end

--- The git folders being watched, sorted.
---@return string[]
function M.watched()
    local list = vim.tbl_keys(watched)
    table.sort(list)
    return list
end

--- Watches thread folder `dir` while Neovim runs, when it exists. The thread files an event names (a `.tmp` file
--- written beside one is not a thread file) are synced together once the folder has been quiet for `DEBOUNCE_MS`;
--- an event that names no file syncs the whole folder.
function M.folder(dir)
    if folders[dir] or vim.fn.isdirectory(dir) == 0 then
        return
    end
    local entry = { names = {}, all = false }
    entry.handle = open(dir, "for changes to its thread files", function(e, filename)
        if e or not filename then
            entry.all = true
        elseif vim.endswith(filename, ".md") then
            entry.names[filename] = true
        else
            return
        end
        debounce(entry, function()
            if folders[dir] ~= entry then
                return
            end
            local names = not entry.all and entry.names or nil
            entry.names, entry.all = {}, false
            require("parley.threads").sync_dir(dir, names)
        end)
    end)
    if entry.handle then
        folders[dir] = entry
    end
end

--- The thread folders being watched, sorted.
---@return string[]
function M.folders()
    local list = vim.tbl_keys(folders)
    table.sort(list)
    return list
end

function M.stop_all()
    for _, entry in pairs(watched) do
        close(entry)
    end
    for _, entry in pairs(folders) do
        close(entry)
    end
    watched = {}
    tracked = {}
    folders = {}
end

--- Tracks every buffer that threads are placed in, and watches the thread folders in use. Safe to call again.
function M.setup()
    if did_subscribe then
        return
    end
    did_subscribe = true
    require("parley.threads").on_change(function(event, thread, buf)
        if event == "created" and thread then
            M.folder(thread.rt.dir)
        elseif event == "placed" and buf then
            local info = require("parley.pane").of(buf)
            if info then
                M.track(buf, info.gitdir)
                M.folder(info.dir)
            end
        end
    end)
end

return M
