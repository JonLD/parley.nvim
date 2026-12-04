local CodeWin = require("parley.view.code_win")
local Highlights = require("parley.view.highlights")
local Layout = require("parley.view.layout")
local ThreadBuf = require("parley.view.thread_buf")
local Threads = require("parley.threads")
local Util = require("parley.util")
local Workarounds = require("parley.view.workarounds")

local M = {}

local api = vim.api
local fn = vim.fn

local DESC = "parley: view"

local busy = false
local placing = false
local did_subscribe = false
-- The first line of each error a refresh has reported.
local failures = {}
-- The thread float last entered, as WinEnter tells it. The current window is no guide: Neovim makes a newly
-- opened float current while its WinNew autocommands run, so a completion menu would look like leaving the thread.
local entered

--- The thread float the cursor is in, or nil.
---@return integer|nil
function M.focused()
    if entered and api.nvim_win_is_valid(entered) and CodeWin.of_float(entered) then
        return entered
    end
    entered = nil
    return nil
end

--- `full`: measure every thread and reserve its rows, then place the floats. Otherwise place the floats only, unless
--- a code window's text changed since it was measured.
--- `scrolled`: the windows that scrolled, as a set, when a scroll is the reason for the refresh.
---@param full? boolean
---@param scrolled? table<integer, true>
function M.refresh(full, scrolled)
    if busy then
        return
    end
    busy = true
    local ok, err = xpcall(function()
        if not full then
            for _, code_win in pairs(CodeWin.all()) do
                if code_win:stale() then
                    full = true
                    break
                end
            end
        end
        if full then
            Layout.update()
        end
        local focused = M.focused()
        local code_win = focused and CodeWin.of_float(focused)
        if code_win then
            Workarounds.reveal(focused, code_win)
        end
        Workarounds.sync_diff(code_win and code_win.win or api.nvim_get_current_win(), scrolled)
        local tab = api.nvim_get_current_tabpage()
        for win, each in pairs(CodeWin.all()) do
            if api.nvim_win_is_valid(win) and api.nvim_win_get_tabpage(win) == tab then
                Workarounds.place(each, focused)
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
            Util.error(err)
        end)
    end
end

--- Makes `thread`'s float in the current code window the current window, with the cursor on its "top" or
--- "bottom" edge.
---@param edge "top"|"bottom"
---@return boolean entered false when the thread has no float in that window
function M.enter(thread, edge)
    local win = api.nvim_get_current_win()
    local code_win = CodeWin.of_float(win) or CodeWin.get(win)
    local float = code_win and code_win:float(thread)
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
    code_win:forget_config(thread.id)
    api.nvim_set_current_win(float)
    entered = float
    M.refresh(false)
    return true
end

--- From a thread: back to its code window, with the cursor on `line`.
function M.leave(line)
    local code_win = CodeWin.of_float(api.nvim_get_current_win())
    if not code_win then
        return
    end
    local host = code_win.win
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
    local code_win = CodeWin.get(win)
    local start = code_win and Workarounds.group_start(win, line)
    if not start then
        return
    end
    local over = start + code_win:rows_below(line) - fn.getwininfo(win)[1].height
    local margin = api.nvim_get_option_value("scrolloff", { win = win })
    Workarounds.scroll(win, math.max(math.min(over, start - 1 - margin), 0))
end

-- A float that belongs to something else, such as a completion menu.
local function foreign_float(win)
    return api.nvim_win_is_valid(win) and api.nvim_win_get_config(win).relative ~= "" and not CodeWin.of_float(win)
end

-- Other plugins' floats come and go on every keystroke; none of them changes where a thread sits.
local WINDOW_EVENTS = { WinNew = true, WinEnter = true, BufWinEnter = true }

local FULL_OPTIONS =
    { "wrap", "number", "relativenumber", "signcolumn", "foldcolumn", "statuscolumn", "diff", "textwidth" }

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
    ThreadBuf.setup()
    Highlights.setup()

    local group = api.nvim_create_augroup("parley.view", { clear = true })
    -- Created before the autocommands that refresh, so they see the new focus and the thread's marks cleared.
    api.nvim_create_autocmd("WinEnter", {
        group = group,
        desc = DESC,
        callback = function()
            local win = api.nvim_get_current_win()
            entered = CodeWin.of_float(win) and win or nil
            local thread = entered and ThreadBuf.thread_of(api.nvim_win_get_buf(win))
            if thread then
                Threads.seen(thread)
            end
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

    if not did_subscribe then
        did_subscribe = true
        Threads.on_change(function(event, thread)
            -- An answer that comes in while the cursor is in its thread is read as it arrives. Clearing the mark
            -- emits "updated", which refreshes.
            local focused = event == "merged" and M.focused()
            if focused and ThreadBuf.thread_of(api.nvim_win_get_buf(focused)) == thread and Threads.read(thread) then
                return
            end
            M.refresh(true)
        end)
        ThreadBuf.on_redraw(function()
            M.refresh(true)
        end)
        Workarounds.on_textoff_change(function()
            M.refresh(true)
        end)
    end
end

return M
