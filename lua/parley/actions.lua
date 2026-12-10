local Agent = require("parley.agent")
local Carry = require("parley.carry")
local CodeWin = require("parley.view.code_win")
local Forge = require("parley.forge")
local Format = require("parley.format")
local Pane = require("parley.pane")
local ThreadBuf = require("parley.view.thread_buf")
local Threads = require("parley.threads")
local Util = require("parley.util")
local View = require("parley.view")

local M = {}

local api = vim.api
local fn = vim.fn

local KINDS = { ai = true, review = true }

-- The code window the cursor is in or over, its buffer, and the thread the cursor is in, if it is in one.
---@return integer win, integer buf, parley.Thread|nil inside
local function where()
    local win = api.nvim_get_current_win()
    local code_win = CodeWin.of_float(win)
    if code_win then
        return code_win.win, api.nvim_win_get_buf(code_win.win), ThreadBuf.thread_of(api.nvim_win_get_buf(win))
    end
    return win, api.nvim_win_get_buf(win), nil
end

-- Attaches `buf` if it is not yet, and warns when it cannot hold threads.
local function attached(buf)
    if Threads.is_attached(buf) or Threads.attach(buf) then
        return true
    end
    Util.warn("this buffer is not a file in a git repository")
    return false
end

local function anchor(buf, thread)
    local _, last = Threads.range(buf, thread)
    return last
end

-- The thread the cursor is in, or the last one under the cursor line, with its code window and buffer. Warns
-- when there is none.
---@return parley.Thread|nil thread, integer win, integer buf, boolean inside
local function under_cursor()
    local win, buf, inside = where()
    if inside then
        return inside, win, buf, true
    end
    if not attached(buf) then
        return nil, win, buf, false
    end
    local group = Threads.by_line(buf)[api.nvim_win_get_cursor(win)[1]] or {}
    local thread = group[#group]
    if not thread then
        Util.warn("no thread on this line")
    end
    return thread, win, buf, false
end

local function has_text(thread)
    if #thread.comments > 0 then
        return true
    end
    for _, line in ipairs(thread.reply or {}) do
        if line:match("%S") then
            return true
        end
    end
    return false
end

local function open_and_type(thread)
    thread.rt.collapsed = false
    View.refresh(true)
    if not View.enter(thread, "bottom") then
        Util.warn("the thread could not be shown here to type in")
    elseif thread.posting then
        local what = Format.post_state(thread) == "running" and "is being posted" or "may have been posted"
        Util.warn(("this draft %s: it cannot change"):format(what))
    else
        vim.cmd("startinsert!")
    end
end

--- Starts a thread of `kind` ("ai" by default) and puts the cursor in its reply, in insert mode. The thread is about
--- lines `first`..`last`; without them, the selection in visual mode, or the cursor line. From inside a thread, it
--- is about that thread's lines, and an empty thread of `kind` on exactly those lines, the one the cursor is in
--- first, is used instead of a new one. Lines given in reverse are swapped; lines outside the buffer are reported.
---@param kind? "ai"|"review"
---@param first? integer
---@param last? integer
function M.new_thread(kind, first, last)
    kind = kind or "ai"
    if not KINDS[kind] then
        Util.error(("unknown kind %q, use one of: ai, review"):format(kind))
        return
    end
    local win, buf, inside = where()
    if inside then
        first, last = Threads.range(buf, inside)
        if not first then
            return
        end
        View.leave(last)
        -- The thread the cursor was in comes first, so an empty one is kept rather than joined by a second.
        local candidates = { inside }
        vim.list_extend(candidates, Threads.by_line(buf)[last] or {})
        for _, other in ipairs(candidates) do
            local a, b = Threads.range(buf, other)
            if other.kind == kind and #other.comments == 0 and a == first and b == last then
                return open_and_type(other)
            end
        end
    else
        if fn.mode():match("^[vV\22]") then
            local a, b = fn.line("v"), fn.line(".")
            vim.cmd("normal! \27")
            first, last = math.min(a, b), math.max(a, b)
        end
        if not attached(buf) then
            return
        end
        first = first or fn.line(".")
        last = last or first
        first, last = math.min(first, last), math.max(first, last)
        local count = api.nvim_buf_line_count(buf)
        if first < 1 or last > count then
            Util.error(("lines %d-%d are not in this buffer, which has %d"):format(first, last, count))
            return
        end
        api.nvim_win_set_cursor(win, { last, 0 })
    end
    local fields = {}
    if kind == "review" then
        local ref, err = Forge.stamp(assert(Pane.of(buf)).toplevel)
        if not ref then
            Util.warn(assert(err))
            return
        end
        fields.forge = ref
    end
    local thread = Threads.create(buf, kind, first, last, fields)
    if thread then
        open_and_type(thread)
    end
end

--- Opens the thread under the cursor and puts the cursor at the end of its reply, in insert mode.
function M.reply()
    local thread = under_cursor()
    if thread then
        open_and_type(thread)
    end
end

--- The user's pending comment of `thread` an edit or a delete acts on: with the cursor in the thread (`inside`), the
--- pending comment it is in; else the thread's last pending comment; nil when it has none.
---@param thread parley.Thread
---@param inside boolean
---@return parley.Comment|nil
local function pending_comment(thread, inside)
    if inside then
        local at = ThreadBuf.comment_at(api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1])
        if at and at.pending == true then
            return at
        end
    end
    for i = #thread.comments, 1, -1 do
        if thread.comments[i].pending == true then
            return thread.comments[i]
        end
    end
end

--- Takes a pending comment of yours in the thread under the cursor back into its reply to edit it, and puts the cursor
--- at the end of the reply, in insert mode: with the cursor in the thread, the pending comment it is in, else the
--- thread's last. Nothing is sent: posting the reply saves it to that comment. Refused while the thread has an unsent
--- reply, or a post running or of unknown outcome.
function M.edit()
    local thread, _, _, inside = under_cursor()
    if not thread then
        return
    end
    -- A reply typed but not handed to its thread yet counts.
    ThreadBuf.push_all()
    thread = Threads.get(thread.rt.dir, thread.id) or thread
    local post = Format.post_state(thread)
    if post == "running" then
        return Util.warn("this thread's reply is being posted: edit once it is done")
    elseif post then
        return Util.warn("this thread's reply may have been posted: the next fetch will tell")
    elseif Format.has_reply(thread) or thread.editing then
        -- An edit whose reply was emptied still holds its pending comment.
        return Util.warn("this thread has an unsent reply: post or discard it first")
    end
    local comment = pending_comment(thread, inside)
    if not comment then
        return Util.warn("this thread holds no pending comment of yours")
    end
    local ok, err = Threads.take_back(thread, comment)
    if not ok then
        return Util.error(("could not take your pending comment back to edit it: %s"):format(err))
    end
    open_and_type(thread)
end

--- Folds threads: "toggle", "open" or "close". In a thread, that thread, and the cursor goes to its code line; on
--- a code line, every thread under it.
---@param how "toggle"|"open"|"close"
function M.fold(how)
    local _, buf, inside = where()
    local targets
    if inside then
        targets = { inside }
        View.leave(anchor(buf, inside))
    else
        if not attached(buf) then
            return
        end
        targets = Threads.by_line(buf)[fn.line(".")]
        if not targets then
            return
        end
    end
    local any_open = false
    for _, thread in ipairs(targets) do
        any_open = any_open or not thread.rt.collapsed
    end
    for _, thread in ipairs(targets) do
        if how == "open" then
            thread.rt.collapsed = false
        elseif how == "close" then
            thread.rt.collapsed = true
        else
            thread.rt.collapsed = any_open
        end
    end
    View.refresh(true)
    View.show_block(api.nvim_get_current_win(), fn.line("."))
    View.refresh(false)
end

--- Moves the cursor to the code line of the next thread (`direction` 1) or the previous one (-1), going round at
--- the ends.
---@param direction 1|-1
function M.jump(direction)
    local win, buf, inside = where()
    local line = api.nvim_win_get_cursor(win)[1]
    if inside then
        line = anchor(buf, inside)
        View.leave(line)
    elseif not attached(buf) then
        return
    end
    local _, lines = Threads.by_line(buf)
    if #lines == 0 then
        Util.notify("no threads in this buffer")
        return
    end
    local target
    if direction > 0 then
        target = lines[1]
        for _, l in ipairs(lines) do
            if l > line then
                target = l
                break
            end
        end
    else
        target = lines[#lines]
        for i = #lines, 1, -1 do
            if lines[i] < line then
                target = lines[i]
                break
            end
        end
    end
    api.nvim_win_set_cursor(win, { target, 0 })
    vim.cmd("normal! zv")
    View.show_block(win, target)
    View.refresh(false)
end

--- The first window, of the current tab page and then of the others, that shows `thread`, or nil.
---@param thread parley.Thread
---@return integer|nil
local function showing(thread)
    local tabs = { api.nvim_get_current_tabpage() }
    for _, tab in ipairs(api.nvim_list_tabpages()) do
        if tab ~= tabs[1] then
            table.insert(tabs, tab)
        end
    end
    for _, tab in ipairs(tabs) do
        for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
            if api.nvim_win_get_config(win).relative == "" and Threads.range(api.nvim_win_get_buf(win), thread) then
                return win
            end
        end
    end
end

--- Puts where the cursor of `win` is on its jumplist, so CTRL-O comes back to it after a pick.
local function mark_jump(win)
    api.nvim_win_call(win, function()
        vim.cmd("normal! m'")
    end)
end

--- Shows `buf` in `win`, as trouble's `M:jump` does (`lua/trouble/view/init.lua`), or in a new tab page when `win` is a
--- diff's pane or its buffer is fixed, and gives the window it is shown in.
---@param win integer
---@param buf integer
---@return integer
local function show_buf(win, buf)
    api.nvim_set_current_win(win)
    if api.nvim_win_get_buf(win) == buf then
        return win
    end
    -- A ruling, as folke has no diff layout to keep: another file in a diff's pane would break the diff.
    if not (vim.wo[win].diff or vim.wo[win].winfixbuf) then
        api.nvim_win_set_buf(win, buf)
        return win
    end
    -- `:tab split`, unlike `:sbuffer`, ignores 'switchbuf', which could send the file back to a window of the diff.
    vim.cmd("tab split")
    local new = api.nvim_get_current_win()
    -- The new window takes the options of the one split, the diff's among them.
    if vim.wo[new].diff then
        vim.cmd("diffoff")
    end
    vim.wo[new].winfixbuf = false
    api.nvim_win_set_buf(new, buf)
    return new
end

--- Goes to `item`'s thread from the list, as `jump` lands on a thread: in `from`, the code window the list was opened
--- from (else the current one), or in a window of any tab page that shows the thread, as snacks' `jump` action finds
--- one for `drop` (`lua/snacks/picker/actions.lua`); else it opens its file in `from` first, a buffer of it reused. A
--- thread that is not placed in its file leaves the cursor on the line it was saved on, and says why; one on the old
--- side of a diff is gone to only where a window shows it.
---@param item parley.ListItem
---@param toplevel string the checkout the list was of
---@param from integer
local function go_to(item, toplevel, from)
    local thread = Threads.get(item.thread.rt.dir, item.thread.id)
    if not thread then
        return Util.warn("this thread was deleted after the list was made")
    end
    local win, buf, inside = where()
    if inside then
        View.leave(anchor(buf, inside))
    end
    if api.nvim_win_is_valid(from) then
        win = from
    end
    buf = api.nvim_win_get_buf(win)
    if Threads.range(buf, thread) then
        mark_jump(win)
    else
        local shown = showing(thread)
        if shown then
            win, buf = shown, api.nvim_win_get_buf(shown)
            mark_jump(win)
        elseif thread.side == "old" then
            return Util.warn(
                ("this thread is on the old side of a diff of %s: open the diff to see it"):format(item.path)
            )
        else
            local file = vim.fs.joinpath(toplevel, thread.path)
            if fn.filereadable(file) == 0 then
                return Util.warn(("%s is not in this checkout"):format(item.path))
            end
            buf = fn.bufadd(file)
            fn.bufload(buf)
            vim.bo[buf].buflisted = true
            mark_jump(win)
            win = show_buf(win, buf)
            if not attached(buf) then
                return
            end
        end
    end
    api.nvim_set_current_win(win)
    local _, target = Threads.range(buf, thread)
    if not target then
        target = math.min(thread.last, api.nvim_buf_line_count(buf))
        Util.warn(("this thread is not shown in %s: %s"):format(item.path, Carry.NO_COMMIT))
    end
    api.nvim_win_set_cursor(win, { target, 0 })
    vim.cmd("normal! zv")
    View.show_block(win, target)
    View.refresh(false)
end

--- Lists the threads of `kind` ("ai" or "review"; every thread when nil) of the current buffer's thread folder, their
--- files open or not, and goes to the one chosen.
---@param kind? "ai"|"review"
function M.list(kind)
    if kind ~= nil and not KINDS[kind] then
        Util.error(("unknown kind %q, use one of: ai, review"):format(kind))
        return
    end
    -- The window to go in is taken now, as trouble's `self:main()` and snacks' `picker.main` are.
    local win, buf = where()
    local info = Pane.of(buf)
    if not info then
        Util.warn("this buffer is not a file in a git repository")
        return
    end
    -- A reply in a thread buffer that its thread does not hold yet counts.
    ThreadBuf.push_all()
    local toplevel = info.toplevel
    require("parley.list").show(info, kind, function(item)
        go_to(item, toplevel, win)
    end)
end

--- Resolves the thread under the cursor, or unresolves it when it is resolved: a fetched review thread on its forge
--- first. From inside it, the cursor goes to its code line first.
function M.resolve()
    local thread, _, buf, inside = under_cursor()
    if not thread then
        return
    end
    if inside then
        View.leave(anchor(buf, thread))
    end
    local info = Pane.of(buf)
    require("parley.forge.resolve").toggle(thread, { toplevel = info and info.toplevel })
end

--- Sends the thread under the cursor to Claude, waiting or not: its reply as a comment, or the thread as it is.
function M.send()
    local thread = under_cursor()
    if thread then
        Agent.send({ thread })
    end
end

--- Sends every thread of the current buffer's thread folder that waits for Claude, whether its file is open or not.
function M.send_all()
    local _, buf = where()
    local info = Pane.of(buf)
    if not info then
        Util.warn("this buffer is not a file in a git repository")
        return
    end
    -- A reply in a thread buffer that its thread does not hold yet counts.
    ThreadBuf.push_all()
    local waiting = vim.tbl_filter(Agent.waiting, Threads.all(info.dir))
    if #waiting == 0 then
        Util.notify("no threads waiting for Claude")
        return
    end
    Agent.send(waiting)
end

--- Deletes the thread under the cursor, asking first when it has any text. A thread the next fetch would bring back is
--- kept: its unsent reply, any mark of its post and any edit of a pending comment are discarded, after asking; with
--- none of them, a pending comment of yours in it, chosen as `edit` chooses one, is deleted on its forge, after asking.
function M.delete()
    local thread, _, buf, inside = under_cursor()
    if not thread then
        return
    elseif Forge.refetched(thread) then
        -- A reply typed but not handed to its thread yet counts.
        ThreadBuf.push_all()
        thread = Threads.get(thread.rt.dir, thread.id) or thread
        -- An edit whose reply was emptied still holds its pending comment, which discarding it puts back.
        local unsent = Format.has_reply(thread) or thread.posting ~= nil or thread.editing ~= nil
        if not unsent then
            local comment = pending_comment(thread, inside)
            if comment then
                local info = Pane.of(buf)
                local toplevel = info and info.toplevel
                return require("parley.forge.pending").delete(thread, comment.forge_id, { toplevel = toplevel })
            end
        end
        local question = thread.editing and "Discard your edit of a pending comment?" or "Discard your unsent reply?"
        if Format.post_state(thread) == "running" then
            local forge = Forge.get(thread.forge.name)
            question = ("Your reply is being posted and may still reach %s. Discard it here anyway?"):format(
                forge and forge.title or "the forge"
            )
        end
        if not unsent then
            Util.warn("a posted review thread cannot be deleted from here")
        elseif Util.ask(question) then
            require("parley.forge.pending").discard(thread)
        end
        return
    end
    if has_text(thread) and not Util.ask("Delete this thread?") then
        return
    end
    if inside then
        View.leave(anchor(buf, thread))
    end
    if Threads.delete(thread) then
        ThreadBuf.wipe(thread)
    end
end

--- Posts the review thread under the cursor to its forge: its reply, or the draft as a new review thread, to the
--- pending review or as a comment as `mode` says, else as `forge.post` does. A draft Claude changed since the cursor
--- was last in it is not posted: it is opened with the cursor in it, which clears the mark, so the next post sends
--- what was read.
---@param mode? "pending"|"comment"
function M.post(mode)
    local thread, _, buf, inside = under_cursor()
    if not thread then
        return
    end
    local Post = require("parley.forge.post")
    if thread.changed_by_claude and Post.can(thread) then
        if inside then
            Threads.seen(thread)
        else
            thread.rt.collapsed = false
            View.refresh(true)
            if not View.enter(thread, "bottom") then
                Util.warn("the thread could not be shown here to read")
                return
            end
        end
        Util.warn(Post.CHANGED)
        return
    end
    local info = Pane.of(buf)
    Post.one(thread, { toplevel = info and info.toplevel, mode = mode })
end

--- Posts every review draft of the current buffer's thread folder with unsent text, whether its file is open or not,
--- to the pending review or as comments as `mode` says, else as `forge.post` does. As comments, it lists them and
--- those left out with why, and asks first.
---@param mode? "pending"|"comment"
function M.post_all(mode)
    local _, buf = where()
    local info = Pane.of(buf)
    if not info then
        Util.warn("this buffer is not a file in a git repository")
        return
    end
    require("parley.forge.post").all(info.dir, { toplevel = info.toplevel, mode = mode })
end

--- Submits your pending review of the current buffer's thread folder's request, after fetching it: lists your pending
--- comments, asks what the review sets and for a summary, then publishes them.
function M.submit()
    local _, buf = where()
    local info = Pane.of(buf)
    if not info then
        Util.warn("this buffer is not a file in a git repository")
        return
    end
    require("parley.forge.submit").run(info.dir, { toplevel = info.toplevel })
end

--- Fetches the review threads of the current buffer's branch's request, or of request `number`, from the forge of
--- the checkout's `origin`, and shows them as threads. From inside a thread, the buffer is its code buffer's.
---@param number? integer
function M.fetch(number)
    local _, buf = where()
    Forge.fetch(buf, { number = number })
end

return M
