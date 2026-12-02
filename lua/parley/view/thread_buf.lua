local config = require("parley.config")
local highlights = require("parley.view.highlights")
local threads = require("parley.threads")

local M = {}

local api = vim.api

local BAR = "│ "
local DRAFT_LABEL = "You (draft)"

-- Where the reply starts.
local reply_ns = api.nvim_create_namespace("parley_reply")
-- Names and shades.
local names_ns = api.nvim_create_namespace("parley_names")

-- thread id -> { thread = parley.Thread, buf = integer, mark = extmark id|nil,
--     rows = { [lnum] = { key = author key, shade = "a"|"b" } } }
local views = {}
-- buf -> thread id
local by_buf = {}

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

--- Row and column (0-based) where the reply starts, or nil when there is no reply.
local function reply_pos(view)
    if not view.mark then
        return nil
    end
    local pos = api.nvim_buf_get_extmark_by_id(view.buf, reply_ns, view.mark, {})
    return pos[1], pos[2]
end

local function set_reply_mark(view, row)
    view.mark = api.nvim_buf_set_extmark(view.buf, reply_ns, row, 0, { id = view.mark, right_gravity = false })
end

local function clear_reply_mark(view)
    if view.mark then
        api.nvim_buf_del_extmark(view.buf, reply_ns, view.mark)
        view.mark = nil
    end
end

--- The reply's lines as they are in the buffer, or nil when there is none.
local function reply_lines(view)
    local row, col = reply_pos(view)
    if not row then
        return nil
    end
    local lines = api.nvim_buf_get_lines(view.buf, row, -1, false)
    if lines[1] then
        lines[1] = lines[1]:sub(col + 1)
    end
    return lines
end

-- Names are virtual text, so the buffer holds nothing but what people wrote.
local function decorate(view)
    local buf = view.buf
    api.nvim_buf_clear_namespace(buf, names_ns, 0, -1)
    view.rows = {}
    local function block(label, key, shade, first, last)
        api.nvim_buf_set_extmark(buf, names_ns, first, 0, {
            virt_text = { { label .. "  ", "ParleyLabel" .. key } },
            virt_text_pos = "inline",
            hl_mode = "combine",
            right_gravity = false,
        })
        for row = first, last do
            api.nvim_buf_set_extmark(buf, names_ns, row, 0, { line_hl_group = "ParleyShade" .. shade })
            view.rows[row + 1] = { key = key, shade = shade }
        end
    end
    local row = 0
    for i, comment in ipairs(view.thread.comments) do
        local shade = i % 2 == 1 and "a" or "b"
        block(comment.author, highlights.author_key(comment.author), shade, row, row + #comment.lines - 1)
        row = row + #comment.lines
    end
    local reply = reply_pos(view)
    if reply then
        local shade = #view.thread.comments % 2 == 0 and "a" or "b"
        block(DRAFT_LABEL, "draft", shade, reply, api.nvim_buf_line_count(buf) - 1)
    end
end

--- Hands the reply in the buffer to the thread when it differs from what the thread holds.
local function push(view)
    local lines = reply_lines(view)
    if not vim.deep_equal(lines, view.thread.reply) then
        threads.set_reply(view.thread, lines)
    end
end

-- Puts the sent comments back if an edit touched them, keeping whatever has been typed as the reply.
local function protect(view)
    local sent = history(view.thread)
    local lines = api.nvim_buf_get_lines(view.buf, 0, -1, false)
    local row, col = reply_pos(view)
    local intact = (row or #lines) == #sent and (col or 0) == 0
    for i = 1, intact and #sent or 0 do
        if lines[i] ~= sent[i] then
            intact = false
            break
        end
    end
    if intact then
        return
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
    decorate(view)
end

-- Insert mode always means "write my reply": start one if there is none, and move to its end when the cursor is
-- on a sent comment.
local function to_reply(view)
    protect(view)
    local win = api.nvim_get_current_win()
    local row = reply_pos(view)
    local on_reply = row and api.nvim_win_get_cursor(win)[1] - 1 >= row
    if not row then
        row = #history(view.thread)
        api.nvim_buf_set_lines(view.buf, row, row, false, { "" })
        set_reply_mark(view, row)
        decorate(view)
    end
    push(view)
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
local function drop_empty_reply(view)
    local row = reply_pos(view)
    if not row or #view.thread.comments == 0 or not is_blank(reply_lines(view)) then
        return
    end
    api.nvim_buf_set_lines(view.buf, row, -1, false, {})
    clear_reply_mark(view)
    decorate(view)
    push(view)
end

local function forget(id)
    local view = views[id]
    if view then
        by_buf[view.buf] = nil
        views[id] = nil
    end
end

local function listen(view)
    local group = api.nvim_create_augroup("Parley", { clear = false })
    local buf = view.buf
    local function on(event, fn)
        api.nvim_create_autocmd(event, {
            group = group,
            buffer = buf,
            callback = function()
                local current = views[by_buf[buf]]
                if current then
                    fn(current)
                end
            end,
        })
    end
    on({ "TextChanged", "TextChangedI" }, function(v)
        protect(v)
        decorate(v)
        push(v)
    end)
    on("InsertEnter", to_reply)
    on("InsertLeave", drop_empty_reply)
    on("BufWriteCmd", function(v)
        push(v)
        threads.flush()
        vim.bo[v.buf].modified = false
    end)
    api.nvim_create_autocmd("BufWipeout", {
        group = group,
        buffer = buf,
        callback = function()
            local id = by_buf[buf]
            if id then
                forget(id)
            end
        end,
    })
end

---@return integer|nil
local function valid_buf(thread)
    local view = views[thread.id]
    if view and api.nvim_buf_is_valid(view.buf) then
        return view.buf
    end
    if view then
        forget(thread.id)
    end
end

--- The thread's buffer, made on first use.
---@param thread parley.Thread
---@return integer
function M.ensure(thread)
    local existing = valid_buf(thread)
    if existing then
        return existing
    end
    local buf = api.nvim_create_buf(false, true)
    local view = { thread = thread, buf = buf, rows = {} }
    views[thread.id] = view
    by_buf[buf] = thread.id
    api.nvim_buf_set_name(buf, "parley://" .. thread.id)

    local sent = history(thread)
    local reply = thread.reply or (#sent == 0 and { "" } or nil)
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.list_extend(vim.deepcopy(sent), reply or {}))
    if reply then
        set_reply_mark(view, #sent)
    end
    decorate(view)

    vim.bo[buf].buftype = "acwrite"
    vim.bo[buf].filetype = "markdown"
    vim.bo[buf].modified = false
    listen(view)
    return buf
end

---@return parley.Thread|nil
function M.thread_of(buf)
    local id = by_buf[(buf == nil or buf == 0) and api.nvim_get_current_buf() or buf]
    return id and views[id].thread or nil
end

--- 0-based row where the reply starts, or nil when there is no reply or no buffer.
---@return integer|nil
function M.reply_row(thread)
    local view = valid_buf(thread) and views[thread.id]
    return view and (reply_pos(view)) or nil
end

--- Rebuilds the sent comments from `thread`, keeping the reply as it is in the buffer.
function M.sync(thread)
    if not valid_buf(thread) then
        return
    end
    local view = views[thread.id]
    view.thread = thread
    local buf = view.buf
    local sent = history(thread)
    local row = reply_pos(view)
    local current = api.nvim_buf_get_lines(buf, 0, row or -1, false)
    if not vim.deep_equal(current, sent) then
        local modified = vim.bo[buf].modified
        if row then
            -- Only the comments are replaced, so a cursor in the reply stays where it is in the text.
            api.nvim_buf_set_lines(buf, 0, row, false, sent)
            set_reply_mark(view, #sent)
        elseif #sent == 0 then
            api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
            set_reply_mark(view, 0)
        else
            api.nvim_buf_set_lines(buf, 0, -1, false, sent)
        end
        vim.bo[buf].modified = modified
    end
    decorate(view)
end

--- The 'statuscolumn' text for line `lnum` of `buf`: the bar in the kind's or the author's colour.
---@param buf integer|nil defaults to the current buffer
---@param lnum integer|nil defaults to v:lnum
---@return string
function M.bar(buf, lnum)
    buf = (buf == nil or buf == 0) and api.nvim_get_current_buf() or buf
    lnum = lnum or vim.v.lnum
    local id = by_buf[buf]
    local view = id and views[id]
    if not view then
        return "%#ParleyBardrafta#" .. BAR
    end
    local row = view.rows[lnum] or view.rows[#view.rows] or { key = "draft", shade = "a" }
    local key = config.get().bars == "author" and row.key or view.thread.kind
    return "%#ParleyBar" .. key .. row.shade .. "#" .. BAR
end

function M.wipe(thread)
    local buf = valid_buf(thread)
    forget(thread.id)
    if buf then
        pcall(api.nvim_buf_delete, buf, { force = true })
    end
end

return M
