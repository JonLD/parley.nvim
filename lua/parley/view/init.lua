local highlights = require("parley.view.highlights")
local layout = require("parley.view.layout")
local thread_buf = require("parley.view.thread_buf")
local threads = require("parley.threads")
local workarounds = require("parley.view.workarounds")

local M = {}

local api = vim.api

local DESC = "parley: view"

local busy = false
local placing = false
local subscribed = false

--- The thread float the cursor is in, or nil.
---@return integer|nil
function M.focused()
    local win = api.nvim_get_current_win()
    return layout.host_of(win) and win or nil
end

--- `full`: measure every thread and reserve its rows, then place the floats. Otherwise place the floats only.
function M.refresh(full)
    if busy then
        return
    end
    busy = true
    local ok, err = xpcall(function()
        if full then
            layout.update()
        end
        local focused = M.focused()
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
    if not ok then
        vim.schedule(function()
            vim.notify("parley: " .. err, vim.log.levels.ERROR)
        end)
    end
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
        M.refresh(full)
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
    on(group, { "WinScrolled", "CursorMoved", "CursorMovedI" }, false)
    on(group, { "WinResized", "VimResized", "BufWinEnter", "WinEnter", "WinNew", "TabEnter", "TextChanged",
        "TextChangedI", "DiffUpdated" }, true)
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
    end
end

return M
