local H = require("tests.harness")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end
local TWO = { { "Claude", "first" }, { "You", "second" } }
local function open(specs)
    local p = H.project({ ["a.lua"] = numbered(60) })
    for _, spec in ipairs(specs) do
        H.seed(p, vim.tbl_extend("force", { path = "a.lua" }, spec))
    end
    local child = H.child()
    child:parley(p)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:lua([[
        require("parley.view").setup()
        require("parley.threads").attach(0)
        require("parley.view").refresh(true)
    ]])
    child:settle()
    return child
end
local function where(child)
    return child:lua([[
        return { vim.api.nvim_buf_get_name(0):match("^parley://") and "thread" or "code",
            vim.api.nvim_win_get_cursor(0)[1] }
    ]])
end

return {
    {
        "j walks into a thread, through it and out below; k walks back",
        function()
            local child = open({ { first = 3, comments = TWO } })
            child:keys("jj")
            H.eq(where(child), { "code", 3 })
            child:keys("j")
            H.eq(where(child), { "thread", 1 })
            child:keys("j")
            H.eq(where(child), { "thread", 2 })
            child:keys("j")
            H.eq(where(child), { "code", 4 })
            child:keys("k")
            H.eq(where(child), { "thread", 2 })
            child:keys("kk")
            H.eq(where(child), { "code", 3 })
        end,
    },
    {
        "with a count j is the plain motion",
        function()
            local child = open({ { first = 3, comments = TWO } })
            child:keys("jj3j")
            H.eq(where(child), { "code", 6 })
        end,
    },
    {
        "j passes from one thread to the next in a box",
        function()
            local child = open({ { first = 3, comments = TWO }, { first = 3, comments = { { "Sam", "third" } } } })
            child:keys("jjjjj")
            H.eq(where(child), { "thread", 1 })
            H.eq(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), { "third" })
            child:keys("j")
            H.eq(where(child), { "code", 4 })
        end,
    },
    {
        "a folded thread is stepped over",
        function()
            local child = open({ { first = 3, comments = TWO, resolved = true } })
            child:keys("jjj")
            H.eq(where(child), { "code", 4 })
        end,
    },
    {
        "typing a reply grows the box and pushes the code down",
        function()
            local child = open({ { first = 3, comments = TWO } })
            H.eq(child:row("line 4"), 8)
            child:keys("jjjione<CR>two<Esc>")
            child:settle()
            H.eq(child:row("line 4"), 10)
            H.has(child:screen()[7], "You (draft)  one")
        end,
    },
    {
        "a float from something else does not take the focus away",
        function()
            local child = open({ { first = 3, comments = TWO } })
            child:keys("jjjiab")
            child:lua([[
                _G.thread_win = vim.api.nvim_get_current_win()
                vim.api.nvim_create_autocmd("WinNew", {
                    once = true,
                    callback = function()
                        _G.focused_in_winnew = require("parley.view").focused()
                    end,
                })
                local b = vim.api.nvim_create_buf(false, true)
                _G.other = vim.api.nvim_open_win(b, false,
                    { relative = "editor", row = 15, col = 5, width = 10, height = 2 })
            ]])
            child:keys("cd")
            child:lua([[vim.api.nvim_win_close(_G.other, true)]])
            child:keys("ef<Esc>")
            H.eq(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), { "first", "second", "abcdef" })
            H.ok(child:lua([[return require("parley.view").focused() == vim.api.nvim_get_current_win()]]))
            H.eq(child:lua([[return _G.focused_in_winnew]]), child:lua([[return _G.thread_win]]))
        end,
    },
    {
        "a thread scrolled half off the top is clipped, with no marker",
        function()
            local long = ("word "):rep(60):sub(1, -2)
            local child = open({ { first = 3, comments = { { "Claude", long } } } })
            child:keys_builtin("<C-e><C-e><C-e><C-e><C-e><C-e>")
            child:settle()
            local s = child:screen()
            H.has(s[1], "│ ")
            H.has(s[1], "word")
            H.ok(not s[1]:find("Claude", 1, true), "the first row of the comment should be scrolled off")
            H.ok(not s[1]:find("<<<", 1, true))
            H.ok(not table.concat(s, "\n"):find("line 3", 1, true))
            H.eq(child:row("╰──") + 1, child:row("line 4"))
        end,
    },
    {
        "a thread at the bottom does not draw over the status line",
        function()
            local child = open({ { first = 21, comments = TWO } })
            -- A config may hide the status line, which this test is about.
            child:cmd("set laststatus=2")
            child:settle()
            local s = child:screen()
            H.has(s[21], "line 21")
            H.has(s[22], "╭─ AI")
            H.has(s[23], "a.lua")
            H.ok(not s[23]:find("Claude", 1, true))
        end,
    },
    {
        "with no status line, a thread at the bottom does not draw over the command line",
        function()
            local child = open({ { first = 21, comments = TWO } })
            child:cmd("set laststatus=0 cmdheight=1")
            child:settle()
            local s = child:screen()
            local last = child:lua([[return vim.o.lines]])
            H.has(s[last - 2], "╭─ AI")
            H.has(s[last - 1], "Claude  first")
            H.ok(not s[last]:find("You", 1, true), "the thread drew on the command line: " .. s[last])
            H.ok(not s[last]:find("│", 1, true), "the thread drew on the command line: " .. s[last])
        end,
    },
    {
        "walking down into a thread below the window scrolls it into view",
        function()
            local child = open({ { first = 22, comments = TWO } })
            child:keys("22Gj")
            child:settle()
            H.eq(where(child), { "thread", 1 })
            H.ok(child:row("Claude  first") ~= nil)
        end,
    },
    {
        "j still steps into a thread after the buffer is deleted and edited again",
        function()
            local child = open({ { first = 3, comments = TWO } })
            local path = child:lua([[return vim.api.nvim_buf_get_name(0)]])
            child:cmd("bdelete")
            child:cmd("edit " .. vim.fn.fnameescape(path))
            child:lua([[
                require("parley.threads").attach(0)
                require("parley.view").refresh(true)
            ]])
            child:settle()
            child:keys("jjj")
            H.eq(where(child), { "thread", 1 })
        end,
    },
}
