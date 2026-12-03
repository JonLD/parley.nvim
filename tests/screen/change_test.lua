local H = require("tests.harness")
local Store = require("parley.store")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end
local TWO = { { "Claude", "first" }, { "You", "second" } }
local function start(p, opts)
    local child = H.child()
    child:lua(
        [[require("parley").setup(...)]],
        vim.tbl_extend("force", { dir = p.base, save_delay_ms = 20 }, opts or {})
    )
    H.map_action_keys(child)
    return child
end
local function edit(child, p)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:settle()
end
local function saved(p)
    require("parley.config").setup({ dir = p.base })
    return Store.load(Store.locate(p.root).dir)
end

-- Each rewrite of a 40-line file, and where a thread on lines 10-11 must end up.
local REWRITES = {
    {
        name = "lines added above",
        expect = { 12, 13, false },
        apply = function(l)
            table.insert(l, 1, "new b")
            table.insert(l, 1, "new a")
        end,
    },
    {
        name = "its own lines rewritten",
        expect = { 10, 12, false },
        apply = function(l)
            l[10] = "changed 10"
            l[11] = "changed 11"
            table.insert(l, 12, "added 11b")
        end,
    },
    {
        name = "its lines removed",
        expect = { 9, 9, "lines removed" },
        apply = function(l)
            table.remove(l, 11)
            table.remove(l, 10)
        end,
    },
}
local function rewrite(p, apply)
    local l = numbered(40)
    apply(l)
    H.write(p.root .. "/a.lua", l)
end
local function shown_range(child)
    return child:lua([[
        local Threads = require("parley.threads")
        local t = Threads.for_buf(0)[1]
        local first, last = Threads.range(0, t)
        return { first, last, Threads.outdated(0, t) }
    ]])
end

-- Each branch has two lines of its own, with a thread on them, so carrying a thread onto the other branch's text
-- finds its lines removed.
local MAIN, OTHER = numbered(40), numbered(40)
table.insert(MAIN, 10, "main a")
table.insert(MAIN, 11, "main b")
table.insert(OTHER, 21, "other a")
table.insert(OTHER, 22, "other b")
local function two_branches()
    local p = H.project({ ["a.lua"] = MAIN })
    local main_t = H.seed(p, { path = "a.lua", first = 10, last = 11, comments = TWO })
    H.git(p.root, "switch", "-q", "-c", "other")
    H.write(p.root .. "/a.lua", OTHER)
    H.git(p.root, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "-am", "o")
    local other_t = H.seed(p, { path = "a.lua", first = 21, last = 22, comments = TWO })
    H.git(p.root, "switch", "-q", "main")
    return p, main_t, other_t
end
local function on_disk(t)
    for _, saved_t in ipairs(Store.load(t.rt.dir)) do
        if saved_t.id == t.id then
            return saved_t
        end
    end
end
local function outdated_on_disk(...)
    local out = {}
    for _, t in ipairs({ ... }) do
        table.insert(out, on_disk(t).outdated)
    end
    return out
end
local function header_says_current(child)
    local _, last = unpack(child:lua([[
        local Threads = require("parley.threads")
        return { Threads.range(0, Threads.for_buf(0)[1]) }
    ]]))
    child:keys(last .. "Gzz")
    child:settle()
    local row = child:row("╭─ AI you and Claude")
    H.ok(row ~= nil, "no thread header on screen")
    H.eq(child:screen()[row]:find("lines removed", 1, true), nil, "header says lines removed")
end
local function switch(child, p, branch)
    -- File systems that keep modification times in whole seconds need it to move for :checktime to notice.
    vim.uv.sleep(1100)
    H.git(p.root, "switch", "-q", branch)
    child:settle(600)
    child:cmd("checktime")
    child:settle()
end
-- Renames a repo folder. Under a full config a process another plugin started there, such as git or a language
-- server, can hold the folder for a moment, so there it tries again for a while.
local function rename(child, from, to)
    if child.opts.init ~= "real" then
        return vim.uv.fs_rename(from, to)
    end
    local deadline = vim.uv.hrtime() + 3e9
    while true do
        local ok, err = vim.uv.fs_rename(from, to)
        if ok or vim.uv.hrtime() > deadline then
            return ok, err
        end
        vim.wait(100)
    end
end
local function collapsed(child, t)
    return child:lua([[return require("parley.threads").get(...).rt.collapsed]], t.rt.dir, t.id)
end

local tests = {}
for _, r in ipairs(REWRITES) do
    table.insert(tests, {
        "file rewritten while its buffer is closed: " .. r.name,
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 10, last = 11, comments = TWO })
            rewrite(p, r.apply)
            local child = start(p)
            edit(child, p)
            H.eq(shown_range(child), r.expect)
        end,
    })
    table.insert(tests, {
        "file rewritten under an open buffer: " .. r.name,
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 10, last = 11, comments = TWO })
            local child = start(p)
            edit(child, p)
            H.eq(shown_range(child), { 10, 11, false })
            -- File systems that keep modification times in whole seconds need it to move for :checktime to notice.
            vim.uv.sleep(1100)
            rewrite(p, r.apply)
            child:cmd("checktime")
            child:settle(200)
            H.eq(shown_range(child), r.expect)
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
        end,
    })
end

vim.list_extend(tests, {
    {
        "an outdated thread says so and sits under the line above",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 10, last = 11, comments = TWO })
            rewrite(p, REWRITES[3].apply)
            local child = start(p)
            edit(child, p)
            local s = child:screen()
            H.has(s[9], "line 9")
            H.has(s[10], "╭─ AI you and Claude · lines removed ─")
        end,
    },
    {
        "a reply survives a restart",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p)
            edit(child, p)
            child:keys("]r<leader>irkeep me<Esc>")
            child:settle()
            child:stop()
            child = start(p)
            edit(child, p)
            H.has(child:screen()[9], "You (draft)  keep me")
        end,
    },
    {
        "quitting inside the save delay still saves the reply",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p, { save_delay_ms = 60000 })
            edit(child, p)
            child:keys("]r<leader>irlast words<Esc>")
            pcall(child.cmd, child, "qall!")
            vim.uv.sleep(300)
            H.eq(saved(p)[1].reply, { "last words" })
        end,
    },
    {
        "writing the buffer to another file saves nothing about its threads",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 10, last = 11, comments = TWO })
            local child = start(p)
            edit(child, p)
            child:lua([[vim.api.nvim_buf_set_lines(0, 9, 11, false, {})]])
            local shown = shown_range(child)
            child:cmd("write " .. vim.fn.fnameescape(p.root .. "/copy.lua"))
            child:settle()
            local disk = on_disk(t)
            H.eq({ disk.first, disk.last, disk.outdated }, { 10, 11, false })
            H.eq(shown_range(child), shown)
        end,
    },
    {
        ":saveas and :file move the buffer to the threads of its new name",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p)
            edit(child, p)
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
            child:cmd("saveas " .. vim.fn.fnameescape(p.root .. "/b.lua"))
            child:settle()
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 0)
            H.eq(child:row("╭─ AI you and Claude"), nil)
            H.eq({ on_disk(t).path, on_disk(t).first }, { "a.lua", 5 })
            child:cmd("file " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:settle()
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 1)
            child:cmd("file " .. vim.fn.fnameescape(H.tmpdir() .. "/loose.lua"))
            child:settle()
            H.eq(child:lua([[return require("parley.threads").is_attached(0)]]), false)
        end,
    },
    {
        "a typed reply does not keep :qall from quitting, and is saved",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p, { save_delay_ms = 60000 })
            edit(child, p)
            child:keys("]r<leader>irhello<Esc>")
            local err = select(2, pcall(child.cmd, child, "qall"))
            local exited = vim.fn.jobwait({ child.job }, 3000)[1] ~= -1
            H.ok(exited, "the child is still running: " .. tostring(err))
            H.eq(saved(p)[1].reply, { "hello" })
        end,
    },
    {
        "text a completion put in the reply is handed to the thread while the menu is open",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p)
            edit(child, p)
            child:cmd("set completeopt=menu,menuone")
            child:keys("]r<leader>irfi<C-n>")
            child:settle(200)
            H.eq(child:lua([[return vim.fn.pumvisible()]]), 1)
            H.eq(child:lua([[return require("parley.threads").for_buf(vim.fn.bufnr("a.lua"))[1].reply]]), { "first" })
        end,
    },
    {
        "quitting hands over a reply no event has handed over yet",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p, { save_delay_ms = 60000 })
            edit(child, p)
            child:keys("]r<leader>irabc<Esc>")
            child:settle()
            child:cmd("set eventignore=TextChanged,TextChangedI,TextChangedP")
            child:lua([[vim.api.nvim_buf_set_lines(0, -2, -1, false, { "late" })]])
            pcall(child.cmd, child, "qall!")
            vim.fn.jobwait({ child.job }, 3000)
            H.eq(saved(p)[1].reply, { "late" })
        end,
    },
    {
        "a thread made over unsaved edits lands right when they are thrown away",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = start(p)
            edit(child, p)
            child:lua([[vim.api.nvim_buf_set_lines(0, 0, 0, false, { "unsaved 1", "unsaved 2", "unsaved 3" })]])
            child:keys("10G<leader>inhere<Esc>")
            child:settle()
            H.eq({ saved(p)[1].first, saved(p)[1].last }, { 10, 10 })
            child:keys("k")
            child:cmd("edit!")
            child:settle()
            H.eq(shown_range(child), { 7, 7, false })
            -- :edit! centres the cursor line, so where line 7 shows depends on the rows the thread takes.
            local header = child:row("╭─ AI you and Claude")
            H.ok(header ~= nil)
            H.has(child:screen()[header - 1], "line 7")
        end,
    },
    {
        "switching branch swaps the threads without being asked",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p)
            edit(child, p)
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
            H.git(p.root, "switch", "-c", "other")
            child:settle(600)
            H.eq(child:row("╭─ AI you and Claude"), nil)
            H.git(p.root, "switch", "main")
            child:settle(600)
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
        end,
    },
    {
        "an unreadable thread file is reported once, again on :Parley reload, and left alone",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            H.write(t.rt.dir .. "/broken.md", { "not a thread" })
            local child = start(p)
            child:lua([[
                _G.notes = {}
                vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
            ]])
            edit(child, p)
            -- Reloads parley makes itself, as a setup() with another dir does, stay quiet.
            child:lua([[require("parley.threads").reload()]])
            child:settle()
            H.eq(#child:lua([[return _G.notes]]), 1)
            child:cmd("Parley reload")
            child:settle()
            local notes = child:lua([[return _G.notes]])
            H.eq(#notes, 2)
            for _, note in ipairs(notes) do
                H.has(note[1], "broken.md")
                H.eq(note[2], vim.log.levels.WARN)
            end
            H.eq(H.read(t.rt.dir .. "/broken.md"), { "not a thread" })
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
        end,
    },
    {
        "a checkout seen before the buffer is read again shows the branch's threads on their lines",
        function()
            local p, main_t, other_t = two_branches()
            local child = start(p)
            edit(child, p)
            H.eq(shown_range(child), { 10, 11, false })
            switch(child, p, "other")
            H.eq(shown_range(child), { 21, 22, false })
            header_says_current(child)
            H.eq(outdated_on_disk(main_t, other_t), { false, false })
        end,
    },
    {
        "a checkout whose file is read again before its HEAD is seen shows the branch's threads on their lines",
        function()
            local p, main_t, other_t = two_branches()
            local child = start(p)
            edit(child, p)
            vim.uv.sleep(1100)
            child:lua(
                [[
                    vim.fn.system({ "git", "-C", ..., "switch", "-q", "other" })
                    vim.cmd("checktime")
                ]],
                p.root
            )
            child:settle(600)
            H.eq(shown_range(child), { 21, 22, false })
            header_says_current(child)
            H.eq(outdated_on_disk(main_t, other_t), { false, false })
        end,
    },
    {
        "switching back shows the first branch's threads on their lines",
        function()
            local p, main_t, other_t = two_branches()
            local child = start(p)
            edit(child, p)
            switch(child, p, "other")
            switch(child, p, "main")
            H.eq(shown_range(child), { 10, 11, false })
            header_says_current(child)
            H.eq(outdated_on_disk(main_t, other_t), { false, false })
        end,
    },
    {
        "a checkout over unsaved edits saves nothing carried against them",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local main_t = H.seed(p, { path = "a.lua", first = 10, last = 11, comments = TWO })
            H.git(p.root, "switch", "-q", "-c", "other")
            local other_t = H.seed(p, { path = "a.lua", first = 10, last = 11, comments = TWO })
            H.git(p.root, "switch", "-q", "main")
            local child = start(p)
            edit(child, p)
            child:lua([[vim.api.nvim_buf_set_lines(0, 9, 11, false, {})]])
            H.git(p.root, "switch", "-q", "other")
            child:settle(600)
            H.eq(shown_range(child), { 9, 9, "lines removed" })
            H.eq(outdated_on_disk(main_t, other_t), { false, false })
        end,
    },
    {
        "a checkout in one repo leaves another repo's threads alone",
        function()
            local a = H.project({ ["a.lua"] = numbered(40) })
            local b = H.project({ ["a.lua"] = numbered(40) })
            b.base = a.base
            local ta = H.seed(a, { path = "a.lua", first = 5, comments = TWO })
            H.seed(b, { path = "a.lua", first = 5, comments = TWO })
            local child = start(a)
            edit(child, a)
            child:keys("5G")
            child:lua([[require("parley").fold("close")]])
            edit(child, b)
            H.eq(collapsed(child, ta), true)
            local file = ta.rt.dir .. "/" .. ta.id .. ".md"
            local text, mtime = H.read(file), vim.uv.fs_stat(file).mtime
            vim.uv.sleep(20)
            H.git(b.root, "switch", "-q", "-c", "other")
            child:settle(600)
            H.eq(collapsed(child, ta), true)
            H.eq(H.read(file), text)
            H.eq(vim.uv.fs_stat(file).mtime, mtime)
        end,
    },
    {
        "the last buffer of a repo wiped out stops watching it",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = start(p)
            edit(child, p)
            child:cmd("bwipeout")
            child:settle()
            local moved = p.root .. "-moved"
            local ok, err = rename(child, p.root, moved)
            H.ok(ok, ("the repo folder could not be moved: %s"):format(err))
            H.eq(child:lua([[return require("parley.watch").watched()]]), {})
        end,
    },
    {
        "the last buffer of a repo deleted stops watching it, and editing it again watches it again",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = start(p)
            edit(child, p)
            child:cmd("bdelete")
            child:settle()
            H.eq(child:lua([[return require("parley.watch").watched()]]), {})
            -- Under a full config other plugins keep the folder open after :bdelete too.
            if child.opts.init ~= "real" then
                local moved = p.root .. "-moved"
                local ok, err = vim.uv.fs_rename(p.root, moved)
                H.ok(ok, ("the repo folder could not be moved: %s"):format(err))
                H.ok(vim.uv.fs_rename(moved, p.root))
            end
            edit(child, p)
            H.eq(#child:lua([[return require("parley.watch").watched()]]), 1)
        end,
    },
    {
        "a git folder watched after a failure is no longer reported",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = start(p)
            local later = H.tmpdir() .. "/later"
            local failures = child:lua(
                [[
                    local dir = ...
                    vim.notify = function() end
                    local Watch = require("parley.watch")
                    Watch.track(1001, dir)
                    local before = #Watch.failures
                    vim.fn.mkdir(dir, "p")
                    Watch.track(1001, dir)
                    return { before, #Watch.failures, #Watch.watched() }
                ]],
                later
            )
            H.eq(failures, { 1, 0, 1 })
        end,
    },
    {
        "a git folder that cannot be watched is reported once and kept for :checkhealth",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = start(p)
            local missing = H.tmpdir() .. "/missing"
            local notes = child:lua(
                [[
                    local notes = {}
                    vim.notify = function(msg, level) table.insert(notes, { msg, level }) end
                    local Watch = require("parley.watch")
                    Watch.track(1001, ...)
                    Watch.track(1002, ...)
                    return notes
                ]],
                missing
            )
            H.eq(#notes, 1)
            H.has(notes[1][1], missing)
            H.eq(notes[1][2], vim.log.levels.WARN)
            local failures = child:lua([[return require("parley.watch").failures]])
            H.eq(#failures, 1)
            H.eq(failures[1].gitdir, missing)
            H.eq(child:lua([[return require("parley.watch").watched()]]), {})
        end,
    },
})
return tests
