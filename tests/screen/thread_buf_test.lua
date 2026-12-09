local H = require("tests.harness")
local LINES = { "l1", "l2", "l3" }

-- Opens the thread's buffer in a split and returns the child.
local function shown(spec, opts)
    local p = H.project({ ["a.lua"] = LINES })
    H.seed(p, vim.tbl_extend("force", { path = "a.lua", first = 1 }, spec))
    local child = H.child()
    child:parley(p, opts)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:lua([[
        local Threads = require("parley.threads")
        Threads.attach(0)
        require("parley.view.highlights").setup()
        _G.t = Threads.for_buf(0)[1]
        vim.cmd("sbuffer " .. require("parley.view.thread_buf").ensure(_G.t))
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
    ]])
    return child
end
local function lines(child)
    return child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]])
end
local function reply(child)
    child:settle()
    return child:lua([[return _G.t.reply or vim.NIL]])
end
local TWO = { { "Claude", "first" }, { "You", "second" } }

return {
    {
        "the buffer is the comments then the reply, with names drawn beside",
        function()
            local child = shown({ comments = TWO, reply = { "draft" } })
            H.eq(lines(child), { "first", "second", "draft" })
            H.eq(child:lua([[return require("parley.view.thread_buf").reply_row(_G.t)]]), 2)
            child:settle()
            local s = child:screen()
            H.has(s[child:row("first")], "Claude  first")
            H.has(s[child:row("second")], "You  second")
            H.has(s[child:row("draft")], "You (draft)  draft")
        end,
    },
    {
        "a pending comment's name says it is pending, in a colour of its own",
        function()
            local comments = { { "Rhea", "first" }, { "You", "soon", { forge_id = 9, pending = true } } }
            local child = shown({ kind = "review", comments = comments })
            child:settle()
            H.has(child:screen()[child:row("soon")], "You · pending  soon")
            local names = child:lua([[
                local ns = vim.api.nvim_get_namespaces().parley_names
                local marks = vim.api.nvim_buf_get_extmarks(0, ns, { 1, 0 }, { 1, 0 }, { details = true })
                for _, mark in ipairs(marks) do
                    if mark[4].virt_text then
                        return mark[4].virt_text
                    end
                end
            ]])
            H.eq(names, { { "You", "ParleyLabelYou" }, { " · pending", "ParleyPending" }, { "  ", "ParleyLabelYou" } })
            H.eq(child:lua([[return vim.api.nvim_get_hl(0, { name = "ParleyPending" }).link]]), "DiagnosticHint")
        end,
    },
    {
        "insert on a sent comment starts the reply",
        function()
            local child = shown({ comments = TWO })
            child:keys("ihello<Esc>")
            H.eq(lines(child), { "first", "second", "hello" })
            H.eq(reply(child), { "hello" })
        end,
    },
    {
        "insert on a sent comment continues an existing reply at its end",
        function()
            local child = shown({ comments = TWO, reply = { "abc" } })
            child:keys("AX<Esc>")
            H.eq(lines(child), { "first", "second", "abcX" })
        end,
    },
    {
        "the same under a global virtualedit=block",
        function()
            local child = shown({ comments = TWO, reply = { "abc" } })
            child:cmd("set virtualedit=block")
            child:keys("iX<Esc>")
            H.eq(lines(child), { "first", "second", "abcX" })
            H.eq(child:lua([[return vim.o.virtualedit]]), "block")
        end,
    },
    {
        "sent comments are put back when edited",
        function()
            local child = shown({ comments = TWO, reply = { "keep" } })
            child:keys("ddx")
            H.eq(lines(child), { "first", "second", "keep" })
        end,
    },
    {
        "an empty reply goes away on leaving insert mode",
        function()
            local child = shown({ comments = TWO })
            child:keys("i<Esc>")
            H.eq(lines(child), { "first", "second" })
            H.eq(reply(child), vim.NIL)
        end,
    },
    {
        "a thread with no comments keeps its empty reply",
        function()
            local child = shown({ comments = {}, reply = { "" } })
            child:keys("i<Esc>")
            H.eq(lines(child), { "" })
            H.eq(reply(child), { "" })
        end,
    },
    {
        "a multi-line reply is saved as typed",
        function()
            local child = shown({ comments = TWO })
            child:keys("ione<CR>two<Esc>")
            H.eq(reply(child), { "one", "two" })
        end,
    },
    {
        "sync shows a comment added to the thread and keeps the reply",
        function()
            local child = shown({ comments = TWO, reply = { "mine" } })
            child:lua([[
                table.insert(_G.t.comments, { author = "Claude", time = "2026-12-02T17:00:00Z", lines = { "third" } })
                require("parley.view.thread_buf").sync(_G.t)
            ]])
            H.eq(lines(child), { "first", "second", "third", "mine" })
        end,
    },
    {
        "sync shows the reply the thread holds, so a sent reply is not shown twice",
        function()
            local child = shown({ comments = TWO, reply = { "mine" } })
            child:keys("G")
            child:lua([[
                _G.t.reply = nil
                table.insert(_G.t.comments, { author = "You", time = "2026-12-02T17:00:00Z", lines = { "mine" } })
                require("parley.view.thread_buf").sync(_G.t)
            ]])
            H.eq(lines(child), { "first", "second", "mine" })
            H.eq(child:lua([[return require("parley.view.thread_buf").reply_row(_G.t) or vim.NIL]]), vim.NIL)
            H.eq(child:lua([[return vim.api.nvim_win_get_cursor(0)[1] ]]), 3)
        end,
    },
    {
        "deleting the whole reply in normal mode leaves no reply, and a new one can be typed",
        function()
            local child = shown({ comments = TWO, reply = { "gone" } })
            child:keys("Gdd")
            H.eq(lines(child), { "first", "second" })
            H.eq(reply(child), vim.NIL)
            child:keys("ihi<Esc>")
            H.eq(lines(child), { "first", "second", "hi" })
            H.eq(reply(child), { "hi" })
        end,
    },
    {
        "undo brings back a deleted reply",
        function()
            local child = shown({ comments = TWO, reply = { "gone" } })
            child:keys("Gdd")
            H.eq(reply(child), vim.NIL)
            child:keys("u")
            H.eq(lines(child), { "first", "second", "gone" })
            H.eq(reply(child), { "gone" })
            H.eq(child:lua([[return require("parley.view.thread_buf").reply_row(_G.t)]]), 2)
        end,
    },
    {
        "undo brings back a deleted multi-line reply",
        function()
            local child = shown({ comments = TWO, reply = { "r1", "r2" } })
            child:keys("3GdG")
            H.eq(lines(child), { "first", "second" })
            H.eq(reply(child), vim.NIL)
            child:keys("u")
            H.eq(lines(child), { "first", "second", "r1", "r2" })
            H.eq(reply(child), { "r1", "r2" })
            H.eq(child:lua([[return require("parley.view.thread_buf").reply_row(_G.t)]]), 2)
        end,
    },
    {
        "the buffer keeps working after its augroup is cleared and set up again",
        function()
            local child = shown({ comments = TWO })
            child:lua([[
                vim.api.nvim_create_augroup("parley.view.thread_buf", { clear = true })
                require("parley.view.thread_buf").setup()
                require("parley.view.thread_buf").setup()
            ]])
            child:keys("ihi<Esc>")
            H.eq(reply(child), { "hi" })
            child:keys("ggx")
            H.eq(lines(child), { "first", "second", "hi" })
            H.eq(
                child:lua([[
                    return #vim.api.nvim_get_autocmds({ group = "parley.view.thread_buf", event = "BufWriteCmd" })
                ]]),
                1
            )
        end,
    },
    {
        "thread buffer handlers run before the view's after setup is called again",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local child = H.child()
            local first = child:lua(
                [[
                    require("parley").setup({ dir = ... })
                    require("parley").setup({ dir = ... })
                    local first = {}
                    for i, autocmd in ipairs(vim.api.nvim_get_autocmds({ event = "TextChanged" })) do
                        if autocmd.group_name and not first[autocmd.group_name] then
                            first[autocmd.group_name] = i
                        end
                    end
                    return first
                ]],
                p.base
            )
            local thread_buf, view = first["parley.view.thread_buf"], first["parley.view"]
            H.ok(thread_buf and view and thread_buf < view, vim.inspect(first))
        end,
    },
    {
        "creating a thread buffer does not re-create the handlers",
        function()
            local p = H.project({ ["a.lua"] = LINES, ["b.lua"] = LINES })
            H.seed(p, { path = "a.lua", first = 1, comments = TWO })
            local second = H.seed(p, { path = "b.lua", first = 1, comments = TWO })
            local child = H.child()
            child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 20 })]], p.base)
            local function write_id()
                return child:lua([[
                    return vim.api.nvim_get_autocmds({ group = "parley.view.thread_buf", event = "BufWriteCmd" })[1].id
                ]])
            end
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:settle()
            local before = write_id()
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/b.lua"))
            child:settle()
            H.eq(child:lua([[return vim.fn.bufexists("parley://" .. ...)]], second.id), 1)
            H.eq(write_id(), before)
        end,
    },
    {
        "a thread buffer that was unloaded is made again",
        function()
            local child = shown({ comments = TWO, reply = { "abc" } })
            child:lua([[
                local buf = require("parley.view.thread_buf").ensure(_G.t)
                vim.cmd("bdelete! " .. buf)
                _G.old = buf
            ]])
            H.eq(child:lua([[return vim.api.nvim_buf_is_loaded(_G.old)]]), false)
            child:lua([[require("parley.view.thread_buf").push_all()]])
            H.eq(reply(child), { "abc" })
            child:lua([[vim.cmd("sbuffer " .. require("parley.view.thread_buf").ensure(_G.t))]])
            H.eq(lines(child), { "first", "second", "abc" })
            H.eq(child:lua([[return require("parley.view.thread_buf").thread_of(0) == _G.t]]), true)
        end,
    },
    {
        "a reload of the threads is followed by the open buffer",
        function()
            local child = shown({ comments = TWO, reply = { "abc" } })
            child:lua([[
                require("parley.threads").reload()
                _G.t = require("parley.threads").for_buf(vim.fn.bufnr("a.lua"))[1]
            ]])
            H.eq(child:lua([[return require("parley.view.thread_buf").thread_of(0) == _G.t]]), true)
            child:keys("AX<Esc>")
            H.eq(reply(child), { "abcX" })
        end,
    },
    {
        "a reload shows a reply changed on disk, and typing after it keeps that reply",
        function()
            local child = shown({ comments = TWO, reply = { "abc" } })
            local t = child:lua([[return _G.t]])
            local Store = require("parley.store")
            local on_disk = Store.load(t.rt.dir)[1]
            on_disk.reply = { "xyz" }
            assert(Store.save(t.rt.dir, on_disk))
            child:cmd("Parley reload")
            child:settle()
            H.eq(lines(child), { "first", "second", "xyz" })
            child:keys("AX<Esc>")
            child:lua([[_G.t = require("parley.view.thread_buf").thread_of(0)]])
            H.eq(reply(child), { "xyzX" })
            H.eq(Store.load(t.rt.dir)[1].reply, { "xyzX" })
        end,
    },
    {
        "a reload wipes the buffer of a thread whose file is gone",
        function()
            local child = shown({ comments = TWO, reply = { "abc" } })
            local t = child:lua([[return _G.t]])
            H.ok(os.remove(t.rt.dir .. "/" .. t.id .. ".md"))
            child:cmd("Parley reload")
            child:settle()
            H.eq(child:lua([[return vim.fn.bufexists("parley://" .. _G.t.id)]]), 0)
        end,
    },
    {
        "sync changes only the lines that differ, so the cursor stays on its text",
        function()
            for _, comments in ipairs({ {}, TWO }) do
                local child = shown({ comments = comments, reply = { "one", "two", "three" } })
                local row = #comments + 3
                child:lua([[vim.api.nvim_win_set_cursor(0, { ..., 2 })]], row)
                child:lua([[
                    _G.t.reply = { "zero", "one", "two", "three" }
                    require("parley.view.thread_buf").sync(_G.t)
                ]])
                H.eq(child:lua([[return vim.api.nvim_get_current_line()]]), "three")
                H.eq(child:lua([[return vim.api.nvim_win_get_cursor(0)]]), { row + 1, 2 })
                H.eq(child:lua([[return require("parley.view.thread_buf").reply_row(_G.t)]]), #comments)
                child:stop()
            end
        end,
    },
    {
        "on_redraw hears a restore after an edit to a sent comment",
        function()
            local child = shown({ comments = TWO })
            child:lua([[
                _G.heard = {}
                require("parley.view.thread_buf").on_redraw(function(thread, buf)
                    table.insert(_G.heard, { thread.id == _G.t.id, buf == vim.api.nvim_get_current_buf() })
                end)
            ]])
            child:keys("dd")
            H.eq(lines(child), { "first", "second" })
            H.ok(#child:lua([[return _G.heard]]) > 0)
            H.eq(child:lua([[return _G.heard[1] ]]), { true, true })
        end,
    },
    {
        "highlights.setup keeps one ColorScheme handler, also after the group is cleared",
        function()
            local child = H.child()
            H.eq(
                child:lua([[
                    local Highlights = require("parley.view.highlights")
                    local function count()
                        return #vim.api.nvim_get_autocmds({ group = "parley.view.highlights", event = "ColorScheme" })
                    end
                    Highlights.setup()
                    Highlights.setup()
                    local before = count()
                    vim.api.nvim_create_augroup("parley.view.highlights", { clear = true })
                    Highlights.setup()
                    return { before, count() }
                ]]),
                { 1, 1 }
            )
        end,
    },
    {
        "a group the user set before highlights.setup is kept",
        function()
            local child = H.child()
            H.eq(
                child:lua([[
                    vim.api.nvim_set_hl(0, "ParleyMeta", { fg = "#123456" })
                    require("parley.view.highlights").setup()
                    return vim.api.nvim_get_hl(0, { name = "ParleyMeta" })
                ]]),
                { fg = 0x123456 }
            )
        end,
    },
    {
        "the groups follow a new colourscheme",
        function()
            local child = H.child()
            local bgs = child:lua([[
                require("parley.view.highlights").setup()
                local function bgs()
                    return {
                        vim.api.nvim_get_hl(0, { name = "Normal" }).bg,
                        vim.api.nvim_get_hl(0, { name = "ParleyBody" }).bg,
                    }
                end
                local before = bgs()
                vim.cmd.colorscheme("blue")
                return { before, bgs() }
            ]])
            H.eq(bgs[1][1], bgs[1][2])
            H.eq(bgs[2][1], bgs[2][2])
            H.ok(bgs[1][2] ~= bgs[2][2], "the colourscheme should change Normal's background")
        end,
    },
    {
        "the groups follow a change of background under the default colourscheme",
        function()
            local child = H.child()
            local bgs = child:lua([[
                require("parley.view.highlights").setup()
                vim.o.background = vim.o.background == "dark" and "light" or "dark"
                return {
                    vim.api.nvim_get_hl(0, { name = "Normal" }).bg,
                    vim.api.nvim_get_hl(0, { name = "ParleyBody" }).bg,
                }
            ]])
            H.eq(bgs[2], bgs[1])
        end,
    },
    {
        "groups set up during startup follow a background set later in startup",
        function()
            local init = H.tmpdir() .. "/init.lua"
            H.write(init, {
                ("vim.opt.rtp:prepend(%q)"):format(H.root),
                "vim.o.termguicolors = true",
                'require("parley.view.highlights").setup()',
                'vim.o.background = vim.o.background == "dark" and "light" or "dark"',
            })
            local probe = [[
                vim.defer_fn(function()
                    local function bg(name) return vim.api.nvim_get_hl(0, { name = name }).bg end
                    io.stdout:write(tostring(bg("ParleyBody") == bg("Normal")))
                    vim.cmd("qa!")
                end, 100)
            ]]
            local res = vim.system({
                vim.v.progpath,
                "--clean",
                "--headless",
                "-u",
                init,
                "+lua " .. probe:gsub("\n", " "),
            }, { text = true }):wait(10000)
            H.eq(res.stdout, "true")
        end,
    },
    {
        "the groups follow a colourscheme that does not clear, and keep the ones it sets",
        function()
            local rtp = H.tmpdir()
            H.write(rtp .. "/colors/parleytest.lua", {
                "if vim.g.colors_name then",
                '    vim.cmd("hi clear")',
                "end",
                'vim.g.colors_name = "parleytest"',
                'vim.api.nvim_set_hl(0, "Normal", { fg = 0xc0caf5, bg = 0x1a1b26 })',
                'vim.api.nvim_set_hl(0, "ParleyMeta", { fg = 0xabcdef })',
            })
            local child = H.child()
            local got = child:lua(
                [[
                    vim.opt.runtimepath:prepend(...)
                    require("parley.view.highlights").setup()
                    vim.cmd.colorscheme("parleytest")
                    return {
                        vim.api.nvim_get_hl(0, { name = "ParleyBody" }).bg,
                        vim.api.nvim_get_hl(0, { name = "ParleyMeta" }),
                    }
                ]],
                rtp
            )
            H.eq(got[1], 0x1a1b26)
            H.eq(got[2], { fg = 0xabcdef })
        end,
    },
    {
        ":write in a thread saves the reply now",
        function()
            local child = shown({ comments = TWO }, { save_delay_ms = 60000 })
            child:keys("inow<Esc>")
            child:cmd("write")
            local dir = child:lua([[return _G.t.rt.dir]])
            H.eq(require("parley.store").load(dir)[1].reply, { "now" })
            H.eq(child:lua([[return vim.bo.modified]]), false)
        end,
    },
}
