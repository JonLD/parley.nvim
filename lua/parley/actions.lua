local layout = require("parley.view.layout")
local thread_buf = require("parley.view.thread_buf")
local threads = require("parley.threads")
local util = require("parley.util")
local view = require("parley.view")

local M = {}

local api = vim.api
local fn = vim.fn

local KINDS = { ai = true, gl = true }

-- The code window the cursor is in or over, its buffer, and the thread the cursor is in, if it is in one.
---@return integer win, integer buf, parley.Thread|nil inside
local function where()
    local win = api.nvim_get_current_win()
    local host = layout.host_of(win)
    if host then
        return host, api.nvim_win_get_buf(host), thread_buf.thread_of(api.nvim_win_get_buf(win))
    end
    return win, api.nvim_win_get_buf(win), nil
end

-- Attaches `buf` if it is not yet, and warns when it cannot hold threads.
local function attached(buf)
    if threads.is_attached(buf) or threads.attach(buf) then
        return true
    end
    util.warn("this buffer is not a file in a git repository")
    return false
end

local function anchor(buf, thread)
    local _, last = threads.range(buf, thread)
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
    local group = threads.by_line(buf)[api.nvim_win_get_cursor(win)[1]] or {}
    local thread = group[#group]
    if not thread then
        util.warn("no thread on this line")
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

-- Asks a yes or no question; only yes is yes. `confirm()` answers itself with its default in Neovim without a UI,
-- so there the answer is read as a key, and anything but "y" is no.
local function ask(question)
    if #api.nvim_list_uis() > 0 then
        return fn.confirm(question, "&Yes\n&No", 2) == 1
    end
    api.nvim_echo({ { question .. " (y/n) ", "Question" } }, false, {})
    local ok, key = pcall(fn.getcharstr)
    api.nvim_echo({ { "" } }, false, {})
    return ok and key:lower() == "y"
end

local function open_and_type(thread)
    thread.rt.collapsed = false
    view.refresh(true)
    if view.enter(thread, "bottom") then
        vim.cmd("startinsert!")
    else
        util.warn("the thread could not be shown here to type in")
    end
end

--- Starts a thread of `kind` ("ai" by default) and puts the cursor in its reply, in insert mode. The thread is about
--- lines `first`..`last`; without them, the selection in visual mode, or the cursor line. From inside a thread, it
--- is about that thread's lines, and an empty thread of `kind` on exactly those lines, the one the cursor is in
--- first, is used instead of a new one. Lines given in reverse are swapped; lines outside the buffer are reported.
---@param kind? "ai"|"gl"
---@param first? integer
---@param last? integer
function M.new_thread(kind, first, last)
    kind = kind or "ai"
    if not KINDS[kind] then
        util.error(("unknown kind %q, use one of: ai, gl"):format(kind))
        return
    end
    local win, buf, inside = where()
    if inside then
        first, last = threads.range(buf, inside)
        if not first then
            return
        end
        view.leave(last)
        -- The thread the cursor was in comes first, so an empty one is kept rather than joined by a second.
        local candidates = { inside }
        vim.list_extend(candidates, threads.by_line(buf)[last] or {})
        for _, other in ipairs(candidates) do
            local a, b = threads.range(buf, other)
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
            util.error(("lines %d-%d are not in this buffer, which has %d"):format(first, last, count))
            return
        end
        api.nvim_win_set_cursor(win, { last, 0 })
    end
    local thread = threads.create(buf, kind, first, last)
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

--- Folds threads: "toggle", "open" or "close". In a thread, that thread, and the cursor goes to its code line; on
--- a code line, every thread under it.
---@param how "toggle"|"open"|"close"
function M.fold(how)
    local _, buf, inside = where()
    local targets
    if inside then
        targets = { inside }
        view.leave(anchor(buf, inside))
    else
        if not attached(buf) then
            return
        end
        targets = threads.by_line(buf)[fn.line(".")]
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
    view.refresh(true)
    view.show_block(api.nvim_get_current_win(), fn.line("."))
    view.refresh(false)
end

--- Moves the cursor to the code line of the next thread (`direction` 1) or the previous one (-1), going round at
--- the ends.
---@param direction 1|-1
function M.jump(direction)
    local win, buf, inside = where()
    local line = api.nvim_win_get_cursor(win)[1]
    if inside then
        line = anchor(buf, inside)
        view.leave(line)
    elseif not attached(buf) then
        return
    end
    local _, lines = threads.by_line(buf)
    if #lines == 0 then
        util.notify("no threads in this buffer")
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
    view.show_block(win, target)
    view.refresh(false)
end

--- Resolves the thread under the cursor, or unresolves it when it is resolved. From inside it, the cursor goes to
--- its code line first.
function M.resolve()
    local thread, _, buf, inside = under_cursor()
    if not thread then
        return
    end
    if inside then
        view.leave(anchor(buf, thread))
    end
    threads.set_resolved(thread, not thread.resolved)
end

--- Deletes the thread under the cursor, asking first when it has any text.
function M.delete()
    local thread, _, buf, inside = under_cursor()
    if not thread then
        return
    end
    if has_text(thread) and not ask("Delete this thread?") then
        return
    end
    if inside then
        view.leave(anchor(buf, thread))
    end
    if threads.delete(thread) then
        thread_buf.wipe(thread)
    end
end

return M
