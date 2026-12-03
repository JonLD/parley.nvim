-- Watches the git folder of each checkout that has attached buffers, so a change of HEAD (a checkout, a rebase)
-- moves those buffers to the threads of the branch they are on now.
local Util = require("parley.util")

local M = {}

local DEBOUNCE_MS = 100

-- gitdir -> { handle = uv fs_event, timer = uv timer|nil, bufs = { [buf] = true } }
local watched = {}
-- buf -> the gitdir it is tracked under
local tracked = {}
local did_subscribe = false

--- The git folders that could not be watched and have not been watched since, for :checkhealth.
---@type { gitdir: string, err: string }[]
M.failures = {}

local function failed(gitdir)
    for _, failure in ipairs(M.failures) do
        if failure.gitdir == gitdir then
            return true
        end
    end
    return false
end

local function changed(gitdir)
    local entry = watched[gitdir]
    if not entry then
        return
    end
    entry.timer = entry.timer or assert(vim.uv.new_timer())
    entry.timer:stop()
    entry.timer:start(
        DEBOUNCE_MS,
        0,
        vim.schedule_wrap(function()
            if watched[gitdir] == entry then
                require("parley.threads").head_changed(gitdir)
            end
        end)
    )
end

local function close(entry)
    entry.handle:stop()
    entry.handle:close()
    if entry.timer then
        entry.timer:stop()
        entry.timer:close()
    end
end

-- Git replaces HEAD by renaming a new file over it, so the folder is watched rather than the file.
local function start(gitdir)
    local handle, err = vim.uv.new_fs_event()
    local ok = false
    if handle then
        ok, err = handle:start(gitdir, {}, function(e, filename)
            if not e and filename == "HEAD" then
                changed(gitdir)
            end
        end)
        if not ok then
            handle:close()
        end
    end
    if ok then
        watched[gitdir] = { handle = handle, bufs = {} }
        M.failures = vim.tbl_filter(function(failure)
            return failure.gitdir ~= gitdir
        end, M.failures)
        return true
    end
    if not failed(gitdir) then
        err = tostring(err or "unknown error")
        table.insert(M.failures, { gitdir = gitdir, err = err })
        Util.warn(("could not watch %s for branch changes: %s"):format(gitdir, err))
    end
    return false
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

function M.stop_all()
    for _, entry in pairs(watched) do
        close(entry)
    end
    watched = {}
    tracked = {}
end

--- Tracks every buffer that threads are placed in. Safe to call again.
function M.setup()
    if did_subscribe then
        return
    end
    did_subscribe = true
    require("parley.threads").on_change(function(event, _, buf)
        if event ~= "placed" or not buf then
            return
        end
        local info = require("parley.pane").of(buf)
        if info then
            M.track(buf, info.gitdir)
        end
    end)
end

return M
