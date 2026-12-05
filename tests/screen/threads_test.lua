local H = require("tests.harness")
local Store = require("parley.store")

local LINES = { "l1", "l2", "l3", "l4", "l5", "l6", "l7", "l8" }
local function open(p, rel, opts)
    local child = H.child()
    child:parley(p, opts)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/" .. (rel or "a.lua")))
    return child
end
local function range_of(child, id)
    return child:lua(
        [[
            local Threads = require("parley.threads")
            for _, t in ipairs(Threads.for_buf(0)) do
                if t.id == ... then return { Threads.range(0, t) } end
            end
        ]],
        id
    )
end
local function on_disk(t)
    return Store.load(t.rt.dir)[1]
end
-- Sets the thread's snapshot's mtime 11 minutes back, past the grace period that keeps a new snapshot.
local function age_snapshot(t)
    local past = os.time() - 11 * 60
    assert(vim.uv.fs_utime(t.rt.dir .. "/snapshots/" .. t.base.snapshot .. ".txt", past, past))
end

return {
    {
        "attach carries a thread to where its lines are now",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 5, last = 7 })
            H.write(p.root .. "/a.lua", vim.list_extend({ "new1", "new2" }, LINES))
            local child = open(p)
            H.eq(child:lua([[return require("parley.threads").attach(0)]]), true)
            H.eq(range_of(child, t.id), { 7, 9 })
        end,
    },
    {
        "a thread for another file or the other side is not attached",
        function()
            local p = H.project({ ["a.lua"] = LINES, ["b.lua"] = LINES })
            H.seed(p, { path = "b.lua", first = 1 })
            H.seed(p, { path = "a.lua", first = 1, side = "old" })
            local child = open(p)
            child:lua([[require("parley.threads").attach(0)]])
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 0)
        end,
    },
    {
        "a buffer outside a repo does not attach",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local child = H.child()
            child:parley(p)
            child:cmd("edit " .. vim.fn.fnameescape(H.tmpdir() .. "/loose.lua"))
            H.eq(child:lua([[return require("parley.threads").attach(0)]]), false)
        end,
    },
    {
        "a path spelled differently from git's root still attaches",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            p.root = H.git_repo({ ["sub/a.lua"] = LINES }, H.tmpdir(true))
            local t = H.seed(p, { path = "sub/a.lua", first = 2 })
            local spelled = p.root .. "/sub/../sub/a.lua"
            if vim.fn.has("win32") == 1 then
                spelled = spelled:gsub("/", "\\"):gsub("^%a", function(d)
                    return d == d:upper() and d:lower() or d:upper()
                end)
            end
            local child = H.child()
            child:parley(p)
            child:cmd("edit " .. vim.fn.fnameescape(spelled))
            H.eq(child:lua([[return require("parley.threads").attach(0)]]), true)
            H.eq(range_of(child, t.id), { 2, 2 })
            H.eq(child:lua([[return require("parley.pane").of(0).path]]), "sub/a.lua")
        end,
    },
    {
        "create saves the thread, a snapshot and an empty reply",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local child = open(p)
            local t = child:lua([[
                local Threads = require("parley.threads")
                Threads.attach(0)
                return Threads.create(0, "ai", 2, 3)
            ]])
            local saved = on_disk(t)
            H.eq(
                { saved.kind, saved.path, saved.side, saved.first, saved.last, saved.reply },
                { "ai", "a.lua", "new", 2, 3, { "" } }
            )
            H.eq(Store.get_snapshot(t.rt.dir, saved.base.snapshot), table.concat(LINES, "\n") .. "\n")
            H.has(table.concat(H.read(t.rt.dir .. "/" .. t.id .. ".md"), "\n"), "```\nl2\nl3\n```")
        end,
    },
    {
        "a reply reaches the file after the delay, not before",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 1, comments = { { "Claude", "hi" } } })
            local child = open(p, "a.lua", { save_delay_ms = 300 })
            child:lua([[
                local Threads = require("parley.threads")
                Threads.attach(0)
                Threads.set_reply(Threads.for_buf(0)[1], { "hello" })
            ]])
            H.eq(on_disk(t).reply, nil)
            child:settle(600)
            H.eq(on_disk(t).reply, { "hello" })
        end,
    },
    {
        "rebase after a write saves the new lines against the written text",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 5, last = 7 })
            age_snapshot(t)
            local child = open(p)
            child:lua([[
                local Threads = require("parley.threads")
                Threads.attach(0)
                vim.api.nvim_buf_set_lines(0, 0, 0, false, { "top" })
                vim.cmd("write")
                Threads.rebase(0)
            ]])
            local saved = on_disk(t)
            H.eq({ saved.first, saved.last, saved.outdated }, { 6, 8, false })
            H.eq(vim.fn.readdir(t.rt.dir .. "/snapshots"), { saved.base.snapshot .. ".txt" })
            H.eq(range_of(child, t.id), { 6, 8 })
        end,
    },
    {
        "snapshots are not collected while a thread file of the folder is unreadable",
        function()
            local p = H.project({ ["a.lua"] = LINES, ["b.lua"] = { "other", "text" } })
            local a = H.seed(p, { path = "a.lua", first = 2 })
            local b = H.seed(p, { path = "b.lua", first = 1 })
            age_snapshot(a)
            age_snapshot(b)
            H.write(b.rt.dir .. "/" .. b.id .. ".md", { "broken by hand" })
            local child = H.child()
            child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 20 })]], p.base)
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:lua([[vim.api.nvim_buf_set_lines(0, 0, 0, false, { "top" })]])
            child:cmd("write")
            child:settle()
            H.eq(on_disk(a).first, 3)
            H.ok(vim.uv.fs_stat(b.rt.dir .. "/snapshots/" .. b.base.snapshot .. ".txt"))
        end,
    },
    {
        "rt.disk is the file's text after a load and after each save",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 3 })
            local path = t.rt.dir .. "/" .. t.id .. ".md"
            local function file()
                return table.concat(H.read(path), "\n") .. "\n"
            end
            local child = open(p)
            H.eq(
                child:lua([[
                    local Threads = require("parley.threads")
                    Threads.attach(0)
                    return Threads.for_buf(0)[1].rt.disk
                ]]),
                file()
            )
            H.eq(
                child:lua([[
                    local Threads = require("parley.threads")
                    local t = Threads.for_buf(0)[1]
                    Threads.set_resolved(t, true)
                    return t.rt.disk
                ]]),
                file()
            )
            H.has(file(), '"resolved":true')
            local created = child:lua([[return require("parley.threads").create(0, "ai", 1, 1)]])
            H.eq(created.rt.disk, table.concat(H.read(created.rt.dir .. "/" .. created.id .. ".md"), "\n") .. "\n")
        end,
    },
    {
        "removing a thread's lines marks it outdated and keeps it",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 5, last = 6 })
            local child = open(p)
            child:lua([[
                local Threads = require("parley.threads")
                Threads.attach(0)
                vim.api.nvim_buf_set_lines(0, 4, 6, false, {})
                vim.cmd("write")
                Threads.rebase(0)
            ]])
            local saved = on_disk(t)
            H.eq({ saved.first, saved.last, saved.outdated }, { 4, 4, "lines removed" })
        end,
    },
    {
        "a line added inside the range grows it at once, before any write",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 5, last = 7 })
            local child = open(p)
            child:lua([[
                require("parley.threads").attach(0)
                vim.api.nvim_buf_set_lines(0, 5, 5, false, { "inside" })
            ]])
            H.eq(range_of(child, t.id), { 5, 8 })
            H.eq({ on_disk(t).first, on_disk(t).last }, { 5, 7 })
        end,
    },
    {
        "a missing snapshot shows the thread at its saved lines, marked unsure",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 3 })
            vim.fn.delete(t.rt.dir .. "/snapshots", "rf")
            local child = open(p)
            child:lua([[require("parley.threads").attach(0)]])
            H.eq(range_of(child, t.id), { 3, 3 })
            H.eq(on_disk(t).outdated, "position unsure")
        end,
    },
    {
        "a thread on a commit shows under that commit's line where it is now, and is based on a snapshot once written",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local first = H.git(p.root, "rev-parse", "HEAD")
            H.write(p.root .. "/a.lua", vim.list_extend({ "new1", "new2" }, vim.deepcopy(LINES)))
            local t = H.seed(p, { path = "a.lua", first = 2, text = LINES, base = { commit = first, path = "a.lua" } })
            local child = open(p)
            child:lua([[require("parley.threads").attach(0)]])
            H.eq(range_of(child, t.id), { 4, 4 })
            child:lua([[
                vim.cmd("write")
                require("parley.threads").rebase(0)
            ]])
            local saved = on_disk(t)
            H.eq({ saved.first, saved.last, type(saved.base.snapshot), saved.base.commit }, { 4, 4, "string", nil })
            local written = table.concat(H.read(p.root .. "/a.lua"), "\n") .. "\n"
            H.eq(Store.get_snapshot(t.rt.dir, saved.base.snapshot), written)
        end,
    },
    {
        "a thread on a commit not in the repo is loaded, not shown, and its file left alone",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 2, base = { commit = ("0"):rep(40), path = "a.lua" } })
            local file = t.rt.dir .. "/" .. t.id .. ".md"
            local before = H.read(file)
            local child = open(p)
            H.eq(
                child:lua(
                    [[
                        local Threads = require("parley.threads")
                        Threads.attach(0)
                        local ids = vim.tbl_map(function(thread) return thread.id end, Threads.all(...))
                        return { ids, #Threads.for_buf(0) }
                    ]],
                    t.rt.dir
                ),
                { { t.id }, 0 }
            )
            child:settle(100)
            H.eq(H.read(file), before)
        end,
    },
    {
        "a review thread whose line was rewritten shows outdated without saving it; an AI thread shows nothing",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local review = H.seed(p, { path = "a.lua", first = 2, kind = "review" })
            local ai = H.seed(p, { path = "a.lua", first = 3 })
            local child = open(p)
            local shown = child:lua([[
                local Threads = require("parley.threads")
                vim.api.nvim_buf_set_lines(0, 1, 3, false, { "L2", "L3" })
                Threads.attach(0)
                return vim.tbl_map(function(t) return { t.kind, Threads.outdated(0, t) } end, Threads.for_buf(0))
            ]])
            H.eq(shown, { { "review", "outdated" }, { "ai", false } })
            local saved = { Store.read(review.rt.dir, review.id).outdated, Store.read(ai.rt.dir, ai.id).outdated }
            H.eq(saved, { false, false })
        end,
    },
    {
        "resolve and delete",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 3 })
            local child = open(p)
            child:lua([[
                local Threads = require("parley.threads")
                Threads.attach(0)
                Threads.set_resolved(Threads.for_buf(0)[1], true)
            ]])
            H.eq(on_disk(t).resolved, true)
            child:lua([[local Threads = require("parley.threads"); Threads.delete(Threads.for_buf(0)[1])]])
            H.eq(#Store.load(t.rt.dir), 0)
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 0)
        end,
    },
    {
        "a buffer unloaded by :bdelete is no longer attached",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            H.seed(p, { path = "a.lua", first = 3 })
            local child = H.child()
            child:lua([[require("parley").setup({ dir = ... })]], p.base)
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            local buf = child:lua([[return vim.api.nvim_get_current_buf()]])
            H.eq(child:lua([[return require("parley.threads").is_attached(...)]], buf), true)
            child:cmd("bdelete " .. buf)
            H.eq(
                child:lua(
                    [[
                        local Threads = require("parley.threads")
                        local by, lines = Threads.by_line(...)
                        return { Threads.is_attached(...), lines }
                    ]],
                    buf
                ),
                { false, {} }
            )
        end,
    },
    {
        "git runs once for the files of one folder, and not at all for a branch change",
        function()
            local files = {}
            for i = 1, 4 do
                files["f" .. i .. ".lua"] = LINES
            end
            local p = H.project(files)
            local child = H.child()
            -- Only parley's runs count: under a full config other plugins run git too.
            child:lua([[
                _G.git_runs = 0
                local system = vim.system
                vim.system = function(cmd, ...)
                    if cmd[1] == "git" and debug.traceback():find("parley[/\\]store%.lua") then
                        _G.git_runs = _G.git_runs + 1
                    end
                    return system(cmd, ...)
                end
            ]])
            child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 20 })]], p.base)
            for i = 1, 4 do
                child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/f" .. i .. ".lua"))
            end
            child:settle()
            H.eq(child:lua([[return _G.git_runs]]), 1)
            H.git(p.root, "switch", "-q", "-c", "other")
            child:settle(600)
            H.eq(child:lua([[return _G.git_runs]]), 1)
            H.eq(
                child:lua([[
                    local Pane = require("parley.pane")
                    return { Pane.of(0).branch, Pane.of(vim.fn.bufnr("f1.lua")).branch }
                ]]),
                { "other", "other" }
            )
        end,
    },
    {
        "get finds the live thread by folder and id, and nothing once it is deleted",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 3 })
            local child = open(p)
            H.eq(
                child:lua(
                    [[
                        local Threads = require("parley.threads")
                        Threads.attach(0)
                        local live = Threads.for_buf(0)[1]
                        local found = Threads.get(...) == live
                        Threads.delete(live)
                        return { found, Threads.get(...) == nil }
                    ]],
                    t.rt.dir,
                    t.id
                ),
                { true, true }
            )
        end,
    },
}
