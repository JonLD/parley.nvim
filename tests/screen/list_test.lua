local H = require("tests.harness")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end
-- snacks.nvim, for :Parley list's picker; its test is skipped without it.
local SNACKS = vim.env.PARLEY_TEST_SNACKS or (vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
local have_snacks = vim.fn.isdirectory(SNACKS) == 1
if vim.env.PARLEY_TEST_SNACKS and not have_snacks then
    error("PARLEY_TEST_SNACKS is not a folder: " .. SNACKS)
end

--- A child on a project of a.lua and b.lua with the threads of `specs` seeded in it, a.lua open, every notification
--- kept in _G.notes.
local function open(specs, opts)
    local p = H.project({ ["a.lua"] = numbered(40), ["b.lua"] = numbered(40) })
    for _, spec in ipairs(specs) do
        H.seed(p, spec)
    end
    local child = H.child(opts)
    child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 20 })]], p.base)
    H.map_action_keys(child)
    child:lua([[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
    ]])
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:settle()
    return child, p
end

--- Makes snacks unrequirable in `child`, whatever config it runs, and keeps what `vim.ui.select` is asked in
--- _G.asked: each item's line as the list shows it, its prompt, and `_G.asked.pick(n)` to choose item `n`.
local function without_snacks(child)
    child:lua([[
        package.loaded.snacks = nil
        package.preload.snacks = function()
            error("no snacks")
        end
        vim.ui.select = function(items, opts, on_choice)
            _G.asked = {
                prompt = opts.prompt,
                lines = vim.tbl_map(opts.format_item, items),
                pick = function(n)
                    on_choice(items[n], n)
                end,
            }
        end
    ]])
end

--- The current window's file name, its cursor line, and whether it is a thread float.
local function at(child)
    return child:lua([[
        local win = vim.api.nvim_get_current_win()
        return {
            vim.fs.basename(vim.api.nvim_buf_get_name(0)),
            vim.api.nvim_win_get_cursor(win)[1],
            require("parley.view.code_win").of_float(win) ~= nil,
        }
    ]])
end

return {
    {
        ":Parley list opens a snacks picker of the folder's threads; typing filters, <CR> goes to the one chosen"
            .. (have_snacks and "" or " (skipped: no snacks)"),
        function()
            if not have_snacks then
                return
            end
            local child = open({
                { path = "a.lua", first = 3, comments = { { "Claude", "about a" } } },
                { path = "b.lua", first = 30, comments = { { "Claude", "about b" } } },
            }, { columns = 140, lines = 30 })
            child:lua([[vim.opt.rtp:prepend(...)]], SNACKS)
            child:cmd("Parley list")
            H.ok(
                vim.wait(5000, function()
                    return child:row("AI b.lua:30  you and Claude  Claude: about b") ~= nil
                end, 50),
                "no picker"
            )
            H.ok(child:row("AI a.lua:3  you and Claude  Claude: about a"), "no item of a.lua")
            child:keys("b.lua")
            child:settle(200)
            H.eq(child:row("AI a.lua:3"), nil)
            H.ok(child:row("AI b.lua:30"), "the item of b.lua was filtered out by its file")
            -- "file:line", as an item shows it, filters by the file, as snacks' file pickers do.
            child:keys(":30")
            child:settle(200)
            H.eq(child:row("AI a.lua:3"), nil)
            H.ok(child:row("AI b.lua:30"), "the item of b.lua was filtered out by its file and line")
            -- Landing is parley's, not snacks' jump to the item's file and position.
            child:lua([[
                local View = require("parley.view")
                local show_block = View.show_block
                _G.shown = {}
                View.show_block = function(win, line)
                    table.insert(_G.shown, line)
                    return show_block(win, line)
                end
            ]])
            child:keys("<CR>")
            H.ok(
                vim.wait(5000, function()
                    return at(child)[1] == "b.lua"
                end, 50),
                "b.lua was not opened"
            )
            child:settle(200)
            H.eq(at(child), { "b.lua", 30, false })
            H.eq(child:lua([[return _G.shown]]), { 30 })
            H.ok(child:row("about b"), "the thread does not show")
            H.eq(child:row("AI b.lua:30"), nil)
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "from inside a thread, :Parley list ai lists the AI threads and goes to the one chosen in a buffer already open",
        function()
            local child, p = open({
                { path = "a.lua", first = 3, comments = { { "Claude", "about a" } } },
                { path = "b.lua", first = 12, comments = { { "Claude", "about b" } } },
                { path = "b.lua", first = 20, kind = "review", reply = { "a draft" } },
            })
            without_snacks(child)
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/b.lua"))
            local b = child:lua([[return vim.api.nvim_get_current_buf()]])
            child:cmd("buffer #")
            child:keys("]rj")
            H.eq(at(child)[3], true)
            child:keys(":Parley list ai<CR>")
            child:settle()
            H.eq(child:lua([[return { _G.asked.prompt, _G.asked.lines }]]), {
                "AI threads",
                {
                    "AI a.lua:3  you and Claude  Claude: about a",
                    "AI b.lua:12  you and Claude  Claude: about b",
                },
            })
            child:lua([[_G.asked.pick(2)]])
            child:settle()
            H.eq(at(child), { "b.lua", 12, false })
            H.eq(child:lua([[return vim.api.nvim_get_current_buf()]]), b)
            H.ok(child:row("about b"), "the thread does not show")
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "a pick leaves a jump to go back to: in the same buffer, in a window already showing the thread, and to a file",
        function()
            local child, p = open({
                { path = "a.lua", first = 35, comments = { { "Claude", "far down a" } } },
                { path = "b.lua", first = 12, comments = { { "Claude", "about b" } } },
            })
            without_snacks(child)
            child:cmd("clearjumps")
            child:cmd("normal! 20j")
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(at(child), { "a.lua", 35, false })
            child:keys("<C-o>")
            child:settle()
            H.eq(at(child), { "a.lua", 21, false })

            -- A split already showing b.lua is gone to, and its own jumps go back.
            child:cmd("split " .. vim.fn.fnameescape(p.root .. "/b.lua"))
            local split = child:lua([[return vim.api.nvim_get_current_win()]])
            child:cmd("clearjumps")
            child:cmd("normal! 30j")
            child:cmd("wincmd p")
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(2)]])
            child:settle()
            H.eq(child:lua([[return vim.api.nvim_get_current_win()]]), split)
            H.eq(at(child), { "b.lua", 12, false })
            child:keys("<C-o>")
            child:settle()
            H.eq(at(child), { "b.lua", 31, false })

            -- A file opened in the code window: back to where the cursor was before.
            child:cmd("only")
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:cmd("clearjumps")
            child:cmd("normal! gg5j")
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(2)]])
            child:settle()
            H.eq(at(child), { "b.lua", 12, false })
            child:keys("<C-o>")
            child:settle()
            H.eq(at(child), { "a.lua", 6, false })
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "the list goes to the code window it was opened from, or to the current one once that is closed",
        function()
            local child = open({ { path = "b.lua", first = 12, comments = { { "Claude", "about b" } } } })
            without_snacks(child)
            local code = child:lua([[return vim.api.nvim_get_current_win()]])
            child:cmd("Parley list")
            child:cmd("new")
            local other = child:lua([[return vim.api.nvim_get_current_win()]])
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(child:lua([[return vim.api.nvim_get_current_win()]]), code)
            H.eq(at(child), { "b.lua", 12, false })
            H.eq(child:lua([[return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))]], other), "")

            child:cmd("edit #")
            child:cmd("Parley list")
            child:cmd("wincmd p")
            child:lua([[vim.api.nvim_win_close(..., true)]], code)
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(child:lua([[return vim.api.nvim_get_current_win()]]), other)
            H.eq(at(child), { "b.lua", 12, false })
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "a code window whose buffer is fixed opens the thread's file in a new tab page, and moves in its own",
        function()
            local child = open({
                { path = "a.lua", first = 8, comments = { { "Claude", "about a" } } },
                { path = "b.lua", first = 12, comments = { { "Claude", "about b" } } },
            })
            without_snacks(child)
            child:lua([[vim.wo.winfixbuf = true]])
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(at(child), { "a.lua", 8, false })
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(2)]])
            child:settle()
            H.eq(at(child), { "b.lua", 12, false })
            H.eq(child:lua([[return { vim.fn.tabpagenr("$"), vim.fn.tabpagenr() }]]), { 2, 2 })
            H.eq(
                child:lua(
                    [[return vim.fs.basename(vim.api.nvim_buf_get_name(vim.fn.winbufnr(vim.fn.win_getid(1, 1))))]]
                ),
                "a.lua"
            )
            H.ok(child:row("about b"), "the thread does not show")
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        ":Parley list lists a thread with no code line to go to, and choosing it says why and stays",
        function()
            local child = open({
                { path = "gone.lua", first = 2, text = numbered(5), comments = { { "You", "lost" } } },
                { path = "b.lua", first = 6, side = "old", comments = { { "You", "old" } } },
            })
            without_snacks(child)
            child:cmd("Parley list")
            H.eq(child:lua([[return { _G.asked.prompt, _G.asked.lines }]]), {
                "Threads",
                {
                    "AI b.lua:6  you and Claude · old side  You: old",
                    "AI gone.lua:2  you and Claude · file missing  You: lost",
                },
            })
            child:lua([[_G.asked.pick(1)]])
            child:lua([[_G.asked.pick(2)]])
            -- A thread deleted while the list was open.
            child:lua([[
                local Threads = require("parley.threads")
                local dir = require("parley.pane").of(0).dir
                for _, thread in ipairs(Threads.all(dir)) do
                    if thread.path == "b.lua" then
                        Threads.delete(thread)
                    end
                end
                _G.asked.pick(1)
            ]])
            child:settle()
            H.eq(at(child), { "a.lua", 1, false })
            H.eq(child:lua([[return _G.notes]]), {
                {
                    "parley: this thread is on the old side of a diff of b.lua: open the diff to see it",
                    vim.log.levels.WARN,
                },
                { "parley: gone.lua is not in this checkout", vim.log.levels.WARN },
                { "parley: this thread was deleted after the list was made", vim.log.levels.WARN },
            })
        end,
    },
    {
        "a thread whose commit is missing is gone to on the line it was saved on, saying why, and says so once open",
        function()
            local commit = ("0"):rep(40)
            local child = open({
                {
                    path = "b.lua",
                    first = 8,
                    base = { commit = commit, path = "b.lua" },
                    comments = { { "You", "x" } },
                },
            })
            without_snacks(child)
            child:cmd("Parley list")
            H.eq(child:lua([[return _G.asked.lines]]), { "AI b.lua:8  you and Claude  You: x" })
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(at(child), { "b.lua", 8, false })
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: this thread is not shown in b.lua: commit not in this repo", vim.log.levels.WARN },
            })
            child:cmd("Parley list")
            H.eq(
                child:lua([[return _G.asked.lines]]),
                { "AI b.lua:8  you and Claude · commit not in this repo  You: x" }
            )
        end,
    },
    {
        ":Parley list takes ai or review, completes them, says when there are none, and refuses anything else",
        function()
            local child = open({ { path = "a.lua", first = 3, comments = { { "Claude", "about a" } } } })
            without_snacks(child)
            H.eq(child:lua([[return vim.fn.getcompletion("Parley list ", "cmdline")]]), { "ai", "review" })
            H.ok(vim.tbl_contains(child:lua([[return vim.fn.getcompletion("Parley l", "cmdline")]]), "list"))
            child:cmd("Parley list review")
            child:cmd("Parley list all")
            child:lua([[require("parley").list("gl")]])
            H.eq(child:lua([[return { _G.asked or false, _G.notes }]]), {
                false,
                {
                    { "parley: no review threads", vim.log.levels.INFO },
                    {
                        'parley: unknown argument "all", use :Parley list, :Parley list ai or :Parley list review',
                        vim.log.levels.ERROR,
                    },
                    { 'parley: unknown kind "gl", use one of: ai, review', vim.log.levels.ERROR },
                },
            })
        end,
    },
}
