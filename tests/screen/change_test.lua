local H = require("tests.harness")
local store = require("parley.store")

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
    return store.load(store.locate(p.root).dir)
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
        local T = require("parley.threads")
        local t = T.for_buf(0)[1]
        local first, last = T.range(0, t)
        return { first, last, t.outdated }
    ]])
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
        "an unreadable thread file is reported once and left alone",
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
            child:cmd("Parley reload")
            child:settle()
            local notes = child:lua([[return _G.notes]])
            H.eq(#notes, 1)
            H.has(notes[1][1], "broken.md")
            H.eq(notes[1][2], vim.log.levels.WARN)
            H.eq(H.read(t.rt.dir .. "/broken.md"), { "not a thread" })
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
        end,
    },
})
return tests
