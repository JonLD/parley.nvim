local H = require("tests.harness")
local store = require("parley.store")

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
            local T = require("parley.threads")
            for _, t in ipairs(T.for_buf(0)) do
                if t.id == ... then return { T.range(0, t) } end
            end
        ]],
        id
    )
end
local function on_disk(t)
    return store.load(t.rt.dir)[1]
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
                local T = require("parley.threads")
                T.attach(0)
                return T.create(0, "ai", 2, 3)
            ]])
            local saved = on_disk(t)
            H.eq(
                { saved.kind, saved.path, saved.side, saved.first, saved.last, saved.reply },
                { "ai", "a.lua", "new", 2, 3, { "" } }
            )
            H.eq(store.get_snapshot(t.rt.dir, saved.base.snapshot), table.concat(LINES, "\n") .. "\n")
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
                local T = require("parley.threads")
                T.attach(0)
                T.set_reply(T.for_buf(0)[1], { "hello" })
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
            local child = open(p)
            child:lua([[
                local T = require("parley.threads")
                T.attach(0)
                vim.api.nvim_buf_set_lines(0, 0, 0, false, { "top" })
                vim.cmd("write")
                T.rebase(0)
            ]])
            local saved = on_disk(t)
            H.eq({ saved.first, saved.last, saved.outdated }, { 6, 8, false })
            H.eq(vim.fn.readdir(t.rt.dir .. "/snapshots"), { saved.base.snapshot .. ".txt" })
            H.eq(range_of(child, t.id), { 6, 8 })
        end,
    },
    {
        "removing a thread's lines marks it outdated and keeps it",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 5, last = 6 })
            local child = open(p)
            child:lua([[
                local T = require("parley.threads")
                T.attach(0)
                vim.api.nvim_buf_set_lines(0, 4, 6, false, {})
                vim.cmd("write")
                T.rebase(0)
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
        "resolve and delete",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 3 })
            local child = open(p)
            child:lua([[
                local T = require("parley.threads")
                T.attach(0)
                T.set_resolved(T.for_buf(0)[1], true)
            ]])
            H.eq(on_disk(t).resolved, true)
            child:lua([[local T = require("parley.threads"); T.delete(T.for_buf(0)[1])]])
            H.eq(#store.load(t.rt.dir), 0)
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 0)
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
                        local T = require("parley.threads")
                        T.attach(0)
                        local live = T.for_buf(0)[1]
                        local found = T.get(...) == live
                        T.delete(live)
                        return { found, T.get(...) == nil }
                    ]],
                    t.rt.dir,
                    t.id
                ),
                { true, true }
            )
        end,
    },
}
