local CodeWin = require("parley.view.code_win")
local Highlights = require("parley.view.highlights")
local Keys = require("parley.keys")
local Render = require("parley.view.render")
local Threads = require("parley.threads")
local Workarounds = require("parley.view.workarounds")

local M = {}

local api = vim.api

local signs_ns = api.nvim_create_namespace("parley_signs")

local function is_float(win)
    return api.nvim_win_get_config(win).relative ~= ""
end

-- The thread's label beside its last line, and a bracket along the lines above it when it is about several.
local function mark_gutter(buf)
    api.nvim_buf_clear_namespace(buf, signs_ns, 0, -1)
    for _, thread in ipairs(Threads.for_buf(buf)) do
        local first, last = Threads.range(buf, thread)
        local k = Highlights.kind(thread.kind)
        api.nvim_buf_set_extmark(
            buf,
            signs_ns,
            last - 1,
            0,
            { sign_text = Render.label(thread), sign_hl_group = k.sign_hl, priority = 200 }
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

--- For every code window of the current tab: opens and sizes the floats, reserves the rows under each thread's
--- last line and the matching blank rows on the other side of a diff, and draws the gutter marks.
function M.update()
    CodeWin.sweep()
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
            if Threads.is_attached(buf) then
                Keys.host(buf)
            end
        end
        if CodeWin.get(win) or #Threads.for_buf(buf) > 0 then
            blocks[win] = CodeWin.ensure(win):blocks()
        end
    end
    for win, need in pairs(Workarounds.spacers(wins, blocks)) do
        if next(need) then
            CodeWin.ensure(win)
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
        CodeWin.get(win):reserve(wanted)
    end
end

return M
