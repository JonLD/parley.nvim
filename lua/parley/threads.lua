local carry = require("parley.carry")
local config = require("parley.config")
local pane = require("parley.pane")
local store = require("parley.store")

local M = {}

local ns = vim.api.nvim_create_namespace("parley_pos")

-- dir -> { threads = { [id] = parley.Thread }, problems = boolean }
local folders = {}
-- buf -> { [id] = { thread = parley.Thread, first = extmark id|nil, last = extmark id } }
local attached = {}
-- dir .. "/" .. id -> { timer = uv timer, thread = parley.Thread }
local pending = {}
-- files whose read problem was reported in this Neovim
local reported = {}
local listeners = {}

local function bufnr(buf)
    return (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
end

local function emit(event, thread, buf)
    for _, fn in ipairs(listeners) do
        local ok, err = pcall(fn, event, thread, buf)
        if not ok then
            vim.notify(("parley: a change listener failed: %s"):format(err), vim.log.levels.ERROR)
        end
    end
end

local function buf_text(buf)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    if #lines == 1 and lines[1] == "" then
        return ""
    end
    return table.concat(lines, "\n") .. "\n"
end

local function load(dir)
    local folder = folders[dir]
    if folder then
        return folder
    end
    local list, problems = store.load(dir)
    folder = { threads = {}, problems = #problems > 0 }
    for _, thread in ipairs(list) do
        folder.threads[thread.id] = thread
    end
    for _, problem in ipairs(problems) do
        if not reported[problem.file] then
            reported[problem.file] = true
            vim.notify(
                ("parley: could not read thread file %s: %s"):format(problem.file, problem.err),
                vim.log.levels.WARN
            )
        end
    end
    folders[dir] = folder
    return folder
end

--- The live thread with `id` in the loaded folder `dir`, or nil.
---@return parley.Thread|nil
function M.get(dir, id)
    local folder = folders[dir]
    return folder and folder.threads[id] or nil
end

--- The live thread `thread` names (it may be a copy, as one that came over RPC).
local function live(thread)
    return thread and thread.rt and M.get(thread.rt.dir, thread.id) or nil
end

local function key(thread)
    return thread.rt.dir .. "/" .. thread.id
end

local function cancel(thread)
    local entry = pending[key(thread)]
    if entry then
        entry.timer:stop()
        entry.timer:close()
        pending[key(thread)] = nil
    end
end

--- Lines `first..last` of the text the thread is based on, or nil when that text is missing.
local function quote(thread)
    local text = store.get_snapshot(thread.rt.dir, thread.base.snapshot)
    if not text then
        return nil
    end
    return vim.list_slice(vim.split(text, "\n", { plain = true }), thread.first, thread.last)
end

local function save(thread)
    cancel(thread)
    store.save(thread.rt.dir, thread, quote(thread))
end

local function save_later(thread)
    local k = key(thread)
    local entry = pending[k]
    if not entry then
        entry = { timer = assert(vim.uv.new_timer()) }
        pending[k] = entry
    end
    entry.thread = thread
    entry.timer:stop()
    entry.timer:start(
        config.options.save_delay_ms,
        0,
        vim.schedule_wrap(function()
            if pending[k] ~= entry then
                return
            end
            local ok, err = pcall(save, entry.thread)
            if not ok then
                vim.notify(("parley: %s"):format(err), vim.log.levels.ERROR)
            end
        end)
    )
end

local function clamp(buf, line)
    return math.min(math.max(line, 1), math.max(1, vim.api.nvim_buf_line_count(buf)))
end

local function clear_marks(buf, marks)
    if marks.first then
        vim.api.nvim_buf_del_extmark(buf, ns, marks.first)
    end
    vim.api.nvim_buf_del_extmark(buf, ns, marks.last)
end

local function set_marks(buf, thread, first, last)
    local marks = attached[buf][thread.id]
    if marks then
        clear_marks(buf, marks)
    end
    first, last = clamp(buf, first), clamp(buf, last)
    marks = { thread = thread, last = vim.api.nvim_buf_set_extmark(buf, ns, last - 1, 0, {}) }
    if first < last then
        marks.first = vim.api.nvim_buf_set_extmark(buf, ns, first - 1, 0, {})
    end
    attached[buf][thread.id] = marks
end

--- Puts `thread` where its lines are now in `buf`, from its snapshot and `text`.
local function place(buf, thread, text)
    local snapshot = store.get_snapshot(thread.rt.dir, thread.base.snapshot)
    local first, last, outdated
    if snapshot then
        local carried = carry.carry(snapshot, text, thread.first, thread.last)
        first, last = carried.first, carried.last
        outdated = carried.outdated and "lines removed" or false
    else
        first, last, outdated = thread.first, thread.last, "position unsure"
    end
    set_marks(buf, thread, first, last)
    if outdated and not thread.outdated then
        thread.outdated = outdated
        save(thread)
    end
end

local function valid_attached(buf)
    if attached[buf] and not vim.api.nvim_buf_is_valid(buf) then
        attached[buf] = nil
    end
    return attached[buf]
end

---@return boolean
function M.attach(buf)
    buf = bufnr(buf)
    local info = pane.of(buf)
    if not info then
        return false
    end
    local folder = load(info.dir)
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    attached[buf] = {}
    local text = buf_text(buf)
    local ids = vim.tbl_keys(folder.threads)
    table.sort(ids)
    for _, id in ipairs(ids) do
        local thread = folder.threads[id]
        if thread.path == info.path and thread.side == info.side then
            place(buf, thread, text)
        end
    end
    emit("placed", nil, buf)
    return true
end

function M.detach(buf)
    buf = bufnr(buf)
    if attached[buf] and vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    end
    attached[buf] = nil
end

---@return boolean
function M.is_attached(buf)
    return valid_attached(bufnr(buf)) ~= nil
end

--- Where `thread` is now in `buf`, from its marks.
---@return integer|nil first, integer|nil last
function M.range(buf, thread)
    buf = bufnr(buf)
    local marks = valid_attached(buf) and attached[buf][thread.id]
    if not marks then
        return nil
    end
    local last = vim.api.nvim_buf_get_extmark_by_id(buf, ns, marks.last, {})[1] + 1
    local first = last
    if marks.first then
        first = vim.api.nvim_buf_get_extmark_by_id(buf, ns, marks.first, {})[1] + 1
    end
    return math.min(first, last), math.max(first, last)
end

--- The threads attached to `buf`, ordered by last line, then id.
---@return parley.Thread[]
function M.for_buf(buf)
    buf = bufnr(buf)
    local list, lasts = {}, {}
    for id, marks in pairs(valid_attached(buf) or {}) do
        table.insert(list, marks.thread)
        lasts[id] = vim.api.nvim_buf_get_extmark_by_id(buf, ns, marks.last, {})[1]
    end
    table.sort(list, function(a, b)
        if lasts[a.id] ~= lasts[b.id] then
            return lasts[a.id] < lasts[b.id]
        end
        return a.id < b.id
    end)
    return list
end

--- The threads of `buf` by their last line, and those lines ascending.
---@return table<integer, parley.Thread[]>, integer[]
function M.by_line(buf)
    buf = bufnr(buf)
    local by, lines = {}, {}
    for _, thread in ipairs(M.for_buf(buf)) do
        local _, last = M.range(buf, thread)
        if not by[last] then
            by[last] = {}
            table.insert(lines, last)
        end
        table.insert(by[last], thread)
    end
    return by, lines
end

---@param kind "ai"|"gl"
---@return parley.Thread
function M.create(buf, kind, first, last)
    buf = bufnr(buf)
    if not valid_attached(buf) and not M.attach(buf) then
        error("parley: this buffer is not a file in a git repository")
    end
    local info = assert(pane.of(buf))
    local folder = load(info.dir)
    local thread = {
        id = store.new_id(),
        kind = kind,
        path = info.path,
        side = info.side,
        first = first,
        last = last,
        base = { snapshot = store.put_snapshot(info.dir, buf_text(buf)) },
        resolved = false,
        outdated = false,
        comments = {},
        reply = { "" },
        rt = { dir = info.dir, collapsed = false },
    }
    save(thread)
    folder.threads[thread.id] = thread
    set_marks(buf, thread, first, last)
    emit("created", thread, buf)
    return thread
end

---@param lines string[]|nil
function M.set_reply(thread, lines)
    thread = live(thread)
    if not thread then
        return
    end
    thread.reply = lines
    save_later(thread)
    emit("updated", thread)
end

function M.set_resolved(thread, resolved)
    thread = live(thread)
    if not thread then
        return
    end
    thread.resolved = resolved
    thread.rt.collapsed = resolved
    save(thread)
    emit("updated", thread)
end

function M.delete(thread)
    thread = live(thread)
    if not thread then
        return
    end
    cancel(thread)
    store.remove(thread.rt.dir, thread.id)
    folders[thread.rt.dir].threads[thread.id] = nil
    for buf, marks in pairs(attached) do
        local mine = marks[thread.id]
        if mine and mine.thread == thread then
            if vim.api.nvim_buf_is_valid(buf) then
                clear_marks(buf, mine)
            end
            marks[thread.id] = nil
        end
    end
    emit("deleted", thread)
end

--- Snapshots are collected only when every thread file of the folder could be read, now and when it was loaded,
--- so a snapshot that only an unreadable file names is kept.
local function collect(dir)
    local folder = folders[dir]
    if not folder or folder.problems then
        return
    end
    local on_disk, problems = store.load(dir)
    if #problems > 0 then
        return
    end
    local keep = vim.tbl_values(folder.threads)
    vim.list_extend(keep, on_disk)
    store.gc_snapshots(dir, keep)
end

--- Call after `buf` was written: every attached thread is carried to the written text and saved against it.
function M.rebase(buf)
    buf = bufnr(buf)
    if not valid_attached(buf) then
        return
    end
    local info = pane.of(buf)
    if not info then
        return
    end
    local text = buf_text(buf)
    local sha = store.put_snapshot(info.dir, text)
    for _, thread in ipairs(M.for_buf(buf)) do
        local snapshot = store.get_snapshot(thread.rt.dir, thread.base.snapshot)
        local first, last, outdated
        if snapshot then
            local carried = carry.carry(snapshot, text, thread.first, thread.last)
            first, last = carried.first, carried.last
            outdated = carried.outdated and "lines removed" or false
        else
            first, last = M.range(buf, thread)
            outdated = "position unsure"
        end
        thread.first, thread.last = first, last
        thread.base = { snapshot = sha }
        thread.outdated = thread.outdated or outdated
        save(thread)
        set_marks(buf, thread, first, last)
    end
    collect(info.dir)
    emit("placed", nil, buf)
end

--- Writes every delayed save now.
function M.flush()
    for _, entry in pairs(pending) do
        save(entry.thread)
    end
end

--- Forgets loaded folders and panes, then attaches every attached buffer again.
function M.reload()
    M.flush()
    folders = {}
    pane.forget_all()
    local bufs = vim.tbl_keys(attached)
    table.sort(bufs)
    attached = {}
    for _, buf in ipairs(bufs) do
        if vim.api.nvim_buf_is_valid(buf) and not M.attach(buf) then
            vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
        end
    end
end

---@param fn fun(event: "placed"|"created"|"updated"|"deleted", thread: parley.Thread|nil, buf: integer|nil)
function M.on_change(fn)
    table.insert(listeners, fn)
end

return M
