-- The ways around gaps in Neovim that showing a thread inline runs into. A thread is a float laid over virtual
-- lines reserved for it, and Neovim neither scopes virtual lines to one window nor moves a float with the text.
local M = {}

local api = vim.api
local fn = vim.fn

local CTRL_E, CTRL_Y = "\5", "\25"

--- A namespace whose extmarks show in `win` only, so one buffer in windows of different widths can reserve a
--- different number of rows in each.
---@return integer
function M.window_namespace(win)
    local ns = api.nvim_create_namespace("parley_win_" .. win)
    api.nvim__ns_set(ns, { wins = { win } })
    return ns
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
        rows = rows + api.nvim_win_text_height(float, {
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

local function configure(view, id, float, cfg)
    local old = view.cfg[id]
    if cfg.hide then
        if not (old and old.hide) then
            api.nvim_win_set_config(float, { hide = true })
            view.cfg[id] = cfg
        end
        return
    end
    if old and not old.hide and old.row == cfg.row and old.col == cfg.col and old.width == cfg.width
        and old.height == cfg.height then
        return
    end
    api.nvim_win_set_config(float, cfg)
    view.cfg[id] = cfg
end

--- Lays each float of `view` over the rows reserved for it in code window `win`, and hides those not on screen.
--- `focused`, the float being typed in, is never hidden.
function M.place(win, view, focused)
    local info = fn.getwininfo(win)[1]
    local width = math.max(info.width - info.textoff, 10)
    local starts = {}
    for id, pos in pairs(view.pos) do
        local float = view.floats[id]
        if float and api.nvim_win_is_valid(float) then
            if starts[pos.line] == nil then
                starts[pos.line] = M.group_start(win, pos.line) or false
            end
            local start = starts[pos.line]
            local top = start and start + pos.off
            local bottom = top and math.min(top + pos.rows, info.height)
            if top and top >= 0 and bottom > top then
                configure(view, id, float, {
                    relative = "win",
                    win = win,
                    row = top,
                    col = info.textoff,
                    width = width,
                    height = bottom - top,
                    hide = false,
                })
            elseif float ~= focused then
                configure(view, id, float, { hide = true })
            end
        end
    end
end

return M
