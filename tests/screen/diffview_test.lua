local H = require("tests.harness")
local Store = require("parley.store")

local DIFFVIEW = vim.env.PARLEY_TEST_DIFFVIEW or (vim.fn.stdpath("data") .. "/lazy/diffview.nvim")
local have = vim.fn.isdirectory(DIFFVIEW) == 1
if vim.env.PARLEY_TEST_DIFFVIEW and not have then
    error("PARLEY_TEST_DIFFVIEW is not a folder: " .. DIFFVIEW)
end

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end
local TWO = { { "Claude", "first" }, { "You", "second" } }

-- A repo with two commits of a.lua and one uncommitted change on top.
local function project()
    local p = H.project({ ["a.lua"] = numbered(40) })
    local second = numbered(40)
    second[20] = "line 20 in the second commit"
    H.write(p.root .. "/a.lua", second)
    H.git(
        p.root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "-c",
        "commit.gpgsign=false",
        "commit",
        "-q",
        "-am",
        "second"
    )
    local working = vim.deepcopy(second)
    working[30] = "line 30 in the working tree"
    H.write(p.root .. "/a.lua", working)
    return p
end
-- A child with diffview and parley set up, in the repo's folder.
local function start(p, opts)
    local child = H.child(vim.tbl_extend("force", { columns = 160 }, opts or {}))
    child:lua(
        [[
            local diffview, opts = ...
            vim.opt.rtp:prepend(diffview)
            -- The runtime path is set after startup, so diffview's plugin file, which makes its commands, is
            -- sourced here.
            vim.cmd("runtime plugin/diffview.lua")
            require("diffview").setup({ use_icons = false })
            require("parley").setup(opts)
        ]],
        DIFFVIEW,
        { dir = p.base, save_delay_ms = 20 }
    )
    H.map_action_keys(child)
    child:cmd("cd " .. vim.fn.fnameescape(p.root))
    return child
end
-- { old = bufnr, new = bufnr } for the two diff panes of the current tab.
local function panes(child)
    return child:lua([[
        local out = {}
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            local pane = vim.wo[win].diff and require("parley.pane").of(buf)
            if pane and pane.path == "a.lua" then
                out[pane.side] = buf
            end
        end
        return out
    ]])
end
-- The diff windows of the current tab whose buffers are attached to their threads.
local function attached(child)
    return child:lua([[
        local n = 0
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if vim.wo[win].diff and require("parley.threads").is_attached(vim.api.nvim_win_get_buf(win)) then
                n = n + 1
            end
        end
        return n
    ]])
end
-- Runs a diffview command and waits until `wants` (2 by default) of its panes are attached: diffview fills its
-- layout in steps, and how long that takes depends on the machine.
local function diffview(child, command, wants)
    child:cmd(command)
    vim.wait(10000, function()
        return attached(child) >= (wants or 2)
    end, 100)
    child:settle()
end
local function open(p, args, wants)
    local child = start(p)
    diffview(child, "DiffviewOpen " .. (args or ""), wants)
    return child
end
local function focus(child, buf)
    child:lua(
        [[
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                if vim.api.nvim_win_get_buf(win) == ... then
                    vim.api.nvim_set_current_win(win)
                end
            end
        ]],
        buf
    )
end
local function count(child, text)
    local n = 0
    for _, row in ipairs(child:screen()) do
        local _, c = row:gsub(vim.pesc(text), "")
        n = n + c
    end
    return n
end
-- Makes snacks unrequirable, keeps every notification in _G.notes, and keeps what `vim.ui.select` is asked in _G.asked:
-- each item's line, and `_G.asked.pick(n)` to choose item `n`.
local function pick_with_select(child)
    child:lua([[
        package.loaded.snacks = nil
        package.preload.snacks = function()
            error("no snacks")
        end
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
        vim.ui.select = function(items, opts, on_choice)
            _G.asked = {
                lines = vim.tbl_map(opts.format_item, items),
                pick = function(n)
                    on_choice(items[n], n)
                end,
            }
        end
    ]])
end
-- The current window's buffer, cursor line and tab page number.
local function here(child)
    return child:lua([[return { vim.api.nvim_get_current_buf(), vim.fn.line("."), vim.fn.tabpagenr() }]])
end
local function saved(p)
    require("parley.config").setup({ dir = p.base })
    return Store.load(Store.locate(p.root).dir)
end

local tests = {
    {
        "both panes of a working-tree diff are known",
        function()
            local child = open(project())
            local got = panes(child)
            H.ok(got.old and got.new and got.old ~= got.new)
            H.eq(child:lua([[return vim.bo[...].buftype]], got.new), "")
        end,
    },
    {
        "a new-side thread shows once, in the right pane, and the left stays aligned",
        function()
            local p = project()
            H.seed(p, { path = "a.lua", first = 28, comments = TWO })
            local child = open(p)
            H.eq(count(child, "╭─ AI you and Claude"), 1)
            local row = child:row("line 29")
            local _, both = child:screen()[row]:gsub("line 29%f[%D]", "")
            H.eq(both, 2)
        end,
    },
    {
        "a thread made in the left pane is an old-side thread and shows only there",
        function()
            local p = project()
            local child = open(p)
            focus(child, panes(child).old)
            child:keys("28G<leader>inold side<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.side, t.path, t.first }, { "old", "a.lua", 28 })
            H.eq(count(child, "You (draft)  old side"), 1)
            child:cmd("DiffviewClose")
            child:cmd("edit a.lua")
            child:settle()
            H.eq(count(child, "old side"), 0)
        end,
    },
    {
        "a thread made in a commit's left pane is anchored to that commit, and shows wherever it is the left pane",
        function()
            local p = project()
            local child = open(p, "HEAD~1..HEAD")
            focus(child, panes(child).old)
            child:keys("20G<leader>inon the commit<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.side, t.base }, { "old", { commit = H.git(p.root, "rev-parse", "HEAD~1"), path = "a.lua" } })
            local snapshots = vim.fs.joinpath(Store.locate(p.root).dir, "snapshots")
            H.eq(vim.fn.globpath(snapshots, "*", true, true), {})
            child:cmd("DiffviewClose")
            diffview(child, "DiffviewOpen HEAD~1")
            local buf = panes(child).old
            local first = child:lua(
                [[
                    local Threads = require("parley.threads")
                    local list = Threads.for_buf(...)
                    return #list == 1 and Threads.range(..., list[1]) or #list
                ]],
                buf
            )
            H.eq(first, 20)
            H.eq(count(child, "You (draft)  on the commit"), 1)
        end,
    },
    {
        "a thread made in the index pane is anchored to a snapshot",
        function()
            local p = project()
            local child = open(p)
            focus(child, panes(child).old)
            child:keys("20G<leader>inon the index<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.side, type(t.base.snapshot) }, { "old", "string" })
        end,
    },
    {
        "a thread made in a commit's right pane is anchored to a snapshot",
        function()
            local p = project()
            local child = open(p, "HEAD~1..HEAD")
            focus(child, panes(child).new)
            child:keys("20G<leader>inon the new side<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.side, type(t.base.snapshot) }, { "new", "string" })
        end,
    },
    {
        "a new-side thread shows in a commit pane, carried to that commit's text",
        function()
            local p = project()
            H.seed(p, { path = "a.lua", first = 22, comments = TWO })
            local child = open(p, "HEAD~1..HEAD")
            H.eq(count(child, "╭─ AI you and Claude"), 1)
            local got = panes(child)
            H.ok(child:lua([[return vim.bo[...].buftype]], got.new) ~= "")
        end,
    },
    {
        "a commit pane never saves where it carried a thread, nor its text as the thread's base",
        function()
            local p = project()
            -- Made against text with three lines after line 23 that no commit has.
            local text = numbered(40)
            table.insert(text, 24, "extra 3")
            table.insert(text, 24, "extra 2")
            table.insert(text, 24, "extra 1")
            local seeded = H.seed(p, { path = "a.lua", first = 24, last = 26, comments = TWO, text = text })
            local child = open(p, "HEAD~1..HEAD")
            local buf = panes(child).new
            focus(child, buf)
            local first = child:lua(
                [[
                    local Threads = require("parley.threads")
                    local thread = Threads.for_buf(...)[1]
                    local first = Threads.range(..., thread)
                    vim.api.nvim_win_set_cursor(0, { first, 0 })
                    require("parley").resolve()
                    vim.api.nvim_exec_autocmds("BufWritePost", { buffer = ... })
                    Threads.flush()
                    return first
                ]],
                buf
            )
            H.eq(first, 23)
            child:settle()
            local t = saved(p)[1]
            H.eq(
                { t.resolved, t.first, t.last, t.outdated, t.base.snapshot },
                { true, 24, 26, false, seeded.base.snapshot }
            )
        end,
    },
    {
        "staging an edit from the index pane saves nothing of its threads",
        function()
            local p = project()
            local index = numbered(40)
            index[20] = "line 20 in the second commit"
            local seeded = H.seed(p, { path = "a.lua", side = "old", first = 28, comments = TWO, text = index })
            local child = open(p)
            local buf = panes(child).old
            H.eq(
                child:lua(
                    [[return { require("parley.pane").is_file(...), #require("parley.threads").for_buf(...) }]],
                    buf
                ),
                { false, 1 }
            )
            focus(child, buf)
            child:lua(
                [[
                    vim.g.writes = 0
                    vim.api.nvim_create_autocmd("BufWritePost", {
                        buffer = ...,
                        callback = function()
                            vim.g.writes = vim.g.writes + 1
                        end,
                    })
                ]],
                buf
            )
            child:keys("ggOnew top<Esc>")
            child:cmd("write")
            child:settle(500)
            H.eq(H.git(p.root, "show", ":a.lua"):match("^[^\n]*"), "new top")
            H.ok(child:lua([[return vim.g.writes]]) > 0, "no BufWritePost for the index pane")
            child:lua([[require("parley.threads").flush()]])
            local t = saved(p)[1]
            H.eq({ t.first, t.last, t.outdated, t.base.snapshot }, { 28, 28, false, seeded.base.snapshot })
        end,
    },
    {
        "the file's own window never shows what a commit pane's text made of its thread",
        function()
            local p = project()
            -- Lines 24-26 are in the working tree only, so a commit pane finds them removed.
            local working = H.read(p.root .. "/a.lua")
            table.insert(working, 24, "extra 3")
            table.insert(working, 24, "extra 2")
            table.insert(working, 24, "extra 1")
            H.write(p.root .. "/a.lua", working)
            H.seed(p, { path = "a.lua", first = 24, last = 26, comments = TWO })
            local child = start(p)
            child:cmd("edit a.lua")
            child:cmd("normal! 20Gzt")
            child:settle()
            H.eq({ count(child, "lines 24-26"), count(child, "lines removed") }, { 1, 0 })
            diffview(child, "DiffviewOpen HEAD~1..HEAD")
            H.eq(count(child, "you and Claude · lines removed"), 1)
            child:cmd("tabfirst")
            child:settle()
            H.eq({ count(child, "lines 24-26"), count(child, "lines removed") }, { 1, 0 })
            child:cmd("tablast")
            child:cmd("DiffviewClose")
            child:settle()
            H.eq({ count(child, "lines 24-26"), count(child, "lines removed") }, { 1, 0 })
        end,
    },
    {
        "a revision that moves to the other pane in the next entry shows that side's threads",
        function()
            local p = project()
            H.seed(p, { path = "a.lua", first = 16, comments = TWO })
            local child = start(p, { lines = 50 })
            diffview(child, "DiffviewFileHistory a.lua")
            -- The latest commit first: the commit before it is on the left.
            local before = panes(child).old
            H.ok(before)
            child:lua([[require("diffview.actions").select_next_entry()]])
            vim.wait(10000, function()
                return panes(child).new == before
            end, 100)
            child:settle()
            -- The first commit: the same revision is on the right.
            local got = panes(child)
            H.eq(got.new, before)
            H.eq(child:lua([[return #require("parley.threads").for_buf(...)]], got.new), 1)
            H.eq(count(child, "╭─ AI you and Claude"), 1)
        end,
    },
    {
        "a merge's panes are not sides, but the file being merged is the new side",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local function commit(branch, line)
                H.git(p.root, "switch", "-q", branch)
                local lines = numbered(40)
                lines[20] = line
                H.write(p.root .. "/a.lua", lines)
                H.git(
                    p.root,
                    "-c",
                    "user.name=t",
                    "-c",
                    "user.email=t@t",
                    "-c",
                    "commit.gpgsign=false",
                    "commit",
                    "-q",
                    "-am",
                    line
                )
            end
            H.git(p.root, "branch", "theirs")
            commit("theirs", "theirs")
            commit("main", "ours")
            local merge = vim.system({ "git", "-C", p.root, "merge", "-q", "theirs" }, { text = true }):wait()
            H.ok(merge.code ~= 0, "the merge should stop on a conflict")
            -- Only the file being merged has a side.
            local child = open(p, nil, 1)
            -- A merge layout takes longer to fill than a two-way one.
            vim.wait(5000, function()
                return child:lua([[
                    local n = 0
                    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                        n = n + (vim.wo[win].diff and 1 or 0)
                    end
                    return n
                ]]) == 3
            end, 100)
            local got = child:lua([[
                local out = { sides = {}, none = 0 }
                for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                    if vim.wo[win].diff then
                        local pane = require("parley.pane").of(vim.api.nvim_win_get_buf(win))
                        if pane then
                            table.insert(out.sides, pane.side)
                        else
                            out.none = out.none + 1
                        end
                    end
                end
                return out
            ]])
            H.eq(got, { sides = { "new" }, none = 2 })
        end,
    },
    {
        "closing diffview leaves the file's threads in place",
        function()
            local p = project()
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = open(p)
            child:cmd("DiffviewClose")
            -- The buffer keeps the cursor diffview left on the change at line 30.
            child:cmd("edit a.lua")
            child:cmd("normal! gg")
            child:settle()
            H.eq(count(child, "╭─ AI you and Claude"), 1)
        end,
    },
    {
        ":Parley list goes to an old-side thread in the diff's left pane, from the diff's tab and from another",
        function()
            local p = project()
            H.seed(p, { path = "a.lua", first = 6, side = "old", comments = { { "You", "old one" } } })
            local child = open(p)
            local got = panes(child)
            local tab = child:lua([[return vim.fn.tabpagenr()]])
            focus(child, got.new)
            pick_with_select(child)
            child:cmd("Parley list")
            H.eq(child:lua([[return _G.asked.lines]]), { "AI a.lua:6  you and Claude  You: old one" })
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(here(child), { got.old, 6, tab })
            child:cmd("tabedit a.lua")
            child:settle()
            H.ok(child:lua([[return vim.fn.tabpagenr()]]) ~= tab, "the file is in the diff's tab")
            child:cmd("Parley list")
            H.eq(child:lua([[return _G.asked.lines]]), { "AI a.lua:6  you and Claude  You: old one" })
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(here(child), { got.old, 6, tab })
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        ":Parley list opens another file's thread from a diff pane in a new tab page, leaving the diff as it was",
        function()
            local p = project()
            H.write(p.root .. "/b.lua", numbered(40))
            H.git(p.root, "add", "b.lua")
            H.git(
                p.root,
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@t",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-qm",
                "b"
            )
            H.seed(p, { path = "b.lua", first = 12, comments = { { "Claude", "about b" } } })
            local child = open(p)
            local got = panes(child)
            local tabs = child:lua([[return { vim.fn.tabpagenr("$"), vim.fn.tabpagenr() }]])
            focus(child, got.new)
            pick_with_select(child)
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(
                child:lua([[return { vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.fn.line("."), vim.wo.diff }]]),
                {
                    "b.lua",
                    12,
                    false,
                }
            )
            H.eq(child:lua([[return { vim.fn.tabpagenr("$"), vim.fn.tabpagenr() }]]), { tabs[1] + 1, tabs[2] + 1 })
            child:cmd("tabnext " .. tabs[2])
            child:settle()
            H.eq(panes(child), got)
            H.eq(child:lua([[return _G.notes]]), {})

            -- 'switchbuf' does not send the new tab page's file back to a window of the diff.
            child:lua([[vim.o.switchbuf = "useopen,usetab"]])
            focus(child, got.new)
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(
                child:lua([[return { vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.wo.diff }]]),
                { "b.lua", false }
            )
            child:cmd("tabnext " .. tabs[2])
            child:settle()
            H.eq(panes(child), got)
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        ":Parley list keeps a diff pane's own file's thread that its commit leaves unplaced in the pane",
        function()
            local p = project()
            H.seed(p, {
                path = "a.lua",
                first = 8,
                base = { commit = ("0"):rep(40), path = "a.lua" },
                comments = { { "You", "no commit" } },
            })
            local child = open(p)
            local got = panes(child)
            local tabs = child:lua([[return { vim.fn.tabpagenr("$"), vim.fn.tabpagenr() }]])
            focus(child, got.new)
            pick_with_select(child)
            child:lua([[vim.o.switchbuf = "useopen"]])
            child:cmd("Parley list")
            child:lua([[_G.asked.pick(1)]])
            child:settle()
            H.eq(here(child), { got.new, 8, tabs[2] })
            H.eq(child:lua([[return vim.fn.tabpagenr("$")]]), tabs[1])
            H.eq(panes(child), got)
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: this thread is not shown in a.lua: commit not in this repo", vim.log.levels.WARN },
            })
        end,
    },
}
if not have then
    for _, t in ipairs(tests) do
        t[1], t[2] = t[1] .. " (skipped: no diffview)", function() end
    end
end
table.insert(tests, {
    "something else loaded as diffview.lib gives no pane",
    function()
        local child = H.child()
        child:lua([[require("parley").setup({ dir = ... })]], H.tmpdir())
        H.eq(
            child:lua([[
                package.loaded["diffview.lib"] = true
                local buf = vim.api.nvim_create_buf(false, true)
                return { pcall(require("parley.pane").of, buf) }
            ]]),
            { true }
        )
    end,
})
return tests
