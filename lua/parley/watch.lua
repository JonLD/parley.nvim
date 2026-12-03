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
-- thread folder -> { path = string, handle = uv fs_event, timer = uv timer|nil, names = { [file name] = true },
-- all = boolean }. `path` is the folder itself, or, while the folder does not exist, the nearest folder above it that
-- does. `names` are the thread files changed since the folder was last synced; `all` is set when an event did not
-- name its file.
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

--- The nearest folder above `dir` that exists, or nil.
local function nearest(dir)
    local path = dir
    repeat
        local parent = vim.fs.dirname(path)
        if parent == path then
            return nil
        end
        path = parent
    until vim.fn.isdirectory(path) == 1
    return path
end

local watch_folder

--- Whether an fs_event of `entry`, on a folder named `base`, is about the folder itself rather than a file in it: an
--- error, or a name that is the folder's own (Linux, for a deleted folder) or a path (Windows, which repeats it for as
--- long as the deleted folder is watched). The watch is stopped at once then, so such events cannot keep its timer from firing, and is
--- started again or moved once that timer has fired.
local function about_itself(entry, base, e, filename)
    if e or (filename and (filename == base or filename:find("[/\\]"))) then
        entry.stopped = true
        entry.handle:stop()
        return true
    end
    return false
end

-- Watches thread folder `dir` itself. The thread files an event names (a `.tmp` file written beside one is not a
-- thread file) are synced together once the folder has been quiet for `DEBOUNCE_MS`; an event that names no file
-- syncs the whole folder. A folder found gone then is synced as a whole, which drops its threads, and watched for.
local function start_folder(dir)
    local entry = { path = dir, names = {}, all = false }
    local base = vim.fs.basename(dir)
    entry.handle = open(dir, "for changes to its thread files", function(e, filename)
        if entry.stopped then
            return
        end
        if about_itself(entry, base, e, filename) or not filename then
            entry.all = true
        elseif vim.endswith(filename, ".md") then
            entry.names[filename] = true
        end
        debounce(entry, function()
            if folders[dir] ~= entry then
                return
            end
            local Threads = require("parley.threads")
            local names, all = entry.names, entry.all
            entry.names, entry.all = {}, false
            local exists = vim.fn.isdirectory(dir) == 1
            if not exists then
                Threads.sync_dir(dir, nil)
            end
            if not exists or entry.stopped then
                watch_folder(dir, entry)
            elseif all then
                Threads.sync_dir(dir, nil)
            elseif next(names) then
                Threads.sync_dir(dir, names)
            end
        end)
    end)
    if entry.handle then
        folders[dir] = entry
    end
end

-- Watches `path`, the nearest folder above thread folder `dir` that exists, so `dir` is tried again on any change
-- there. Only `path` is watched: libuv cannot watch a folder's subfolders on every platform.
local function start_above(dir, path)
    local entry = { path = path }
    local base = vim.fs.basename(path)
    entry.handle = open(path, ("for the thread folder %s to be made"):format(dir), function(e, filename)
        if entry.stopped then
            return
        end
        about_itself(entry, base, e, filename)
        debounce(entry, function()
            if folders[dir] == entry then
                watch_folder(dir, entry)
            end
        end)
    end)
    if entry.handle then
        folders[dir] = entry
    end
end

--- Watches thread folder `dir`, or the nearest folder above it while it does not exist, replacing `current`, the
--- watch it had. A folder that has just come to exist is synced as a whole: threads may have been written into it
--- before its watch started.
watch_folder = function(dir, current)
    if vim.fn.isdirectory(dir) == 0 then
        local path = nearest(dir)
        if current and current.path == path and not current.stopped then
            return
        end
        if current then
            close(current)
            folders[dir] = nil
        end
        if path then
            start_above(dir, path)
        end
        return
    end
    if current then
        close(current)
        folders[dir] = nil
    end
    start_folder(dir)
    if current and folders[dir] then
        require("parley.threads").sync_dir(dir, nil)
    end
end

--- Watches thread folder `dir` while Neovim runs. While it does not exist, the nearest folder above it is watched
--- instead, and `dir` is watched once it is made; a watched folder that is deleted is watched for in the same way.
function M.folder(dir)
    if not folders[dir] then
        watch_folder(dir)
    end
end

--- The thread folders being watched themselves, sorted; not those only watched for.
---@return string[]
function M.folders()
    local list = {}
    for dir, entry in pairs(folders) do
        if entry.path == dir then
            table.insert(list, dir)
        end
    end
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
