local Config = require("parley.config")
local Highlights = require("parley.view.highlights")
local Render = require("parley.view.render")
local Threads = require("parley.threads")
local Util = require("parley.util")

local M = {}

local api = vim.api

local BAR = "│ "
local DRAFT_LABEL = "You (draft)"
local PATTERN = "parley://*"

-- Where the reply starts.
local reply_ns = api.nvim_create_namespace("parley_reply")
-- Names and shades.
local names_ns = api.nvim_create_namespace("parley_names")

---@class parley.ThreadBuf
---@field dir string
---@field id string
---@field key string its key in `bufs`
---@field buf integer
---@field mark? integer extmark where the reply starts
---@field rows table<integer, { key: string, shade: "a"|"b" }> lnum -> author key and shade
---@field matched? string[] the reply when it last matched the thread's
local TB = {}
TB.__index = TB

-- dir .. "/" .. id -> thread buffer
local bufs = {} ---@type table<string, parley.ThreadBuf>
-- buf -> key of `bufs`
local by_buf = {} ---@type table<integer, string>
local listeners = {}
local did_setup = false
local did_subscribe = false
local after_reload
local find

local function key_of(thread)
    return thread.rt.dir .. "/" .. thread.id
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

---@param tb parley.ThreadBuf
local function unregister(tb)
    if bufs[tb.key] == tb then
        bufs[tb.key] = nil
    end
    if by_buf[tb.buf] == tb.key then
        by_buf[tb.buf] = nil
    end
end

--- A buffer for the thread, filled with its comments and reply.
---@param thread parley.Thread
---@return parley.ThreadBuf
function TB.new(thread)
    local buf = api.nvim_create_buf(false, true)
    local self = setmetatable({ dir = thread.rt.dir, id = thread.id, key = key_of(thread), buf = buf, rows = {} }, TB)
    bufs[self.key] = self
    by_buf[buf] = self.key
    api.nvim_buf_set_name(buf, "parley://" .. thread.id)

    local sent = history(thread)
    local reply = thread.reply or (#sent == 0 and { "" } or nil)
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.list_extend(vim.deepcopy(sent), reply or {}))
    if reply then
        self:set_reply_mark(#sent)
    end
    self:decorate(thread)

    vim.bo[buf].buftype = "acwrite"
    vim.bo[buf].filetype = "markdown"
    vim.bo[buf].modified = false
    self.matched = self:reply_lines()
    self:lock(thread)
    return self
end

--- Lets the buffer be typed in unless a post of its thread was started and is not known to have ended, so what is
--- posted is the text when the post started.
---@param thread parley.Thread
function TB:lock(thread)
    local modifiable = thread.posting == nil
    if vim.bo[self.buf].modifiable ~= modifiable then
        vim.bo[self.buf].modifiable = modifiable
    end
end

---@return parley.Thread|nil
function TB:thread()
    return Threads.get(self.dir, self.id)
end

function TB:clear_reply_mark()
    if self.mark then
        api.nvim_buf_del_extmark(self.buf, reply_ns, self.mark)
        self.mark = nil
    end
end

---@param row integer
function TB:set_reply_mark(row)
    self.mark = api.nvim_buf_set_extmark(self.buf, reply_ns, row, 0, { id = self.mark, right_gravity = false })
end

--- Row and column (0-based) where the reply starts, or nil when there is no reply. A mark left below the last line
--- by deleting all of the reply's lines means there is none.
---@return integer|nil, integer|nil
function TB:reply_pos()
    if not self.mark then
        return nil
    end
    local pos = api.nvim_buf_get_extmark_by_id(self.buf, reply_ns, self.mark, {})
    if not pos[1] or pos[1] >= api.nvim_buf_line_count(self.buf) then
        self:clear_reply_mark()
        return nil
    end
    return pos[1], pos[2]
end

--- The reply's lines as they are in the buffer, or nil when there is none.
---@return string[]|nil
function TB:reply_lines()
    local row, col = self:reply_pos()
    if not row then
        return nil
    end
    local lines = api.nvim_buf_get_lines(self.buf, row, -1, false)
    lines[1] = lines[1]:sub(col + 1)
    return lines
end

---@param thread parley.Thread
function TB:redrawn(thread)
    for _, fn in ipairs(listeners) do
        local ok, err = pcall(fn, thread, self.buf)
        if not ok then
            Util.error(("a redraw listener failed: %s"):format(err))
        end
    end
end

-- Names are virtual text, so the buffer holds nothing but what people wrote.
---@param thread parley.Thread
function TB:decorate(thread)
    local buf = self.buf
    api.nvim_buf_clear_namespace(buf, names_ns, 0, -1)
    self.rows = {}
    local function block(name, key, shade, first, last)
        api.nvim_buf_set_extmark(buf, names_ns, first, 0, {
            virt_text = name,
            virt_text_pos = "inline",
            hl_mode = "combine",
            right_gravity = false,
        })
        for row = first, last do
            api.nvim_buf_set_extmark(buf, names_ns, row, 0, { line_hl_group = Highlights.shade(shade) })
            self.rows[row + 1] = { key = key, shade = shade }
        end
    end
    local row = 0
    for i, comment in ipairs(thread.comments) do
        local shade = i % 2 == 1 and "a" or "b"
        block(Render.author(comment), Highlights.author_key(comment.author), shade, row, row + #comment.lines - 1)
        row = row + #comment.lines
    end
    local reply = self:reply_pos()
    if reply then
        local shade = #thread.comments % 2 == 0 and "a" or "b"
        local name = { { DRAFT_LABEL .. "  ", Highlights.label("draft") } }
        block(name, "draft", shade, reply, api.nvim_buf_line_count(buf) - 1)
    end
end

--- Hands the reply in the buffer to the thread when it differs from what the thread holds. The thread then holds
--- all the buffer has, and saves it, so the buffer is not left modified for quitting to stop at.
---@param thread parley.Thread
function TB:push(thread)
    local lines = self:reply_lines()
    if not vim.deep_equal(lines, thread.reply) then
        Threads.set_reply(thread, lines)
    end
    vim.bo[self.buf].modified = false
    self.matched = vim.deepcopy(lines)
end

-- Puts the sent comments back if an edit touched them, keeping whatever has been typed as the reply.
---@param thread parley.Thread
function TB:protect(thread)
    local sent = history(thread)
    local lines = api.nvim_buf_get_lines(self.buf, 0, -1, false)
    local row, col = self:reply_pos()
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
            self:set_reply_mark(#sent)
            self:decorate(thread)
            return
        end
    end

    local reply = self:reply_lines()
    if reply and is_blank(reply) and #sent > 0 then
        reply = nil
    end
    if not reply and #sent == 0 then
        reply = { "" }
    end
    api.nvim_buf_set_lines(self.buf, 0, -1, false, vim.list_extend(vim.deepcopy(sent), reply or {}))
    if reply then
        self:set_reply_mark(#sent)
    else
        self:clear_reply_mark()
    end
    -- Replacing the text piles every name onto the first line until they are drawn again.
    self:decorate(thread)
end

--- Unregisters the thread buffer and deletes its buffer.
function TB:close()
    unregister(self)
    if api.nvim_buf_is_valid(self.buf) then
        pcall(api.nvim_buf_delete, self.buf, { force = true })
    end
end

local function on_text_changed(tb, thread)
    tb:protect(thread)
    tb:decorate(thread)
    tb:push(thread)
    tb:redrawn(thread)
end

-- Insert mode always means "write my reply": start one if there is none, and move to its end when the cursor is
-- on a sent comment.
local function to_reply(tb, thread)
    local tick = api.nvim_buf_get_changedtick(tb.buf)
    tb:protect(thread)
    local win = api.nvim_get_current_win()
    local row = tb:reply_pos()
    local on_reply = row and api.nvim_win_get_cursor(win)[1] - 1 >= row
    if not row then
        row = #history(thread)
        api.nvim_buf_set_lines(tb.buf, row, row, false, { "" })
        tb:set_reply_mark(row)
        tb:decorate(thread)
    end
    tb:push(thread)
    if api.nvim_buf_get_changedtick(tb.buf) ~= tick then
        -- The thread's new height is known before the cursor goes to the reply.
        tb:redrawn(thread)
    end
    if on_reply then
        return
    end
    local last = api.nvim_buf_line_count(tb.buf)
    local text = api.nvim_buf_get_lines(tb.buf, last - 1, last, false)[1]
    require("parley.view.workarounds").insert_at(win, last, #text)
end

-- A reply that was started and left empty goes away again, unless it is all the thread has.
local function drop_empty_reply(tb, thread)
    local row = tb:reply_pos()
    if not row or #thread.comments == 0 or not is_blank(tb:reply_lines()) then
        return
    end
    api.nvim_buf_set_lines(tb.buf, row, -1, false, {})
    tb:clear_reply_mark()
    tb:decorate(thread)
    tb:push(thread)
    tb:redrawn(thread)
end

local function write(tb, thread)
    tb:push(thread)
    Threads.flush()
    vim.bo[tb.buf].modified = false
end

-- Each handler acts on thread buffers whose thread still exists, and does nothing otherwise; one that changes the
-- text (`edits`) does nothing while the buffer is locked for a post.
local HANDLERS = {
    {
        desc = "parley: thread text changed",
        event = { "TextChanged", "TextChangedI", "TextChangedP" },
        fn = on_text_changed,
        edits = true,
    },
    { desc = "parley: thread insert", event = "InsertEnter", fn = to_reply, edits = true },
    { desc = "parley: thread insert done", event = "InsertLeave", fn = drop_empty_reply, edits = true },
    { desc = "parley: thread write", event = "BufWriteCmd", fn = write },
}

--- The handlers for thread buffers, replacing any made before.
function M.setup()
    did_setup = true
    local group = api.nvim_create_augroup("parley.view.thread_buf", { clear = true })
    for _, handler in ipairs(HANDLERS) do
        api.nvim_create_autocmd(handler.event, {
            group = group,
            pattern = PATTERN,
            desc = handler.desc,
            callback = function(ev)
                local tb = bufs[by_buf[ev.buf]]
                local thread = tb and tb:thread()
                if thread and not (handler.edits and thread.posting) then
                    handler.fn(tb, thread)
                end
            end,
        })
    end
    api.nvim_create_autocmd("BufWipeout", {
        group = group,
        pattern = PATTERN,
        desc = "parley: thread buffer wiped",
        callback = function(ev)
            local tb = bufs[by_buf[ev.buf]]
            if tb and tb.buf == ev.buf then
                unregister(tb)
            end
        end,
    })
    if not did_subscribe then
        did_subscribe = true
        Threads.on_change(function(event, thread)
            if event == "reloaded" then
                after_reload()
            elseif event == "merged" then
                M.sync(thread)
            elseif event == "sent" then
                M.sync(thread)
                -- Undo would bring the sent or discarded text back as a draft.
                local tb = bufs[key_of(thread)]
                if tb and api.nvim_buf_is_loaded(tb.buf) then
                    require("parley.view.workarounds").clear_undo(tb.buf)
                end
            elseif event == "deleted" then
                M.wipe(thread)
            elseif event == "updated" then
                -- A post started or ended.
                local tb = find(thread)
                local live = tb and tb:thread()
                if live then
                    tb:lock(live)
                end
            end
        end)
    end
end

--- The thread's buffer object, or nil when it has none or its buffer is gone. A buffer that was unloaded, as by
--- `:bdelete`, has lost its text and counts as gone: it is wiped, so a new one can take its name.
---@param thread parley.Thread
---@return parley.ThreadBuf|nil
find = function(thread)
    local tb = bufs[key_of(thread)]
    if tb and not api.nvim_buf_is_loaded(tb.buf) then
        tb:close()
        return nil
    end
    return tb
end

--- The thread's buffer, made on first use.
---@param thread parley.Thread
---@return integer
function M.ensure(thread)
    if not did_setup then
        M.setup()
    end
    local tb = find(thread) or TB.new(Threads.get(thread.rt.dir, thread.id) or thread)
    return tb.buf
end

--- The live thread shown in `buf`, or nil when `buf` is not a thread buffer or its thread is gone.
---@return parley.Thread|nil
function M.thread_of(buf)
    local tb = bufs[by_buf[(buf == nil or buf == 0) and api.nvim_get_current_buf() or buf]]
    return tb and tb:thread() or nil
end

--- Hands the reply in each thread buffer to its thread, as an edit would, when it changed since it last matched the
--- thread's. A reply that has not changed may be behind its thread, and is left alone.
function M.push_all()
    for _, tb in ipairs(vim.tbl_values(bufs)) do
        local thread = api.nvim_buf_is_loaded(tb.buf) and tb:thread()
        if thread and not vim.deep_equal(tb:reply_lines(), tb.matched) then
            tb:push(thread)
        end
    end
end

--- The comment of its thread that line `lnum` of thread buffer `buf` is in, or nil when it is in none, as on the reply.
---@param buf integer
---@param lnum integer 1-based
---@return parley.Comment|nil
function M.comment_at(buf, lnum)
    local tb = bufs[by_buf[buf]]
    local thread = tb and tb:thread()
    if not thread then
        return nil
    end
    local last = 0
    for _, comment in ipairs(thread.comments) do
        last = last + #comment.lines
        if lnum <= last then
            return comment
        end
    end
end

--- 0-based row where the reply starts, or nil when there is no reply or no buffer.
---@return integer|nil
function M.reply_row(thread)
    local tb = find(thread)
    return tb and (tb:reply_pos()) or nil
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
    local tb = find(thread)
    thread = tb and tb:thread()
    if not thread then
        return
    end
    local buf = tb.buf
    local sent = history(thread)
    local reply = thread.reply or (#sent == 0 and { "" } or nil)
    local wanted = vim.list_extend(vim.deepcopy(sent), reply or {})
    local shown = api.nvim_buf_get_lines(buf, 0, -1, false)
    if not vim.deep_equal(shown, wanted) then
        local modified = vim.bo[buf].modified
        -- Undo takes this change back on its own.
        require("parley.view.workarounds").break_undo(buf)
        -- A buffer locked for a post shows its thread too; `lock` below locks it again.
        vim.bo[buf].modifiable = true
        replace(buf, shown, wanted)
        vim.bo[buf].modified = modified
    end
    -- Set even when the text was right: a reply that was sent is the same text, now a comment.
    if reply then
        tb:set_reply_mark(#sent)
    else
        tb:clear_reply_mark()
    end
    tb.matched = tb:reply_lines()
    tb:lock(thread)
    tb:decorate(thread)
    tb:redrawn(thread)
end

-- After the threads are read again: each buffer shows its thread as read, and one whose thread is gone goes.
after_reload = function()
    for _, key in ipairs(vim.tbl_keys(bufs)) do
        local tb = bufs[key]
        local thread = tb and tb:thread()
        if thread then
            M.sync(thread)
        elseif tb then
            tb:close()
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
    local tb = bufs[by_buf[buf]]
    local thread = tb and tb:thread()
    if not thread then
        return "%#" .. Highlights.bar("draft", "a") .. "#" .. BAR
    end
    local row = tb.rows[lnum] or tb.rows[#tb.rows] or { key = "draft", shade = "a" }
    local key = Config.bars == "author" and row.key or thread.kind
    return "%#" .. Highlights.bar(key, row.shade) .. "#" .. BAR
end

function M.wipe(thread)
    local tb = find(thread)
    if tb then
        tb:close()
    end
end

return M
