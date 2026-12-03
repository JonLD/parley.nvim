local highlights = require("parley.view.highlights")
local layout = require("parley.view.layout")
local thread_buf = require("parley.view.thread_buf")
local threads = require("parley.threads")
local util = require("parley.util")
local workarounds = require("parley.view.workarounds")

local M = {}

local api = vim.api
local fn = vim.fn

local DESC = "parley: view"

local busy = false
local placing = false
local subscribed = false
-- The first line of each error a refresh has reported.
local failures = {}
-- The thread float last entered, as WinEnter tells it. The current window is no guide: Neovim makes a newly
-- opened float current while its WinNew autocommands run, so a completion menu would look like leaving the thread.
local entered

--- The thread float the cursor is in, or nil.
---@return integer|nil
function M.focused()
    if entered and api.nvim_win_is_valid(entered) and layout.host_of(entered) then
        return entered
    end
    entered = nil
    return nil
end

--- `full`: measure every thread and reserve its rows, then place the floats. Otherwise place the floats only.
--- `scrolled`: the windows that scrolled, as a set, when a scroll is the reason for the refresh.
---@param full? boolean
---@param scrolled? table<integer, true>
function M.refresh(full, scrolled)
    if busy then
        return
    end
    busy = true
    local ok, err = xpcall(function()
        if full then
            layout.update()
        end
        local focused = M.focused()
        local host = focused and layout.host_of(focused)
        if focused then
            workarounds.reveal(focused, host)
        end
        workarounds.sync_diff(host or api.nvim_get_current_win(), scrolled)
        local tab = api.nvim_get_current_tabpage()
        for win, view in pairs(layout.views) do
            if api.nvim_win_is_valid(win) and api.nvim_win_get_tabpage(win) == tab then
                workarounds.place(win, view, focused)
            end
        end
    end, debug.traceback)
    busy = false
    -- Where rows are on screen is only sure once the window has been drawn.
    if full and not placing then
        placing = true
        vim.schedule(function()
            placing = false
            M.refresh(false)
        end)
    end
    -- A refresh runs on most events, so an error is reported the first time only, by its message.
    local message = not ok and err:match("^[^\n]*")
    if message and not failures[message] then
        failures[message] = true
        vim.schedule(function()
            util.error(err)
        end)
    end
end

--- Makes `thread`'s float in the current code window the current window, with the cursor on its "top" or
--- "bottom" edge.
---@param edge "top"|"bottom"
---@return boolean entered false when the thread has no float in that window
function M.enter(thread, edge)
    local win = api.nvim_get_current_win()
    local host = layout.host_of(win) or win
    local view = layout.views[host]
    local float = layout.float_of(host, thread)
    if not float then
        return false
    end
    -- The cursor is set first, so the code window scrolls once, to where it ends up.
    api.nvim_win_call(float, function()
        if edge == "bottom" then
            api.nvim_win_set_cursor(float, { api.nvim_buf_line_count(api.nvim_win_get_buf(float)), 0 })
            -- The last screen row of a wrapped last line.
            vim.cmd("normal! $g0")
        else
            api.nvim_win_set_cursor(float, { 1, 0 })
        end
    end)
    -- The float being typed in is never hidden. Forgetting its config makes the next placing set all of it.
    api.nvim_win_set_config(float, { hide = false })
    view.cfg[thread.id] = nil
    api.nvim_set_current_win(float)
    entered = float
    M.refresh(false)
    return true
end

--- From a thread: back to its code window, with the cursor on `line`.
function M.leave(line)
    local host = layout.host_of(api.nvim_get_current_win())
    if not host then
        return
    end
    vim.cmd("stopinsert")
    api.nvim_set_current_win(host)
    entered = nil
    local col = api.nvim_win_get_cursor(host)[2]
    line = math.max(1, math.min(line, api.nvim_buf_line_count(api.nvim_win_get_buf(host))))
    api.nvim_win_set_cursor(host, { line, col })
    M.refresh(false)
end

--- Scrolls code window `win` so the whole box under `line` shows when it fits, never scrolling `line` itself past
--- the window's 'scrolloff' margin at the top.
function M.show_block(win, line)
    local view = layout.views[win]
    local start = view and workarounds.group_start(win, line)
    if not start then
        return
    end
    local rows = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(view.buf, view.ns, { line - 1, 0 }, { line - 1, -1 }, {})) do
        local reserved = view.mark_rows[mark[1]]
        if reserved and not reserved.above then
            rows = rows + reserved.n
        end
    end
    local over = start + rows - fn.getwininfo(win)[1].height
    local margin = api.nvim_get_option_value("scrolloff", { win = win })
    workarounds.scroll(win, math.max(math.min(over, start - 1 - margin), 0))
end

-- A float that belongs to something else, such as a completion menu.
local function foreign_float(win)
    return api.nvim_win_is_valid(win) and api.nvim_win_get_config(win).relative ~= "" and not layout.host_of(win)
end

-- Other plugins' floats come and go on every keystroke; none of them changes where a thread sits.
local WINDOW_EVENTS = { WinNew = true, WinEnter = true, BufWinEnter = true }

local FULL_OPTIONS = { "wrap", "number", "relativenumber", "signcolumn", "foldcolumn", "statuscolumn", "diff" }

local function on(group, events, full, opts)
    opts = opts or {}
    opts.group = group
    opts.desc = DESC
    opts.callback = function(ev)
        if WINDOW_EVENTS[ev.event] and foreign_float(api.nvim_get_current_win()) then
            return
        end
        local scrolled
        if ev.event == "WinScrolled" then
            scrolled = {}
            for key in pairs(vim.v.event) do
                local win = tonumber(key)
                if win then
                    scrolled[win] = true
                end
            end
        end
        M.refresh(full, scrolled)
    end
    api.nvim_create_autocmd(events, opts)
end

--- Highlights, the autocommands that keep threads drawn, and redrawing when a thread changes. Safe to call again.
function M.setup()
    -- The thread buffers' own handlers come first, so a thread is back in shape before it is measured.
    thread_buf.setup()
    highlights.setup()

    local group = api.nvim_create_augroup("Parley", { clear = false })
    for _, autocmd in ipairs(api.nvim_get_autocmds({ group = group })) do
        if autocmd.desc == DESC then
            api.nvim_del_autocmd(autocmd.id)
        end
    end
    -- Created before the autocommands that refresh, so they see the new focus.
    api.nvim_create_autocmd("WinEnter", {
        group = group,
        desc = DESC,
        callback = function()
            local win = api.nvim_get_current_win()
            entered = layout.host_of(win) and win or nil
        end,
    })
    on(group, { "WinScrolled", "CursorMoved", "CursorMovedI" }, false)
    on(group, {
        "WinResized",
        "VimResized",
        "BufWinEnter",
        "WinEnter",
        "WinNew",
        "TabEnter",
        "TextChanged",
        "TextChangedI",
        "DiffUpdated",
    }, true)
    on(group, "OptionSet", true, { pattern = FULL_OPTIONS })
    api.nvim_create_autocmd("WinClosed", {
        group = group,
        desc = DESC,
        callback = function(ev)
            local closing = tonumber(ev.match)
            if closing and foreign_float(closing) then
                return
            end
            vim.schedule(function()
                M.refresh(true)
            end)
        end,
    })

    if not subscribed then
        subscribed = true
        threads.on_change(function()
            M.refresh(true)
        end)
        thread_buf.on_redraw(function()
            M.refresh(true)
        end)
        workarounds.on_textoff_change(function()
            M.refresh(true)
        end)
    end
end

return M
