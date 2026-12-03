local config = require("parley.config")
local highlights = require("parley.view.highlights")
local threads = require("parley.threads")
local util = require("parley.util")

local M = {}

local api = vim.api

local BAR = "│ "
local DRAFT_LABEL = "You (draft)"
local PATTERN = "parley://*"

-- Where the reply starts.
local reply_ns = api.nvim_create_namespace("parley_reply")
-- Names and shades.
local names_ns = api.nvim_create_namespace("parley_names")

-- dir .. "/" .. id -> { dir = string, id = string, buf = integer, mark = extmark id|nil,
--     rows = { [lnum] = { key = author key, shade = "a"|"b" } } }
local views = {}
-- buf -> key of `views`
local by_buf = {}
local listeners = {}
local subscribed = false
local after_reload

local function key_of(thread)
    return thread.rt.dir .. "/" .. thread.id
end

---@return parley.Thread|nil
local function live(view)
    return threads.get(view.dir, view.id)
end

local function history(thread)
    local out = {}
    for _, comment in ipairs(thread.comments) do
        vim.list_extend(out, comment.lines)
    end
    return out
end

local function is_blank(lines)
    for _, line in ipairs(lines) do
        if line:match("%S") then
            return false
        end
    end
    return true
end

local function clear_reply_mark(view)
    if view.mark then
        api.nvim_buf_del_extmark(view.buf, reply_ns, view.mark)
        view.mark = nil
    end
end

local function set_reply_mark(view, row)
    view.mark = api.nvim_buf_set_extmark(view.buf, reply_ns, row, 0, { id = view.mark, right_gravity = false })
end

--- Row and column (0-based) where the reply starts, or nil when there is no reply. A mark left below the last line
--- by deleting all of the reply's lines means there is none.
local function reply_pos(view)
    if not view.mark then
        return nil
    end
    local pos = api.nvim_buf_get_extmark_by_id(view.buf, reply_ns, view.mark, {})
    if not pos[1] or pos[1] >= api.nvim_buf_line_count(view.buf) then
        clear_reply_mark(view)
        return nil
    end
    return pos[1], pos[2]
end

--- The reply's lines as they are in the buffer, or nil when there is none.
local function reply_lines(view)
    local row, col = reply_pos(view)
    if not row then
        return nil
    end
    local lines = api.nvim_buf_get_lines(view.buf, row, -1, false)
    lines[1] = lines[1]:sub(col + 1)
    return lines
end

local function redrawn(view, thread)
    for _, fn in ipairs(listeners) do
        local ok, err = pcall(fn, thread, view.buf)
        if not ok then
            util.error(("a redraw listener failed: %s"):format(err))
        end
    end
end

-- Names are virtual text, so the buffer holds nothing but what people wrote.
local function decorate(view, thread)
    local buf = view.buf
    api.nvim_buf_clear_namespace(buf, names_ns, 0, -1)
    view.rows = {}
    local function block(label, key, shade, first, last)
        api.nvim_buf_set_extmark(buf, names_ns, first, 0, {
            virt_text = { { label .. "  ", highlights.label(key) } },
            virt_text_pos = "inline",
            hl_mode = "combine",
            right_gravity = false,
        })
        for row = first, last do
            api.nvim_buf_set_extmark(buf, names_ns, row, 0, { line_hl_group = highlights.shade(shade) })
            view.rows[row + 1] = { key = key, shade = shade }
        end
    end
    local row = 0
    for i, comment in ipairs(thread.comments) do
        local shade = i % 2 == 1 and "a" or "b"
        block(comment.author, highlights.author_key(comment.author), shade, row, row + #comment.lines - 1)
        row = row + #comment.lines
    end
    local reply = reply_pos(view)
    if reply then
        local shade = #thread.comments % 2 == 0 and "a" or "b"
        block(DRAFT_LABEL, "draft", shade, reply, api.nvim_buf_line_count(buf) - 1)
    end
end

--- Hands the reply in the buffer to the thread when it differs from what the thread holds. The thread then holds
--- all the buffer has, and saves it, so the buffer is not left modified for quitting to stop at.
local function push(view, thread)
    local lines = reply_lines(view)
    if not vim.deep_equal(lines, thread.reply) then
        threads.set_reply(thread, lines)
    end
    vim.bo[view.buf].modified = false
end

-- Puts the sent comments back if an edit touched them, keeping whatever has been typed as the reply.
local function protect(view, thread)
    local sent = history(thread)
    local lines = api.nvim_buf_get_lines(view.buf, 0, -1, false)
    local row, col = reply_pos(view)
    local sent_intact = true
    for i = 1, #sent do
        if lines[i] ~= sent[i] then
            sent_intact = false
            break
        end
    end
    if sent_intact and row == #sent and col == 0 then
        return
    end
    if sent_intact and not row then
        if #lines == #sent then
            return
        end
        -- Lines after the comments with no reply mark, as when undo brings back a deleted reply, are the reply.
        if not is_blank(vim.list_slice(lines, #sent + 1)) then
            set_reply_mark(view, #sent)
            decorate(view, thread)
            return
        end
    end

    local reply = reply_lines(view)
    if reply and is_blank(reply) and #sent > 0 then
        reply = nil
    end
    if not reply and #sent == 0 then
        reply = { "" }
    end
    api.nvim_buf_set_lines(view.buf, 0, -1, false, vim.list_extend(vim.deepcopy(sent), reply or {}))
    if reply then
        set_reply_mark(view, #sent)
    else
        clear_reply_mark(view)
    end
    -- Replacing the text piles every name onto the first line until they are drawn again.
    decorate(view, thread)
end

local function on_text_changed(view, thread)
    protect(view, thread)
    decorate(view, thread)
    push(view, thread)
    redrawn(view, thread)
end

-- Insert mode always means "write my reply": start one if there is none, and move to its end when the cursor is
-- on a sent comment.
local function to_reply(view, thread)
    local tick = api.nvim_buf_get_changedtick(view.buf)
    protect(view, thread)
    local win = api.nvim_get_current_win()
    local row = reply_pos(view)
    local on_reply = row and api.nvim_win_get_cursor(win)[1] - 1 >= row
    if not row then
        row = #history(thread)
        api.nvim_buf_set_lines(view.buf, row, row, false, { "" })
        set_reply_mark(view, row)
        decorate(view, thread)
    end
    push(view, thread)
    if api.nvim_buf_get_changedtick(view.buf) ~= tick then
        -- The thread's new height is known before the cursor goes to the reply.
        redrawn(view, thread)
    end
    if on_reply then
        return
    end
    local last = api.nvim_buf_line_count(view.buf)
    local text = api.nvim_buf_get_lines(view.buf, last - 1, last, false)[1]
    -- Insert mode has not started yet, so Neovim would pull the cursor back onto the last character. A
    -- window-local 'virtualedit' lets it sit after the text. Emptying the local value hands back to the global
    -- setting without Neovim checking the cursor again, which any other value would.
    vim.wo[win].virtualedit = "onemore"
    api.nvim_win_set_cursor(win, { last, #text })
    vim.wo[win].virtualedit = ""
    -- Neovim puts the cursor back after InsertEnter unless v:char is set.
    vim.v.char = "x"
end

-- A reply that was started and left empty goes away again, unless it is all the thread has.
local function drop_empty_reply(view, thread)
    local row = reply_pos(view)
    if not row or #thread.comments == 0 or not is_blank(reply_lines(view)) then
        return
    end
    api.nvim_buf_set_lines(view.buf, row, -1, false, {})
    clear_reply_mark(view)
    decorate(view, thread)
    push(view, thread)
    redrawn(view, thread)
end

local function write(view, thread)
    push(view, thread)
    threads.flush()
    vim.bo[view.buf].modified = false
end

local function forget(buf)
    local key = by_buf[buf]
    if key then
        views[key] = nil
        by_buf[buf] = nil
    end
end

-- Each handler acts on thread buffers whose thread still exists, and does nothing otherwise.
local HANDLERS = {
    {
        desc = "parley: thread text changed",
        event = { "TextChanged", "TextChangedI", "TextChangedP" },
        fn = on_text_changed,
    },
    { desc = "parley: thread insert", event = "InsertEnter", fn = to_reply },
    { desc = "parley: thread insert done", event = "InsertLeave", fn = drop_empty_reply },
    { desc = "parley: thread write", event = "BufWriteCmd", fn = write },
}

--- Creates the handlers for thread buffers in augroup Parley, those that are missing only.
function M.setup()
    local group = api.nvim_create_augroup("Parley", { clear = false })
    local present = {}
    for _, autocmd in ipairs(api.nvim_get_autocmds({ group = group })) do
        if autocmd.desc then
            present[autocmd.desc] = true
        end
    end
    for _, handler in ipairs(HANDLERS) do
        if not present[handler.desc] then
            api.nvim_create_autocmd(handler.event, {
                group = group,
                pattern = PATTERN,
                desc = handler.desc,
                callback = function(ev)
                    local view = views[by_buf[ev.buf]]
                    local thread = view and live(view)
                    if thread then
                        handler.fn(view, thread)
                    end
                end,
            })
        end
    end
    if not subscribed then
        subscribed = true
        threads.on_change(function(event)
            if event == "reloaded" then
                after_reload()
            end
        end)
    end
    local wipeout = "parley: thread buffer wiped"
    if not present[wipeout] then
        api.nvim_create_autocmd("BufWipeout", {
            group = group,
            pattern = PATTERN,
            desc = wipeout,
            callback = function(ev)
                forget(ev.buf)
            end,
        })
    end
end

---@return table|nil
local function view_of(thread)
    local view = views[key_of(thread)]
    if view and not api.nvim_buf_is_valid(view.buf) then
        forget(view.buf)
        return nil
    end
    return view
end

--- The thread's buffer, made on first use.
---@param thread parley.Thread
---@return integer
function M.ensure(thread)
    M.setup()
    local view = view_of(thread)
    if view then
        return view.buf
    end
    thread = threads.get(thread.rt.dir, thread.id) or thread
    local buf = api.nvim_create_buf(false, true)
    view = { dir = thread.rt.dir, id = thread.id, buf = buf, rows = {} }
    views[key_of(thread)] = view
    by_buf[buf] = key_of(thread)
    api.nvim_buf_set_name(buf, "parley://" .. thread.id)

    local sent = history(thread)
    local reply = thread.reply or (#sent == 0 and { "" } or nil)
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.list_extend(vim.deepcopy(sent), reply or {}))
    if reply then
        set_reply_mark(view, #sent)
    end
    decorate(view, thread)

    vim.bo[buf].buftype = "acwrite"
    vim.bo[buf].filetype = "markdown"
    vim.bo[buf].modified = false
    return buf
end

--- The live thread shown in `buf`, or nil when `buf` is not a thread buffer or its thread is gone.
---@return parley.Thread|nil
function M.thread_of(buf)
    local view = views[by_buf[(buf == nil or buf == 0) and api.nvim_get_current_buf() or buf]]
    return view and live(view) or nil
end

--- Hands the reply in every thread buffer to its thread, as an edit would.
function M.push_all()
    for _, view in ipairs(vim.tbl_values(views)) do
        local thread = api.nvim_buf_is_valid(view.buf) and live(view)
        if thread then
            push(view, thread)
        end
    end
end

--- 0-based row where the reply starts, or nil when there is no reply or no buffer.
---@return integer|nil
function M.reply_row(thread)
    local view = view_of(thread)
    return view and (reply_pos(view)) or nil
end

--- Changes the lines of `buf` from `old`, all of its text now, to `new`, replacing only the lines between those the
--- two start and end with alike.
local function replace(buf, old, new)
    local head = 0
    while head < #old and head < #new and old[head + 1] == new[head + 1] do
        head = head + 1
    end
    local tail = 0
    while tail < #old - head and tail < #new - head and old[#old - tail] == new[#new - tail] do
        tail = tail + 1
    end
    api.nvim_buf_set_lines(buf, head, #old - tail, false, vim.list_slice(new, head + 1, #new - tail))
end

--- Shows the thread's comments and reply as the thread holds them. Only lines that differ are changed, so a cursor
--- stays on the text it was on.
function M.sync(thread)
    local view = view_of(thread)
    thread = view and live(view)
    if not thread then
        return
    end
    local buf = view.buf
    local sent = history(thread)
    local reply = thread.reply or (#sent == 0 and { "" } or nil)
    local wanted = vim.list_extend(vim.deepcopy(sent), reply or {})
    local shown = api.nvim_buf_get_lines(buf, 0, -1, false)
    if not vim.deep_equal(shown, wanted) then
        local modified = vim.bo[buf].modified
        replace(buf, shown, wanted)
        vim.bo[buf].modified = modified
    end
    -- Set even when the text was right: a reply that was sent is the same text, now a comment.
    if reply then
        set_reply_mark(view, #sent)
    else
        clear_reply_mark(view)
    end
    decorate(view, thread)
    redrawn(view, thread)
end

-- After the threads are read again: each buffer shows its thread as read, and one whose thread is gone goes.
after_reload = function()
    for _, key in ipairs(vim.tbl_keys(views)) do
        local view = views[key]
        local thread = view and live(view)
        if thread then
            M.sync(thread)
        elseif view then
            forget(view.buf)
            pcall(api.nvim_buf_delete, view.buf, { force = true })
        end
    end
end

--- Calls `fn(thread, buf)` whenever a thread buffer's text or names have been redrawn, after the sent comments are
--- back in place.
---@param fn fun(thread: parley.Thread, buf: integer)
function M.on_redraw(fn)
    table.insert(listeners, fn)
end

--- The 'statuscolumn' text for line `lnum` of `buf`: the bar in the kind's or the author's colour.
---@param buf integer|nil defaults to the current buffer
---@param lnum integer|nil defaults to v:lnum
---@return string
function M.bar(buf, lnum)
    buf = (buf == nil or buf == 0) and api.nvim_get_current_buf() or buf
    lnum = lnum or vim.v.lnum
    local view = views[by_buf[buf]]
    local thread = view and live(view)
    if not thread then
        return "%#" .. highlights.bar("draft", "a") .. "#" .. BAR
    end
    local row = view.rows[lnum] or view.rows[#view.rows] or { key = "draft", shade = "a" }
    local key = config.options.bars == "author" and row.key or thread.kind
    return "%#" .. highlights.bar(key, row.shade) .. "#" .. BAR
end

function M.wipe(thread)
    local view = view_of(thread)
    if view then
        forget(view.buf)
        pcall(api.nvim_buf_delete, view.buf, { force = true })
    end
end

return M
