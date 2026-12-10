local Carry = require("parley.carry")
local Config = require("parley.config")
local Format = require("parley.format")
local Merge = require("parley.merge")
local Pane = require("parley.pane")
local Store = require("parley.store")
local Util = require("parley.util")

local M = {}

local ns = vim.api.nvim_create_namespace("parley_pos")

-- dir -> { threads = { [id] = parley.Thread }, problems = boolean }
local folders = {}
-- buf -> { [id] = { thread = parley.Thread, first = extmark id|nil, last = extmark id } }
local attached = {}
-- dir .. "/" .. id -> { timer = uv timer|nil, thread = parley.Thread, retried = boolean|nil }: a save that is waiting,
-- or that failed and is tried again once after a moment (`retried`), then by the next edit or flush
local pending = {}
-- files whose read problem was reported in this Neovim
local reported = {}
-- dir .. "/" .. id -> true for a thread whose last save failed and was reported
local failed = {}
local listeners = {}
-- Milliseconds before a failed save is tried once more, before it is reported.
local RETRY_MS = 250

local function bufnr(buf)
    return (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
end

local function emit(event, thread, buf)
    for _, fn in ipairs(listeners) do
        local ok, err = pcall(fn, event, thread, buf)
        if not ok then
            Util.error(("a change listener failed: %s"):format(err))
        end
    end
end

--- Reports that thread file `file` cannot be read, once until it can be read again.
local function report(file, err)
    if not reported[file] then
        reported[file] = true
        Util.warn(("could not read thread file %s: %s"):format(file, err))
    end
end

local function load(dir)
    local folder = folders[dir]
    if folder then
        return folder
    end
    local list, problems = Store.load(dir)
    folder = { threads = {}, problems = #problems > 0 }
    for _, thread in ipairs(list) do
        -- A thread whose save failed is newer in memory than in its file.
        local entry = pending[dir .. "/" .. thread.id]
        if entry then
            thread = entry.thread
        else
            thread.rt.saved_outdated = thread.outdated
        end
        folder.threads[thread.id] = thread
    end
    for _, problem in ipairs(problems) do
        report(problem.file, problem.err)
    end
    folders[dir] = folder
    return folder
end

--- The thread folders loaded so far, sorted.
---@return string[]
function M.dirs()
    local list = vim.tbl_keys(folders)
    table.sort(list)
    return list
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

local function stop_timer(entry)
    if entry.timer then
        entry.timer:stop()
        entry.timer:close()
        entry.timer = nil
    end
end

local function cancel(thread)
    local entry = pending[key(thread)]
    if entry then
        stop_timer(entry)
        pending[key(thread)] = nil
    end
end

local function pending_entry(thread)
    local k = key(thread)
    pending[k] = pending[k] or {}
    pending[k].thread = thread
    return pending[k]
end

--- The thread as its file holds it: `outdated` as saved, not as shown.
---@return parley.Thread
local function as_saved(thread)
    local copy = vim.tbl_extend("force", {}, thread)
    copy.outdated = thread.rt.saved_outdated or false
    return copy
end

-- Defined below, with placing.
local place_again

--- Whether a comment that came in to `thread` may mark it unread. A resolved review thread is marked only when it is
--- fetched and parley had it already (`known`), so a new comment from the forge shows; one new to the folder, as on
--- the first fetch of a request, and a local draft, are not.
---@param known boolean
---@return boolean
local function may_be_unread(thread, known)
    if thread.kind ~= "review" or not thread.resolved then
        return true
    end
    return known and Format.is_fetched(thread)
end

--- Makes the live thread what merging it with its file gave, `disk` being the file's text it was merged with, and
--- marks what came in. A thread that came in moved is placed again, and one that came in resolved or reopened is
--- folded or unfolded to match.
---@param result parley.MergeResult
local function take_in(thread, result, disk)
    local merged = result.thread
    local moved = false
    for _, k in ipairs(Format.POSITION) do
        moved = moved or not vim.deep_equal(thread[k], merged[k])
    end
    local resolved = thread.resolved
    for k in pairs(thread) do
        if k ~= "rt" and merged[k] == nil then
            thread[k] = nil
        end
    end
    for k, v in pairs(merged) do
        thread[k] = v
    end
    thread.outdated = merged.outdated or false
    thread.rt.saved_outdated = thread.outdated
    thread.rt.disk = disk
    if thread.resolved ~= resolved then
        thread.rt.collapsed = thread.resolved
    end
    if moved then
        place_again(thread)
    end
    if result.answered then
        thread.rt.with_agent = nil
        if may_be_unread(thread, true) then
            thread.rt.unread = true
        end
    end
    if result.kept_mine then
        Util.warn("Claude changed the draft you are typing in; your text was kept")
    end
    emit("merged", thread)
end

--- Takes in what changed in the thread's file since Neovim last read or wrote it, so that writing keeps it: `theirs`,
--- `text` and `err` are what `Store.read` gave for the file now. False when the file was changed into something that
--- cannot be read, which is reported once: it must not be written.
---@return boolean
local function merge_file(thread, theirs, text, err)
    local disk = thread.rt.disk
    if not disk or text == disk or (not text and not err) then
        return true
    end
    if not theirs then
        local file = vim.fs.joinpath(thread.rt.dir, thread.id .. ".md")
        Util.error_once(("could not save %s: the file was changed and cannot be read: %s"):format(file, err))
        return false
    end
    take_in(thread, Merge.merge(assert(Format.parse(disk)), as_saved(thread), theirs), text)
    return true
end

--- Writes the thread's file, merged first with any change made to it since, and keeps the text written as
--- `rt.disk`. Every write of a thread file goes through here. Nil and no error when the file was changed into
--- something that cannot be read: it is left as it is, and that was reported.
---@return string|nil text, string|nil err
local function write(thread)
    local dir = thread.rt.dir
    local text, err = Store.update(dir, thread.id, function(theirs, now, read_err)
        if not merge_file(thread, theirs, now, read_err) then
            return nil
        end
        return as_saved(thread), Store.quote(dir, thread)
    end)
    if text then
        thread.rt.disk = text
    end
    return text, err
end

--- Writes the thread's file. A write that fails stays pending. Unless `now`, it is first tried once more after
--- `RETRY_MS`, since another program holding the file open only blocks it for an instant; a failure is reported once
--- until a write works again.
---@param now? boolean report a failure at once, as when flushing
---@return boolean saved
local function save(thread, now)
    local k = key(thread)
    local ok, err = write(thread)
    if ok then
        cancel(thread)
        failed[k] = nil
        return true
    end
    local entry = pending_entry(thread)
    stop_timer(entry)
    if err and not now and not entry.retried then
        entry.retried = true
        entry.timer = assert(vim.uv.new_timer())
        entry.timer:start(
            RETRY_MS,
            0,
            vim.schedule_wrap(function()
                if pending[k] == entry then
                    save(entry.thread)
                end
            end)
        )
        return false
    end
    if err and not failed[k] then
        failed[k] = true
        Util.error(err)
    end
    return false
end

local function save_later(thread)
    local k = key(thread)
    local entry = pending_entry(thread)
    entry.timer = entry.timer or assert(vim.uv.new_timer())
    entry.timer:stop()
    entry.timer:start(
        Config.save_delay_ms,
        0,
        vim.schedule_wrap(function()
            if pending[k] == entry then
                save(entry.thread)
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

---@param outdated string|false what carrying the thread to `buf`'s text found
local function set_marks(buf, thread, first, last, outdated)
    local marks = attached[buf][thread.id]
    if marks then
        clear_marks(buf, marks)
    end
    first, last = clamp(buf, first), clamp(buf, last)
    marks = {
        thread = thread,
        outdated = outdated,
        last = vim.api.nvim_buf_set_extmark(buf, ns, last - 1, 0, {}),
    }
    if first < last then
        marks.first = vim.api.nvim_buf_set_extmark(buf, ns, first - 1, 0, {})
    end
    attached[buf][thread.id] = marks
end

--- Puts `thread` where its lines are now in `buf`, from its base and `text`. The text may be unsaved, the file of
--- another branch for a moment during a checkout, or a revision diffview shows, so what carrying finds is only shown,
--- and only in `buf`; `rebase` saves it. A missing snapshot is saved, as it does not depend on the text. A thread whose
--- commit is missing is not placed. A thread that is not an AI thread shows when a line of its range was rewritten.
local function place(buf, thread, text)
    local placed =
        Carry.place(thread.base, Store.base_text(thread.rt.dir, thread.base), text, thread.first, thread.last)
    if not placed.shown then
        return
    end
    local outdated = Carry.outdated(thread.kind, placed)
    set_marks(buf, thread, placed.first, placed.last, outdated)
    -- Saved after the marks are set, as the save may take in a move from the file, which places the thread again.
    if outdated == Carry.UNSURE and not thread.rt.saved_outdated then
        thread.rt.saved_outdated = outdated
        save(thread)
    end
    thread.outdated = thread.rt.saved_outdated or false
end

--- The attached buffers that show the files of `dir`, `path` and `side`, ascending.
---@return integer[]
local function bufs_of(dir, path, side)
    local list = {}
    for buf in pairs(attached) do
        local info = vim.api.nvim_buf_is_valid(buf) and Pane.of(buf)
        if info and info.dir == dir and info.path == path and info.side == side then
            table.insert(list, buf)
        end
    end
    table.sort(list)
    return list
end

local function unplace(thread)
    for buf, marks in pairs(attached) do
        local mine = marks[thread.id]
        if mine and mine.thread == thread then
            if vim.api.nvim_buf_is_valid(buf) then
                clear_marks(buf, mine)
            end
            marks[thread.id] = nil
        end
    end
end

--- Puts `thread` in every attached buffer of its path and side, and takes it out of every other.
place_again = function(thread)
    unplace(thread)
    for _, buf in ipairs(bufs_of(thread.rt.dir, thread.path, thread.side)) do
        place(buf, thread, Carry.text_of(buf))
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
    local info = Pane.of(buf)
    if not info then
        return false
    end
    local folder = load(info.dir)
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    attached[buf] = {}
    local text = Carry.text_of(buf)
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

--- Whether `thread` is outdated as `buf` shows it: as saved, or else as carrying it to `buf`'s text found.
---@return string|false
function M.outdated(buf, thread)
    buf = bufnr(buf)
    local marks = valid_attached(buf) and attached[buf][thread.id]
    return thread.rt.saved_outdated or (marks and marks.outdated) or false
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

--- Starts a thread and writes its file. When the file cannot be written, that is reported and there is no thread.
---@param kind "ai"|"review"
---@param fields? { forge?: parley.ForgeRef } more of the thread's fields
---@return parley.Thread|nil
function M.create(buf, kind, first, last, fields)
    fields = fields or {}
    buf = bufnr(buf)
    if not valid_attached(buf) and not M.attach(buf) then
        error("parley: this buffer is not a file in a git repository")
    end
    local info = assert(Pane.of(buf))
    local folder = load(info.dir)
    local base ---@type parley.Base
    if info.side == "old" and info.commit then
        base = { commit = info.commit, path = info.path }
    else
        local snapshot, err = Store.put_snapshot(info.dir, Carry.text_of(buf))
        if not snapshot then
            Util.error(err)
            return nil
        end
        base = { snapshot = snapshot }
    end
    local thread = Format.new({
        id = Store.new_id(),
        kind = kind,
        path = info.path,
        side = info.side,
        first = first,
        last = last,
        base = base,
        forge = fields.forge,
        reply = { "" },
    })
    thread.rt = { dir = info.dir, collapsed = false, saved_outdated = false }
    local err = select(2, write(thread))
    if err then
        Util.error(err)
        return nil
    end
    folder.threads[thread.id] = thread
    set_marks(buf, thread, first, last, false)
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

--- Turns the thread's unsent reply, less its trailing blank lines, into a comment of "You", and saves at once. False,
--- and nothing changed, when there is no reply or it is blank.
---@return boolean
function M.send_reply(thread)
    thread = live(thread)
    local lines = thread and vim.deepcopy(thread.reply or {}) or {}
    while #lines > 0 and not lines[#lines]:find("%S") do
        table.remove(lines)
    end
    if not thread or #lines == 0 then
        return false
    end
    table.insert(thread.comments, Format.comment("You", lines))
    thread.reply = nil
    save(thread)
    emit("sent", thread)
    return true
end

--- Sets the live thread's fields `names` to `values`, the value of `names[i]` at `values[i]` (nil clears the field),
--- writes its file at once and tells the listeners `event`. False and why when the file cannot be written: every
--- named field is then put back.
---@param names string[]
---@param values any[]
---@param event "updated"|"sent"
---@return boolean, string|nil err
local function rewrite(thread, names, values, event)
    thread = live(thread)
    if not thread then
        return false, "the thread is gone"
    end
    local before = {}
    for i, name in ipairs(names) do
        before[i] = thread[name]
        thread[name] = values[i]
    end
    local text, err = write(thread)
    if not text then
        for i, name in ipairs(names) do
            thread[name] = before[i]
        end
        return false, err or ("%s.md was changed and cannot be read"):format(key(thread))
    end
    cancel(thread)
    failed[key(thread)] = nil
    emit(event, thread)
    return true
end

--- Writes `posting` as the thread's mark of a post started, or removes the mark when it is nil, saving at once; with
--- `stamp`, the thread is stamped with that forge in the same write. `stamp` overwrites the thread's `forge`, so it is
--- given only for a thread that has none. False and why when the file cannot be written: the thread is then left as
--- it was.
---@param posting parley.Posting|nil
---@param stamp? parley.ForgeRef
---@return boolean, string|nil err
function M.set_posting(thread, posting, stamp)
    if stamp then
        return rewrite(thread, { "posting", "forge" }, { posting, stamp }, "updated")
    end
    return rewrite(thread, { "posting" }, { posting }, "updated")
end

--- Sets the pending comment the thread's reply is an edit of, or, when `editing` is nil, makes the reply an edit of
--- none, saving at once. False and why when the file cannot be written: the thread is then left as it was.
---@param editing parley.Editing|nil
---@return boolean, string|nil err
function M.set_editing(thread, editing)
    thread = live(thread)
    local ok, err = rewrite(thread, { "editing" }, { editing }, "updated")
    if ok and not editing then
        thread.rt.taken_back = nil
    end
    return ok, err
end

--- Makes the thread a draft not yet posted, as one whose review thread the forge no longer holds: its forge ref becomes
--- `stamp` (the forge, host and repo only) and its reply an edit of none, saving at once. Its outdated word goes when
--- it is `gone`, the word a fetch marks a thread whose review thread is gone with, as that says nothing of its lines.
--- False and why when the file cannot be written: the thread is then left as it was.
---@param stamp parley.ForgeRef
---@param gone? string
---@return boolean, string|nil err
function M.make_draft(thread, stamp, gone)
    thread = live(thread)
    if not thread then
        return false, "the thread is gone"
    end
    local saved = thread.rt.saved_outdated
    local names, values = { "forge", "editing" }, { stamp }
    if gone and saved == gone then
        names[3], values[3] = "outdated", false
        thread.rt.saved_outdated = false
    end
    local ok, err = rewrite(thread, names, values, "updated")
    if ok then
        thread.rt.taken_back = nil
    else
        thread.rt.saved_outdated = saved
    end
    return ok, err
end

--- The index in `thread`'s comments of its pending comment with forge id `id`, or nil.
---@param id integer|string
---@return integer|nil
local function pending_index(thread, id)
    for i, comment in ipairs(thread.comments) do
        if comment.pending == true and comment.forge_id == id then
            return i
        end
    end
end

--- Takes `comment`, a pending comment of the thread's, found by its forge id, back into the thread's reply to be
--- edited: the reply becomes its text, an edit of it, and it leaves the comments until the edit is posted or discarded,
--- saving at once. The comment taken back is kept in memory, so a discard puts it back. False and why when the thread
--- holds no such comment or the file cannot be written: the thread is then left as it was.
---@param comment parley.Comment
---@return boolean, string|nil err
function M.take_back(thread, comment)
    thread = live(thread)
    if not thread then
        return false, "the thread is gone"
    end
    local index = pending_index(thread, comment.forge_id)
    if not index then
        return false, ("the thread holds no pending comment with forge id %s"):format(comment.forge_id)
    end
    local taken = thread.comments[index]
    local comments = vim.list_extend({}, thread.comments)
    table.remove(comments, index)
    local values = { comments, vim.deepcopy(taken.lines), { comment_id = taken.forge_id } }
    local ok, err = rewrite(thread, { "comments", "reply", "editing" }, values, "sent")
    if ok then
        thread.rt.taken_back = { comment = taken, index = index }
    end
    return ok, err
end

--- Discards the thread's unsent reply, its mark of a post, its changed-by-Claude mark, as no draft is left to read, and
--- the edit the reply was, saving at once. The pending comment the reply was an edit of goes back where it was among
--- the comments when it was taken back in this Neovim; else `missing` is true, and only a fetch brings it back. False
--- and why when the file cannot be written: the thread is then left as it was.
---@return boolean, string|nil err, boolean|nil missing
function M.discard_reply(thread)
    thread = live(thread)
    if not thread then
        return false, "the thread is gone"
    end
    local names = { "reply", "posting", "changed_by_claude", "editing" }
    local values = {}
    local back, editing = thread.rt.taken_back, thread.editing
    local missing = editing ~= nil and not pending_index(thread, editing.comment_id)
    if missing and back and back.comment.forge_id == editing.comment_id then
        local comments = vim.list_extend({}, thread.comments)
        table.insert(comments, math.min(back.index, #comments + 1), back.comment)
        names[5], values[5] = "comments", comments
        missing = false
    end
    local ok, err = rewrite(thread, names, values, "sent")
    if not ok then
        return false, err
    end
    thread.rt.taken_back = nil
    return true, nil, missing or nil
end

--- Takes the pending comment with forge id `id` out of the thread, as one deleted on its forge, saving at once. True
--- when the thread holds no such comment. False and why when the file cannot be written: the thread is then left as
--- it was.
---@param id integer|string
---@return boolean, string|nil err
function M.remove_pending(thread, id)
    thread = live(thread)
    if not thread then
        return false, "the thread is gone"
    end
    local back = thread.rt.taken_back
    if back and back.comment.forge_id == id then
        thread.rt.taken_back = nil
    end
    local index = pending_index(thread, id)
    if not index then
        return true
    end
    local comments = vim.list_extend({}, thread.comments)
    table.remove(comments, index)
    return rewrite(thread, { "comments" }, { comments }, "sent")
end

--- Marks the thread's post as running in this Neovim (`rt.post_running`), or no longer running.
---@param running boolean
function M.set_post_running(thread, running)
    thread = live(thread)
    if not thread or (thread.rt.post_running or false) == running then
        return
    end
    thread.rt.post_running = running or nil
    emit("updated", thread)
end

--- The thread's post, started with the mark `posting`, is done: `comment` holds what was posted, as it is, pending or
--- not, and `ref`, when given, is merged into its forge ref. A pending `comment` takes the place of a pending comment
--- with its forge id, as the edit of one does, else it is added. The reply, the mark and the edit the reply was go only
--- while the thread still holds that mark: a reply discarded during the post, and any typed or marked since, are left
--- alone. Saved at once.
---@param comment parley.Comment
---@param posting parley.Posting
---@param ref? table
function M.posted(thread, comment, posting, ref)
    thread = live(thread)
    if not thread then
        return
    end
    local replaced = false
    if comment.pending and comment.forge_id ~= nil then
        for i, held in ipairs(thread.comments) do
            if not replaced and held.pending and held.forge_id == comment.forge_id then
                thread.comments[i], replaced = comment, true
            end
        end
    end
    if not replaced then
        table.insert(thread.comments, comment)
    end
    if vim.deep_equal(thread.posting, posting) then
        thread.reply = nil
        thread.posting = nil
        thread.editing = nil
        thread.rt.taken_back = nil
    end
    if ref then
        thread.forge = vim.tbl_extend("force", thread.forge or {}, ref)
    end
    save(thread, true)
    emit("sent", thread)
end

--- Marks the thread as with Claude, or no longer with it.
---@param with_agent boolean
function M.set_with_agent(thread, with_agent)
    thread = live(thread)
    if not thread or (thread.rt.with_agent or false) == with_agent then
        return
    end
    thread.rt.with_agent = with_agent or nil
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

--- Forgets a thread whose file is gone: its save, its marks and the thread itself.
local function drop(thread)
    cancel(thread)
    failed[key(thread)] = nil
    folders[thread.rt.dir].threads[thread.id] = nil
    unplace(thread)
    emit("deleted", thread)
end

--- Deletes the thread and its file. When the file cannot be deleted, that is reported and the thread stays.
---@return boolean deleted
function M.delete(thread)
    thread = live(thread)
    if not thread then
        return false
    end
    local ok, err = Store.remove(thread.rt.dir, thread.id)
    if not ok then
        Util.error(err)
        return false
    end
    drop(thread)
    return true
end

--- Snapshots are collected only when every thread file of the folder could be read, now and when it was loaded,
--- so a snapshot that only an unreadable file names is kept.
local function collect(dir)
    local folder = folders[dir]
    if not folder or folder.problems then
        return
    end
    local on_disk, problems = Store.load(dir)
    if #problems > 0 then
        return
    end
    local keep = vim.tbl_values(folder.threads)
    vim.list_extend(keep, on_disk)
    Store.gc_snapshots(dir, keep)
end

--- Call after `buf` was written: every attached thread is carried to the written text and saved against a snapshot
--- of it, whatever its base was, with how carrying it found it outdated; a fetched thread whose lines were rewritten
--- is saved as `Carry.CHANGED`. Only a file buffer is rebased: the text of any other, such as a revision diffview
--- shows, is not the file's.
function M.rebase(buf)
    buf = bufnr(buf)
    if not valid_attached(buf) or not Pane.is_file(buf) then
        return
    end
    local info = Pane.of(buf)
    if not info then
        return
    end
    local text = Carry.text_of(buf)
    -- dir -> the written text's snapshot there, or false when it could not be stored
    local shas = {}
    for _, thread in ipairs(M.for_buf(buf)) do
        local dir = thread.rt.dir
        if shas[dir] == nil then
            local sha, err = Store.put_snapshot(dir, text)
            if not sha then
                Util.error_once(err)
            end
            shas[dir] = sha or false
        end
        if shas[dir] then
            local placed = Carry.place(thread.base, Store.base_text(dir, thread.base), text, thread.first, thread.last)
            local first, last = placed.first, placed.last
            if placed.outdated == Carry.UNSURE then
                first, last = M.range(buf, thread)
            end
            -- A fetched thread's lines are the reviewer's, so that they were rewritten outlasts the new base.
            local saved = placed.outdated
            if Format.is_fetched(thread) then
                saved = Carry.outdated(thread.kind, placed, thread.rt.saved_outdated)
            end
            thread.first, thread.last = first, last
            thread.base = { snapshot = shas[dir] }
            thread.rt.saved_outdated = thread.rt.saved_outdated or saved
            thread.outdated = thread.rt.saved_outdated
            save(thread)
            set_marks(buf, thread, first, last, placed.outdated)
        end
    end
    collect(info.dir)
    emit("placed", nil, buf)
end

--- Writes every delayed save now, and tries again those that failed.
function M.flush()
    local entries = vim.tbl_values(pending)
    for _, entry in ipairs(entries) do
        save(entry.thread, true)
    end
end

--- Forgets loaded folders, panes and checkouts, then attaches every attached buffer again. The live threads are new
--- tables afterwards, which listeners hear of as "reloaded". A file that cannot be read is reported again only when
--- `opts.report` is set, as for a reload the user asked for.
---@param opts? { report?: boolean }
function M.reload(opts)
    M.flush()
    if opts and opts.report then
        reported = {}
    end
    folders = {}
    Store.forget()
    Pane.forget_all()
    local bufs = vim.tbl_keys(attached)
    table.sort(bufs)
    attached = {}
    for _, buf in ipairs(bufs) do
        if vim.api.nvim_buf_is_valid(buf) and not M.attach(buf) then
            vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
        end
    end
    emit("reloaded")
end

--- Brings the live thread with `id` in line with its file in the loaded folder `dir`. A new file is loaded and placed
--- in every attached buffer of its path and side, unread when anyone but "You" wrote in it and it is not a resolved
--- review thread. A changed file is merged with the live thread and taken in, never written back here. A file that is
--- gone takes its thread with it. A file that cannot be read is reported once, and its live thread kept. A file whose
--- text is the one Neovim last read or wrote, as when the event is for Neovim's own save, changes nothing.
function M.sync_file(dir, id)
    local folder = folders[dir]
    if not folder then
        return
    end
    local thread = folder.threads[id]
    local theirs, text, err = Store.read(dir, id)
    if thread and text ~= nil and text == thread.rt.disk then
        return
    end
    if not text and not err then
        if thread then
            drop(thread)
        end
        return
    end
    local file = vim.fs.joinpath(dir, id .. ".md")
    if not theirs then
        report(file, err)
        return
    end
    reported[file] = nil
    if thread then
        local base = thread.rt.disk and assert(Format.parse(thread.rt.disk)) or as_saved(thread)
        take_in(thread, Merge.merge(base, as_saved(thread), theirs), text)
        return
    end
    theirs.rt.saved_outdated = theirs.outdated
    for _, comment in ipairs(theirs.comments) do
        if comment.author ~= Format.OWN_AUTHORS.you and may_be_unread(theirs, false) then
            theirs.rt.unread = true
        end
    end
    folder.threads[id] = theirs
    for _, buf in ipairs(bufs_of(dir, theirs.path, theirs.side)) do
        place(buf, theirs, Carry.text_of(buf))
    end
    emit("created", theirs)
end

--- `sync_file` for each thread file named in `names`, a set of file names in `dir`, or, when `names` is nil, for
--- every thread file in `dir` and every live thread of it.
---@param names? table<string, true>
function M.sync_dir(dir, names)
    local folder = folders[dir]
    if not folder then
        return
    end
    local ids = {}
    local function add(name)
        if vim.endswith(name, ".md") then
            ids[name:sub(1, -4)] = true
        end
    end
    if names then
        for name in pairs(names) do
            add(name)
        end
    else
        for id in pairs(folder.threads) do
            ids[id] = true
        end
        if vim.fn.isdirectory(dir) == 1 then
            for name, kind in vim.fs.dir(dir) do
                if kind == "file" then
                    add(name)
                end
            end
        end
    end
    local list = vim.tbl_keys(ids)
    table.sort(list)
    for _, id in ipairs(list) do
        M.sync_file(dir, id)
    end
end

--- Places each live thread of the loaded folder `dir` that is not placed in an attached buffer of its path and side,
--- as one whose commit was missing when it was placed, and may be there now.
function M.place_unplaced(dir)
    local folder = folders[dir]
    if not folder then
        return
    end
    local ids = vim.tbl_keys(folder.threads)
    table.sort(ids)
    local placed = {} ---@type table<integer, true>
    for _, id in ipairs(ids) do
        local thread = folder.threads[id]
        for _, buf in ipairs(bufs_of(dir, thread.path, thread.side)) do
            local marks = attached[buf][id]
            if not (marks and marks.thread == thread) then
                place(buf, thread, Carry.text_of(buf))
                if attached[buf][id] then
                    placed[buf] = true
                end
            end
        end
    end
    local bufs = vim.tbl_keys(placed)
    table.sort(bufs)
    for _, buf in ipairs(bufs) do
        emit("placed", nil, buf)
    end
end

--- The cursor has been in `thread`: what Claude wrote or changed in it is no longer new. A cleared changed-by-Claude
--- mark is saved at once.
function M.seen(thread)
    thread = live(thread)
    if not thread or not (thread.rt.unread or thread.changed_by_claude) then
        return
    end
    thread.rt.unread = nil
    if thread.changed_by_claude then
        thread.changed_by_claude = nil
        save(thread)
    end
    emit("updated", thread)
end

--- What Claude wrote in `thread` has been read: it is no longer unread. Unlike `seen`, a draft Claude changed stays
--- marked.
---@return boolean changed whether `thread` was unread
function M.read(thread)
    thread = live(thread)
    if not thread or not thread.rt.unread then
        return false
    end
    thread.rt.unread = nil
    emit("updated", thread)
    return true
end

--- The live threads of folder `dir`, read first when it has not been, by id.
---@return parley.Thread[]
function M.all(dir)
    local list = vim.tbl_values(load(dir).threads)
    table.sort(list, function(a, b)
        return a.id < b.id
    end)
    return list
end

--- Call after the HEAD of the checkout with git folder `gitdir` changed. Each attached buffer of that checkout whose
--- thread folder changed with it is read again from disk when it has no unsaved changes (as `:checktime` does, so
--- 'autoread' applies), then attached to the threads of its new folder. Other buffers are left as they are.
function M.head_changed(gitdir)
    local bufs = vim.tbl_keys(attached)
    table.sort(bufs)
    for _, buf in ipairs(bufs) do
        local old = valid_attached(buf) and Pane.of(buf)
        if old and old.gitdir == gitdir then
            Pane.forget(buf)
            local new = Pane.of(buf)
            if not new or new.dir ~= old.dir then
                if not vim.bo[buf].modified then
                    vim.cmd.checktime(buf)
                end
                if not M.attach(buf) then
                    M.detach(buf)
                end
            end
        end
    end
end

---@alias parley.ThreadEvent "placed"|"created"|"updated"|"merged"|"sent"|"deleted"|"reloaded"

--- Calls `fn` after each change; "merged" is a live thread that took in a change made to its file, and "sent" one
--- whose reply or comments changed in Neovim: its reply made a comment or discarded, a pending comment taken back into
--- it or removed. "created" and "deleted" are also heard for a thread file made or removed outside Neovim.
---@param fn fun(event: parley.ThreadEvent, thread: parley.Thread|nil, buf: integer|nil)
function M.on_change(fn)
    table.insert(listeners, fn)
end

return M
