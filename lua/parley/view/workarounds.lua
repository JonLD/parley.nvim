-- The ways around gaps in Neovim that showing a thread inline runs into. A thread is a float laid over virtual
-- lines reserved for it, and Neovim neither scopes virtual lines to one window nor moves a float with the text.
local thread_buf = require("parley.view.thread_buf")
local threads = require("parley.threads")
local util = require("parley.util")

local M = {}

local api = vim.api
local fn = vim.fn

local CTRL_E, CTRL_Y = "\5", "\25"

-- Required when used: layout requires this module.
local function layout()
    return require("parley.view.layout")
end

--- Window options a thread float needs because of how Neovim treats floats.
---@return table<string, any>
function M.float_options()
    return {
        -- A new window copies the current window's options, so anything a diff window sets is switched off again.
        diff = false,
        scrollbind = false,
        cursorbind = false,
        foldenable = false,
        -- A clipped float is scrolled by screen rows, which a long wrapped line needs.
        smoothscroll = true,
        -- A float clipped part-way through a wrapped line marks the cut with "<<<" unless 'listchars' has a
        -- 'precedes' character, which takes the place of the row's first visible character. A no-break space
        -- shows a blank there instead of the mark.
        list = true,
        listchars = "tab:  ,precedes:\194\160",
    }
end

--- A namespace whose extmarks show in `win` only, so one buffer in windows of different widths can reserve a
--- different number of rows in each. Neovim offers this only as the experimental `nvim__ns_set`; without it the
--- namespace shows in every window, which is reported once.
---@return integer
function M.window_namespace(win)
    local ns = api.nvim_create_namespace("parley_win_" .. win)
    if api.nvim__ns_set then
        api.nvim__ns_set(ns, { wins = { win } })
    else
        util.error_once(
            "this Neovim has no nvim__ns_set, so a buffer shown in two windows of different widths may draw threads wrong"
        )
    end
    return ns
end

--- From an InsertEnter autocommand: puts the cursor of `win` at line `lnum`, byte column `col` (0-based), which may be
--- just after the line's text, and keeps it there as insert mode starts.
function M.insert_at(win, lnum, col)
    -- Insert mode has not started yet, so Neovim would pull the cursor back onto the last character. A
    -- window-local 'virtualedit' lets it sit after the text. Emptying the local value hands back to the global
    -- setting without Neovim checking the cursor again, which any other value would.
    vim.wo[win].virtualedit = "onemore"
    api.nvim_win_set_cursor(win, { lnum, col })
    vim.wo[win].virtualedit = ""
    -- Neovim puts the cursor back after InsertEnter unless v:char is set.
    vim.v.char = "x"
end

--- Window-relative row (0-based, can be negative) where the rows reserved under `line` start, or nil when none of
--- them can be on screen.
---@return integer|nil
function M.group_start(win, line)
    local closed = api.nvim_win_call(win, function()
        return fn.foldclosed(line)
    end)
    if closed ~= -1 then
        return nil
    end
    local info = fn.getwininfo(win)[1]
    local pos = fn.screenpos(win, line, 1)
    if pos.row > 0 then
        local h = api.nvim_win_text_height(win, { start_row = line - 1, end_row = line - 1 })
        return pos.row - (info.winrow + info.winbar) + h.all - h.fill
    end
    -- The line is off the top, but some of the rows under it may still show as filler above the next line.
    local view = api.nvim_win_call(win, fn.winsaveview)
    if view.topline == line + 1 and view.topfill > 0 then
        local h = api.nvim_win_text_height(win, { start_row = line, end_row = line })
        return view.topfill - h.fill
    end
    return nil
end

--- Screen rows of a float's text scrolled off the top of the float.
---@return integer
function M.float_skip(float)
    local view = api.nvim_win_call(float, fn.winsaveview)
    local rows = 0
    if view.topline > 1 then
        rows = api.nvim_win_text_height(float, { start_row = 0, end_row = view.topline - 2 }).all
    end
    if (view.skipcol or 0) > 0 then
        rows = rows
            + api.nvim_win_text_height(float, {
                start_row = view.topline - 1,
                end_row = view.topline - 1,
                end_vcol = view.skipcol,
            }).all
    end
    return rows
end

--- Scrolls `win` down by `rows` screen rows, or up when `rows` is negative.
function M.scroll(win, rows)
    if rows == 0 then
        return
    end
    api.nvim_win_call(win, function()
        vim.cmd("normal! " .. math.abs(rows) .. (rows > 0 and CTRL_E or CTRL_Y))
    end)
end

-- Diff windows: Neovim lines the two sides up by buffer line and diff filler only, so rows reserved on one side
-- need blank rows on the other, and the scroll of the two sides has to be matched by screen rows.

-- Rows of ours drawn before the text of `line` in code window `win`.
local function ours_before(win, line)
    local view = layout().views[win]
    if not view or view.buf ~= api.nvim_win_get_buf(win) then
        return 0
    end
    local total = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(view.buf, view.ns, 0, -1, {})) do
        local rows = view.mark_rows[mark[1]]
        if rows and (rows.above or mark[2] + 1 < line) then
            total = total + rows.n
        end
    end
    return total
end

-- Screen rows from the top of the buffer through the text of `line`, counting diff filler but not our rows.
local function rows_through(win, line)
    return api.nvim_win_text_height(win, { start_row = 0, end_row = line - 1 }).all - ours_before(win, line)
end

-- The last line of `dst` whose text ends at or above the row where the text of `line` ends in `src`, or 0 when
-- there is none.
local function counterpart(src, line, dst)
    local target = rows_through(src, line)
    local lo, hi, best = 1, api.nvim_buf_line_count(api.nvim_win_get_buf(dst)), 0
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        if rows_through(dst, mid) <= target then
            best = mid
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    return best
end

--- For the diff windows among `wins`, the code windows of one tab: how many blank rows each needs under which of
--- its lines to match the virtual lines in `blocks` ([win] = { [line] = virtual lines }) of its peers. Line 0 is
--- above the first line.
---@param wins integer[]
---@param blocks table<integer, table<integer, table>>
---@return table<integer, table<integer, integer>>
function M.spacers(wins, blocks)
    local need = {}
    for _, win in ipairs(wins) do
        if blocks[win] and vim.wo[win].diff then
            for _, peer in ipairs(wins) do
                if peer ~= win and vim.wo[peer].diff then
                    -- Lines of one side that the other side has no lines for, such as an added hunk, share a
                    -- counterpart, which has to hold the rows of all of them.
                    local rows = {}
                    for line, virt in pairs(blocks[win]) do
                        local at = counterpart(win, line, peer)
                        rows[at] = (rows[at] or 0) + #virt
                    end
                    need[peer] = need[peer] or {}
                    for at, n in pairs(rows) do
                        need[peer][at] = math.max(need[peer][at] or 0, n)
                    end
                end
            end
        end
    end
    return need
end

-- Screen rows of the buffer scrolled off above the window's top edge.
local function rows_above_top(win)
    local view = api.nvim_win_call(win, fn.winsaveview)
    local through = api.nvim_win_text_height(win, { start_row = 0, end_row = view.topline - 1 }).all
    local top = api.nvim_win_text_height(win, { start_row = view.topline - 1, end_row = view.topline - 1 })
    return through - (top.all - top.fill) - view.topfill
end

local function set_rows_above_top(win, target)
    local lo, hi = 1, api.nvim_buf_line_count(api.nvim_win_get_buf(win))
    local topline = hi
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        if api.nvim_win_text_height(win, { start_row = 0, end_row = mid - 1 }).all > target then
            topline = mid
            hi = mid - 1
        else
            lo = mid + 1
        end
    end
    local through = api.nvim_win_text_height(win, { start_row = 0, end_row = topline - 1 }).all
    local top = api.nvim_win_text_height(win, { start_row = topline - 1, end_row = topline - 1 })
    local topfill = math.max(0, math.min(top.fill, through - (top.all - top.fill) - target))
    api.nvim_win_call(win, function()
        fn.winrestview({ topline = topline, topfill = topfill })
    end)
end

-- Moves the cursor of `win` onto the lines it shows, within 'scrolloff', as scrolling with CTRL-E does. Otherwise
-- the next redraw scrolls the window back to the cursor.
local function cursor_into_view(win)
    local view = api.nvim_win_call(win, fn.winsaveview)
    local height = api.nvim_win_get_height(win)
    local count = api.nvim_buf_line_count(api.nvim_win_get_buf(win))
    local top = api.nvim_win_text_height(win, { start_row = view.topline - 1, end_row = view.topline - 1 })
    local hidden = top.fill - view.topfill
    -- The last line whose text ends inside the window.
    local lo, hi, bottom = view.topline, count, view.topline
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local rows = api.nvim_win_text_height(win, { start_row = view.topline - 1, end_row = mid - 1 }).all
        if rows - hidden <= height then
            bottom = mid
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    local margin = math.min(api.nvim_get_option_value("scrolloff", { win = win }), math.floor((height - 1) / 2))
    local first = view.topline == 1 and 1 or math.min(view.topline + margin, bottom)
    local last = bottom == count and count or math.max(bottom - margin, first)
    local lnum = math.max(first, math.min(view.lnum, last))
    if lnum ~= view.lnum then
        api.nvim_win_call(win, function()
            fn.winrestview({ lnum = lnum, topline = view.topline, topfill = view.topfill })
        end)
    end
end

-- The scroll `sync_diff` last gave each peer, by window. A window still showing it was scrolled by `sync_diff`,
-- which cannot always match a target exactly (a wrapped line scrolls as a whole), so it is no guide to where the
-- user wants to be.
local synced = {}

local function top_of(win)
    local view = api.nvim_win_call(win, fn.winsaveview)
    return { topline = view.topline, topfill = view.topfill, buf = api.nvim_win_get_buf(win) }
end

-- Forgets what `sync_diff` gave windows that have closed, show another buffer, have left diff mode, or have been
-- scrolled since.
local function forget_synced()
    for w, top in pairs(synced) do
        if not api.nvim_win_is_valid(w) or not vim.wo[w].diff or not vim.deep_equal(top, top_of(w)) then
            synced[w] = nil
        end
    end
end

-- The window whose scroll its diff peers are matched to: `win` when it is among `scrolled`, the windows that
-- scrolled (nil when not known), otherwise a diff window that scrolled. Windows scrolled by `sync_diff` do not count.
local function reference(win, scrolled)
    if not scrolled then
        return win
    end
    local other
    for w in pairs(scrolled) do
        if api.nvim_win_is_valid(w) and not synced[w] then
            if w == win then
                return win
            end
            if not other and api.nvim_win_get_config(w).relative == "" and vim.wo[w].diff then
                other = w
            end
        end
    end
    return other or win
end

--- Scrolls the diff peers of a window, the other diff windows of its tab, so as many screen rows are off their top
--- edge as are off its. The window is `win`, the current one, or when `scrolled` (the windows that scrolled, as a
--- set) does not hold it, a diff window that the user scrolled.
---@param scrolled? table<integer, true>
function M.sync_diff(win, scrolled)
    forget_synced()
    win = reference(win, scrolled)
    if not vim.wo[win].diff then
        return
    end
    synced[win] = nil
    local views = layout().views
    local current = api.nvim_get_current_win()
    local target
    for _, peer in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win))) do
        if
            peer ~= win
            and api.nvim_win_get_config(peer).relative == ""
            and vim.wo[peer].diff
            and (views[peer] or views[win])
        then
            target = target or rows_above_top(win)
            if rows_above_top(peer) ~= target then
                set_rows_above_top(peer, target)
                cursor_into_view(peer)
                synced[peer] = top_of(peer)
                -- At the end of the next command 'scrollbind' would answer this scroll of the current window by
                -- moving its peers to the matching buffer line, undoing the match and whatever the user scrolled.
                -- Setting the option takes the current position as the one it has already answered.
                if peer == current and vim.wo[peer].scrollbind then
                    vim.cmd("noautocmd setlocal scrollbind")
                end
            end
        end
    end
end

local function configure(view, id, float, cfg)
    local old = view.cfg[id]
    if cfg.hide then
        if not (old and old.hide) then
            api.nvim_win_set_config(float, { hide = true })
            view.cfg[id] = cfg
        end
        return
    end
    if
        old
        and not old.hide
        and old.row == cfg.row
        and old.col == cfg.col
        and old.width == cfg.width
        and old.height == cfg.height
    then
        return
    end
    api.nvim_win_set_config(float, cfg)
    view.cfg[id] = cfg
end

--- Lays each float of `view` over the part of the rows reserved for it that is on screen in code window `win`,
--- and hides those with none on screen. `focused`, the float being typed in, is never hidden.
function M.place(win, view, focused)
    local info = fn.getwininfo(win)[1]
    local width = math.max(info.width - info.textoff, 10)
    view.textoff = info.textoff
    local starts = {}
    for id, pos in pairs(view.pos) do
        local float = view.floats[id]
        if float and api.nvim_win_is_valid(float) then
            if starts[pos.line] == nil then
                starts[pos.line] = M.group_start(win, pos.line) or false
            end
            local start = starts[pos.line]
            local top = start and math.max(start + pos.off, 0)
            local bottom = start and math.min(start + pos.off + pos.rows, info.height)
            if start and bottom > top then
                configure(view, id, float, {
                    relative = "win",
                    win = win,
                    row = top,
                    col = info.textoff,
                    width = width,
                    height = bottom - top,
                    hide = false,
                })
                -- Scrolling by the difference only leaves the cursor alone unless it would leave the float, and in
                -- the float being typed in the cursor stays where it was.
                local cursor = api.nvim_win_get_cursor(float)
                M.scroll(float, top - (start + pos.off) - M.float_skip(float))
                if float == focused and not vim.deep_equal(cursor, api.nvim_win_get_cursor(float)) then
                    api.nvim_win_set_cursor(float, cursor)
                end
            elseif float ~= focused then
                configure(view, id, float, { hide = true })
            end
        end
    end
end

--- Calls `on_change` soon after a redraw that left a code window's text starting at another column than its floats
--- were placed at. A 'statuscolumn' can change width as it is drawn, which no event tells of.
function M.on_textoff_change(on_change)
    local queued = false
    api.nvim_set_decoration_provider(api.nvim_create_namespace("parley_textoff"), {
        on_end = function()
            if queued then
                return
            end
            for win, view in pairs(layout().views) do
                if view.textoff and api.nvim_win_is_valid(win) and fn.getwininfo(win)[1].textoff ~= view.textoff then
                    queued = true
                    vim.schedule(function()
                        queued = false
                        on_change()
                    end)
                    return
                end
            end
        end,
    })
end

--- Scrolls code window `host` so the cursor in its thread float `float` is on screen, and the edge of the box too
--- when the cursor is on the thread's first or last row.
function M.reveal(float, host)
    local view = layout().views[host]
    local thread = thread_buf.thread_of(api.nvim_win_get_buf(float))
    local pos = view and thread and view.pos[thread.id]
    if not pos then
        return
    end
    local row_in_body = M.float_skip(float) + api.nvim_win_call(float, fn.winline) - 1
    -- A scroll can change how many filler rows show, so check again after each.
    for _ = 1, 3 do
        local start = M.group_start(host, pos.line)
        if not start then
            api.nvim_win_set_cursor(host, { pos.line, 0 })
            api.nvim_win_call(host, function()
                vim.cmd("normal! zt")
            end)
        else
            local row = start + pos.off + row_in_body
            local above = row_in_body == 0 and 1 or 0
            local below = row_in_body == pos.rows - 1 and 1 or 0
            local last = fn.getwininfo(host)[1].height - 1
            if row + below > last then
                M.scroll(host, row + below - last)
            elseif row - above < 0 then
                M.scroll(host, row - above)
            else
                break
            end
        end
    end
end

-- Stepping: `down` and `up` move into a thread's float and out of it as if its rows were lines of the code.

-- The open threads under line `line` of `buf`, in the order they are drawn.
local function open_at(buf, line)
    local out = {}
    for _, thread in ipairs(threads.by_line(buf)[line] or {}) do
        if not thread.rt.collapsed then
            table.insert(out, thread)
        end
    end
    return out
end

-- The plain motion: by screen row, or by line when a count is given.
local function plain(motion)
    return vim.v.count == 0 and "g" .. motion or motion
end

-- Which screen row of its line the cursor is on, and how many rows that line takes.
local function row_in_line()
    local win, line = api.nvim_get_current_win(), fn.line(".")
    local total = api.nvim_win_text_height(win, { start_row = line - 1, end_row = line - 1 })
    local upto = api.nvim_win_text_height(win, {
        start_row = line - 1,
        end_row = line - 1,
        end_vcol = math.max(fn.virtcol("."), 1),
    })
    return math.max(upto.all - upto.fill, 1), math.max(total.all - total.fill, 1)
end

-- An expression map may not change windows, so it hands the step over as a command.
local function enter_cmd(line, index, edge)
    return ("<Cmd>lua require('parley.view.workarounds').enter_open(%d, %d, '%s')<CR>"):format(line, index, edge)
end

local function leave_cmd(line)
    return ("<Cmd>lua require('parley.view').leave(%d)<CR>"):format(line)
end

--- Enters the `index`th open thread under line `line` of the current code window, at edge "top" or "bottom".
function M.enter_open(line, index, edge)
    local win = api.nvim_get_current_win()
    local host = layout().host_of(win) or win
    local thread = open_at(api.nvim_win_get_buf(host), line)[index]
    if thread then
        require("parley.view").enter(thread, edge)
    end
end

-- The open threads under `line` that have a float in the current window, or nil.
local function shown_at(line)
    if fn.foldclosed(line) ~= -1 then
        return nil
    end
    local group = open_at(api.nvim_get_current_buf(), line)
    if #group == 0 or not layout().float_of(api.nvim_get_current_win(), group[1]) then
        return nil
    end
    return group
end

--- The expression for the `down` key in a code buffer.
function M.host_down()
    local line = fn.line(".")
    if vim.v.count == 0 then
        local row, rows = row_in_line()
        if row == rows and shown_at(line) then
            return enter_cmd(line, 1, "top")
        end
    end
    return plain("j")
end

--- The expression for the `up` key in a code buffer.
function M.host_up()
    local line = fn.line(".")
    if vim.v.count == 0 and line > 1 and row_in_line() == 1 then
        local group = shown_at(line - 1)
        if group then
            return enter_cmd(line - 1, #group, "bottom")
        end
    end
    return plain("k")
end

--- The expression for the `down` ("j") or `up` ("k") key in a thread buffer.
---@param motion "j"|"k"
function M.thread_step(motion)
    if vim.v.count ~= 0 then
        return motion
    end
    local thread = thread_buf.thread_of(api.nvim_get_current_buf())
    local host = layout().host_of(api.nvim_get_current_win())
    if not (thread and host) then
        return plain(motion)
    end
    local buf = api.nvim_win_get_buf(host)
    local _, line = threads.range(buf, thread)
    if not line then
        return plain(motion)
    end
    local group = open_at(buf, line)
    local index
    for i, other in ipairs(group) do
        if other.id == thread.id then
            index = i
        end
    end
    local row, rows = row_in_line()
    if motion == "j" and fn.line(".") == fn.line("$") and row == rows then
        if index and group[index + 1] then
            return enter_cmd(line, index + 1, "top")
        end
        if line < api.nvim_buf_line_count(buf) then
            return leave_cmd(line + 1)
        end
        return ""
    end
    if motion == "k" and fn.line(".") == 1 and row == 1 then
        if index and group[index - 1] then
            return enter_cmd(line, index - 1, "bottom")
        end
        return leave_cmd(line)
    end
    return plain(motion)
end

return M
