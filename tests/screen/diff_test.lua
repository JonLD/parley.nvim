local H = require("tests.harness")

local function numbered(n, changed)
    local out = {}
    for i = 1, n do
        out[i] = (changed and changed[i]) or ("line " .. i)
    end
    return out
end
local TWO = { { "Claude", "first" }, { "You", "second" } }

-- Left window: old.lua. Right window: a.lua with the thread (or threads, given a list). Both in diff mode.
local function open(thread_line, left_lines, right_lines)
    local p = H.project({ ["a.lua"] = right_lines or numbered(60), ["old.lua"] = left_lines or numbered(60) })
    for _, line in ipairs(type(thread_line) == "table" and thread_line or { thread_line }) do
        H.seed(p, { path = "a.lua", first = line, comments = TWO })
    end
    local child = H.child()
    child:parley(p)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/old.lua"))
    child:cmd("diffthis")
    child:cmd("rightbelow vsplit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:cmd("diffthis")
    -- Diff mode folds unchanged text, which would hide the thread.
    child:cmd("windo setlocal nofoldenable")
    child:lua([[
        require("parley.view").setup()
        require("parley.threads").attach(0)
        require("parley.view").refresh(true)
    ]])
    child:settle()
    return child
end
-- True when every screen row showing "line N" shows it twice: once per side.
local function aligned(child)
    for _, row in ipairs(child:screen()) do
        local n = row:match("line (%d+)")
        if n then
            local _, count = row:gsub("line " .. n .. "%f[%D]", "")
            if count ~= 2 then
                return false, row
            end
        end
    end
    return true
end

return {
    {
        "the side without the thread gets blank rows",
        function()
            local child = open(5)
            H.ok(aligned(child))
            H.ok(child:row("line 6") > 6)
        end,
    },
    {
        "still aligned after scrolling through the thread, one row at a time",
        function()
            local child = open(5)
            for _ = 1, 8 do
                child:keys_builtin("<C-e>")
                child:settle(30)
                H.ok(aligned(child))
            end
        end,
    },
    {
        "still aligned when scrolling from the other window",
        function()
            local child = open(5)
            child:cmd("wincmd h")
            for _ = 1, 8 do
                child:keys_builtin("<C-e>")
                child:settle(30)
                H.ok(aligned(child))
            end
        end,
    },
    {
        "aligned when the left side has extra lines above the thread",
        function()
            local left = numbered(60)
            table.insert(left, 3, "only on the left")
            table.insert(left, 3, "also only on the left")
            local child = open(10, left)
            H.ok(aligned(child))
        end,
    },
    {
        "folding the thread takes the blank rows away again",
        function()
            local child = open(5)
            child:lua([[
                local Threads = require("parley.threads")
                Threads.set_resolved(Threads.for_buf(0)[1], true)
            ]])
            child:settle()
            H.ok(aligned(child))
            H.eq(child:row("line 6"), 7)
        end,
    },
    {
        "aligned below two threads in one added hunk",
        function()
            local left = numbered(60)
            for _ = 5, 7 do
                table.remove(left, 5)
            end
            local right = numbered(60, { [5] = "added 5", [6] = "added 6", [7] = "added 7" })
            local child = open({ 5, 7 }, left, right)
            H.ok(aligned(child))
            H.ok(child:row("line 8") ~= nil)
        end,
    },
    {
        "scrolling the window that is not current moves both sides",
        function()
            local child = open(5)
            for _ = 1, 3 do
                -- The mouse wheel over the left window, while the right one is current.
                child:lua([[vim.api.nvim_input_mouse("wheel", "down", "", 0, 4, 10)]])
                child:settle(30)
                H.ok(aligned(child))
            end
            H.eq(child:lua([[return vim.fn.winnr()]]), 2)
            H.ok(child:lua([[return vim.fn.line("w0", vim.fn.win_getid(1))]]) > 1)
            H.ok(child:lua([[return vim.fn.line("w0", vim.fn.win_getid(2))]]) > 1)
        end,
    },
    {
        "CTRL-E keeps going past a wrapped line the other side cannot match row for row",
        function()
            local right = numbered(60, { [10] = "line 10 " .. ("x"):rep(150) })
            local child = open(5, nil, right)
            child:cmd("windo setlocal wrap")
            child:cmd("wincmd h")
            -- The cursor on the bottom row stays where it is while the window scrolls.
            child:keys_builtin("L")
            child:settle()
            local tops = {}
            for i = 1, 20 do
                child:keys_builtin("<C-e>")
                child:settle(30)
                tops[i] = child:lua([[return vim.fn.line("w0")]])
            end
            H.eq(child:lua([[return vim.fn.winnr()]]), 1)
            H.ok(tops[20] > tops[16], "the left window stopped: " .. table.concat(tops, " "))
        end,
    },
    {
        "the mouse wheel over the other window moves it one row per notch, through the thread and past it",
        function()
            local right = numbered(60, { [10] = "line 10 " .. ("x"):rep(150) })
            local child = open(5, nil, right)
            child:cmd("windo setlocal wrap")
            child:cmd("set mousescroll=ver:1")
            -- The right window is current, with its cursor on the bottom row so scrolling does not move it.
            child:keys_builtin("L")
            child:settle()
            local rows, tops = {}, {}
            for i = 1, 20 do
                child:lua([[vim.api.nvim_input_mouse("wheel", "down", "", 0, 4, 10)]])
                child:settle(30)
                local state = child:lua([[
                    local win = vim.fn.win_getid(1)
                    local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
                    local row = view.topline - 1
                    local through = vim.api.nvim_win_text_height(win, { start_row = 0, end_row = row }).all
                    local top = vim.api.nvim_win_text_height(win, { start_row = row, end_row = row })
                    return { through - (top.all - top.fill) - view.topfill, view.topline }
                ]])
                rows[i], tops[i] = state[1], state[2]
            end
            local expected = {}
            for i = 1, 20 do
                expected[i] = i
            end
            H.eq(rows, expected, "rows off the top of the left window, tops " .. table.concat(tops, " "))
            H.ok(tops[20] > 15)
            H.eq(child:lua([[return vim.fn.winnr()]]), 2)
            H.ok(child:lua([[return vim.fn.line("w0")]]) > 10)
        end,
    },
}
