local highlights = require("parley.view.highlights")
local keys = require("parley.keys")
local render = require("parley.view.render")
local thread_buf = require("parley.view.thread_buf")
local threads = require("parley.threads")
local workarounds = require("parley.view.workarounds")

local M = {}

local api = vim.api
local fn = vim.fn

local signs_ns = api.nvim_create_namespace("parley_signs")

local STATUSCOLUMN = "%{%v:lua.require'parley.view.thread_buf'.bar()%}"

--- One per code window: [win] = { ns, buf, floats = { [id] = float win }, cfg = { [id] = float config },
---     pos = { [id] = { line, off, rows } }, marks = extmark ids, mark_rows = { [extmark id] = { n, above } } }
M.views = {}

local function is_float(win)
    return api.nvim_win_get_config(win).relative ~= ""
end

local function close_floats(view)
    for id, float in pairs(view.floats) do
        if api.nvim_win_is_valid(float) then
            pcall(api.nvim_win_close, float, true)
        end
        view.floats[id] = nil
    end
    view.cfg = {}
end

local function forget(win)
    local view = M.views[win]
    close_floats(view)
    if api.nvim_buf_is_valid(view.buf) then
        api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1)
    end
    M.views[win] = nil
end

local function view_for(win)
    local view = M.views[win]
    local buf = api.nvim_win_get_buf(win)
    if not view then
        view = {
            ns = workarounds.window_namespace(win),
            buf = buf,
            floats = {},
            cfg = {},
            pos = {},
            marks = {},
            mark_rows = {},
        }
        M.views[win] = view
    elseif view.buf ~= buf then
        if api.nvim_buf_is_valid(view.buf) then
            api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1)
        end
        close_floats(view)
        view.pos, view.marks, view.mark_rows, view.buf = {}, {}, {}, buf
    end
    return view
end

local function ensure_float(view, win, thread)
    local float = view.floats[thread.id]
    if float and api.nvim_win_is_valid(float) then
        return float
    end
    float = api.nvim_open_win(thread_buf.ensure(thread), false, {
        relative = "win",
        win = win,
        row = 0,
        col = 0,
        width = 20,
        height = 1,
        style = "minimal",
        border = "none",
        focusable = false,
        zindex = 30,
        hide = true,
        noautocmd = true,
    })
    local options = vim.tbl_extend("force", {
        wrap = true,
        linebreak = true,
        breakindent = true,
        scrolloff = 0,
        sidescrolloff = 0,
        winfixbuf = true,
        statuscolumn = STATUSCOLUMN,
        winhighlight = "Normal:ParleyBody,NormalNC:ParleyBody,NormalFloat:ParleyBody,EndOfBuffer:ParleyBody",
    }, workarounds.float_options())
    for name, value in pairs(options) do
        api.nvim_set_option_value(name, value, { win = float, scope = "local" })
    end
    keys.thread(api.nvim_win_get_buf(float))
    view.floats[thread.id] = float
    view.cfg[thread.id] = nil
    return float
end

-- The kind's label beside a thread's last line, and a bracket along the lines above it when it is about several.
local function mark_gutter(buf)
    api.nvim_buf_clear_namespace(buf, signs_ns, 0, -1)
    for _, thread in ipairs(threads.for_buf(buf)) do
        local first, last = threads.range(buf, thread)
        local k = highlights.kind(thread.kind)
        api.nvim_buf_set_extmark(
            buf,
            signs_ns,
            last - 1,
            0,
            { sign_text = k.label, sign_hl_group = k.sign_hl, priority = 200 }
        )
        for line = first, last - 1 do
            api.nvim_buf_set_extmark(buf, signs_ns, line - 1, 0, {
                sign_text = line == first and "┌" or "│",
                sign_hl_group = k.sign_hl,
                priority = 199,
            })
        end
    end
end

-- The virtual lines under each line of `buf` that has threads, as wide as `win`'s text, opening floats for the
-- open threads and noting where each sits.
local function blocks_for(win, view)
    local by_line, lines = threads.by_line(view.buf)
    local info = fn.getwininfo(win)[1]
    local width = math.max(info.width - info.textoff, 10)
    local blocks, shown = {}, {}
    view.pos = {}
    for _, line in ipairs(lines) do
        local virt = {}
        -- The open thread whose box still needs its bottom edge.
        local open
        for _, thread in ipairs(by_line[line]) do
            local first, last = threads.range(view.buf, thread)
            local outdated = threads.outdated(view.buf, thread)
            if thread.rt.collapsed then
                if open then
                    table.insert(virt, render.footer(open, width))
                    open = nil
                end
                table.insert(virt, render.summary(thread, width, first, last, outdated))
            else
                local float = ensure_float(view, win, thread)
                shown[thread.id] = true
                api.nvim_win_set_config(float, { width = width })
                local rows = api.nvim_win_text_height(float, {}).all
                table.insert(virt, render.header(thread, width, open ~= nil, first, last, outdated))
                view.pos[thread.id] = { line = line, off = #virt, rows = rows }
                for _ = 1, rows do
                    table.insert(virt, { { (" "):rep(width), "ParleyBody" } })
                end
                open = thread
            end
        end
        if open then
            table.insert(virt, render.footer(open, width))
        end
        blocks[line] = virt
    end
    for id, float in pairs(view.floats) do
        if not shown[id] then
            if api.nvim_win_is_valid(float) then
                pcall(api.nvim_win_close, float, true)
            end
            view.floats[id], view.cfg[id] = nil, nil
        end
    end
    return blocks
end

-- Sets the virtual lines of `view`, reusing its extmarks so nothing flickers. Line 0 is above the first line.
local function reserve(view, blocks)
    local lines = vim.tbl_keys(blocks)
    table.sort(lines)
    local ids, mark_rows = {}, {}
    for i, line in ipairs(lines) do
        local virt = blocks[line]
        local above = line == 0
        local id = api.nvim_buf_set_extmark(view.buf, view.ns, math.max(line - 1, 0), 0, {
            id = view.marks[i],
            virt_lines = virt,
            virt_lines_above = above,
        })
        ids[i] = id
        mark_rows[id] = { n = #virt, above = above }
    end
    for i = #lines + 1, #view.marks do
        api.nvim_buf_del_extmark(view.buf, view.ns, view.marks[i])
    end
    view.marks, view.mark_rows = ids, mark_rows
end

--- For every code window of the current tab: opens and sizes the floats, reserves the rows under each thread's
--- last line and the matching blank rows on the other side of a diff, and draws the gutter marks.
function M.update()
    for win in pairs(M.views) do
        if not api.nvim_win_is_valid(win) then
            forget(win)
        end
    end
    -- Listed first, as laying out one window can close floats.
    local wins = vim.tbl_filter(function(win)
        return not is_float(win)
    end, api.nvim_tabpage_list_wins(0))
    local marked, blocks = {}, {}
    for _, win in ipairs(wins) do
        local buf = api.nvim_win_get_buf(win)
        if not marked[buf] then
            marked[buf] = true
            mark_gutter(buf)
            if threads.is_attached(buf) then
                keys.host(buf)
            end
        end
        if M.views[win] or #threads.for_buf(buf) > 0 then
            blocks[win] = blocks_for(win, view_for(win))
        end
    end
    for win, need in pairs(workarounds.spacers(wins, blocks)) do
        if next(need) then
            view_for(win)
            blocks[win] = blocks[win] or {}
            for line, rows in pairs(need) do
                local virt = blocks[win][line] or {}
                for _ = #virt + 1, rows do
                    table.insert(virt, { { "", "Normal" } })
                end
                blocks[win][line] = virt
            end
        end
    end
    for win, wanted in pairs(blocks) do
        reserve(M.views[win], wanted)
    end
end

--- The float showing `thread` in code window `win`, or nil.
---@return integer|nil
function M.float_of(win, thread)
    local view = M.views[win]
    local float = view and view.floats[thread.id]
    return float and api.nvim_win_is_valid(float) and float or nil
end

--- The code window that float `float` belongs to, or nil when it is not one of ours.
---@return integer|nil
function M.host_of(float)
    for win, view in pairs(M.views) do
        for _, f in pairs(view.floats) do
            if f == float then
                return win
            end
        end
    end
    return nil
end

return M
