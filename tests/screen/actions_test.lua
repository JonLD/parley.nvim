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
-- snacks.nvim, for :Parley submit's picker; its test is skipped without it.
local SNACKS = vim.env.PARLEY_TEST_SNACKS or (vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
local have_snacks = vim.fn.isdirectory(SNACKS) == 1
if vim.env.PARLEY_TEST_SNACKS and not have_snacks then
    error("PARLEY_TEST_SNACKS is not a folder: " .. SNACKS)
end
local function open(specs)
    local p = H.project({ ["a.lua"] = numbered(40) })
    for _, spec in ipairs(specs or {}) do
        H.seed(p, vim.tbl_extend("force", { path = "a.lua" }, spec))
    end
    local child = H.child()
    child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 20 })]], p.base)
    H.map_action_keys(child)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:settle()
    return child, p
end
local function saved(p)
    require("parley.config").setup({ dir = p.base })
    return Store.load(Store.locate(p.root).dir)
end
-- What a thread on review thread d1 of request 7 on the made-up forge remembers of it.
local FORGE_REF = {
    name = "fake",
    host = "forge.example",
    repo = "group/repo",
    number = 7,
    thread_id = "d1",
    position = { line = 5 },
}
-- Writes the request file of request 7 on the made-up forge in `p`'s thread folder, as a fetch of it would.
local function store_request(p)
    require("parley.config").setup({ dir = p.base })
    assert(Store.write_request(Store.locate(p.root).dir, {
        forge = "fake",
        host = "forge.example",
        repo = "group/repo",
        number = 7,
        title = "First",
        url = "https://forge.example/group/repo/7",
        state = "open",
        fetched = "2026-12-02T16:47:00Z",
    }))
end
-- Keeps every notification of the child in _G.notes, and records each call of the fetch in _G.fetches as
-- { buf, number, the current buffer's name } instead of fetching.
local function record(child)
    child:lua([[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
        _G.fetches = {}
        require("parley.forge").fetch = function(buf, opts)
            table.insert(_G.fetches, { buf, opts and opts.number or vim.NIL, vim.api.nvim_buf_get_name(buf) })
        end
    ]])
end
-- Gives `p`'s checkout an origin on the made-up forge, and installs that forge in the child.
local function on_fake(child, p)
    H.git(p.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
    child:lua(
        [[
            package.path = ... .. "/?.lua;" .. package.path
            require("tests.forge_fake").install()
        ]],
        H.root
    )
end
-- A child on a project whose origin is on the made-up forge, with request 7 stored and a token for the forge, and a
-- thread on review thread d1 at line 5, a reviewer's note with your unsent reply "hello", with `fields` over that; the
-- cursor is on line 5 and every notification is kept in _G.notes. The made-up forge answers `spec` with request 7 and
-- review thread d1 as it was. `forge.post` is `post`, "comment" when nil, as most tests here post as comments, and
-- the default when false.
local function open_posting(fields, spec, post)
    local p = H.project({ ["a.lua"] = numbered(40) })
    H.git(p.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
    local t = H.seed(p, {
        path = "a.lua",
        kind = "review",
        first = 5,
        forge = FORGE_REF,
        comments = { { "Rhea Viewer", "note" } },
        reply = { "hello" },
    })
    local dir = Store.locate(p.root).dir
    if next(fields) then
        assert(Store.update(dir, t.id, function(thread)
            for k, v in pairs(fields) do
                -- vim.NIL clears a field, as `reply` to start with none.
                if v == vim.NIL then
                    thread[k] = nil
                else
                    thread[k] = v
                end
            end
            return thread, Store.quote(dir, thread)
        end))
    end
    store_request(p)
    local child = H.child()
    child:lua(
        [[
            local base, root, head, spec, ref, post = ...
            package.path = root .. "/?.lua;" .. package.path
            -- The question, whether or not the config the child runs has snacks.
            local forge = { token = { ["forge.example"] = "tok" }, auto_fetch = false, post = post or nil }
            forge.review_list = "question"
            require("parley").setup({ dir = base, save_delay_ms = 20, forge = forge })
            _G.notes = {}
            vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
            local url = "https://forge.example/group/repo/7"
            spec.requests = { { number = 7, title = "First", url = url, state = "open" } }
            local note = { author = "Rhea Viewer", time = "2026-01-01T00:00:00Z", lines = { "note" } }
            spec.threads = {
                {
                    id = "20261202T164700Z-d001",
                    path = "a.lua",
                    side = "new",
                    first = 5,
                    last = 5,
                    base = { commit = head, path = "a.lua" },
                    resolved = false,
                    comments = { note },
                    forge = ref,
                },
            }
            require("tests.forge_fake").install(spec)
        ]],
        p.base,
        H.root,
        H.git(p.root, "rev-parse", "HEAD"),
        spec or { hold = "" },
        FORGE_REF,
        post == nil and "comment" or post
    )
    H.map_action_keys(child)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:lua([[vim.api.nvim_win_set_cursor(0, { 5, 0 })]])
    child:settle()
    return child, p
end
-- Review thread d1's comments as a fetch writes them: the reviewer's note, then your pending comments 50, "first", and
-- 51, "second".
local function with_pending()
    local time = "2026-01-01T00:00:00Z"
    return {
        { author = "Rhea Viewer", time = time, lines = { "note" } },
        { author = "You", time = time, lines = { "first" }, forge_id = 50, pending = true },
        { author = "You", time = time, lines = { "second" }, forge_id = 51, pending = true },
    }
end
-- The forge ids of a saved thread's comments, false for none.
local function comment_ids(thread)
    return vim.tbl_map(function(comment)
        return comment.forge_id or false
    end, thread.comments)
end
-- Keeps in _G.question each question the child asks, still asking it.
local function keep_questions(child)
    child:lua([[
        local Util = require("parley.util")
        local ask = Util.ask
        Util.ask = function(question)
            _G.question = question
            return ask(question)
        end
    ]])
end
-- The names of the made-up forge's calls in the child, in order.
local function fake_calls(child)
    return child:lua([[
        return vim.tbl_map(function(call) return call[1] end, require("tests.forge_fake").calls)
    ]])
end
-- Waits until the made-up forge in the child was called `names`, in order.
local function wait_calls(child, names)
    vim.wait(5000, function()
        return vim.deep_equal(fake_calls(child), names)
    end, 50)
    H.eq(fake_calls(child), names)
end
local function text_of(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    return text
end
local function in_code(child)
    return child:lua([[return vim.api.nvim_buf_get_name(0):match("a%.lua$") ~= nil]])
end
-- The description of the buffer-local normal mode map of `lhs` in the current buffer, or false.
local function local_map(child, lhs)
    return child:lua(
        [[
            local m = vim.fn.maparg(..., "n", false, true)
            return m.buffer == 1 and { desc = m.desc } or false
        ]],
        lhs
    )
end

return {
    {
        "<leader>in makes a thread on the cursor line and starts the reply",
        function()
            local child, p = open()
            child:keys("jj<leader>inhi<Esc>")
            child:settle()
            -- The first keys a full config sees can be slow to arrive, so the reply is saved a little later.
            vim.wait(3000, function()
                local first = saved(p)[1]
                return first ~= nil and vim.deep_equal(first.reply, { "hi" })
            end, 50)
            local t = saved(p)[1]
            H.eq({ t.kind, t.first, t.last, t.reply }, { "ai", 3, 3, { "hi" } })
            H.has(child:screen()[4], "╭─ AI you and Claude ─")
            H.has(child:screen()[5], "You (draft)  hi")
        end,
    },
    {
        "from visual mode the thread covers the selection",
        function()
            local child, p = open()
            child:keys("jVjj<leader>inx<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.first, t.last }, { 2, 4 })
            H.has(child:screen()[5], "· lines 2-4 ─")
        end,
    },
    {
        ":Parley new typed from visual mode covers the selection",
        function()
            local child, p = open()
            child:keys("jjVj:Parley new<CR>x<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.first, t.last, t.reply }, { 3, 4, { "x" } })
        end,
    },
    {
        "new_thread from a visual mode map covers the selection",
        function()
            local child, p = open()
            child:lua([[vim.keymap.set("x", "<leader>ia", function() require("parley").new_thread() end)]])
            child:keys("jjjVj<leader>iay<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.kind, t.first, t.last, t.reply }, { "ai", 4, 5, { "y" } })
        end,
    },
    {
        "the Lua API works without any key",
        function()
            local child, p = open()
            child:lua([[
                vim.api.nvim_win_set_cursor(0, { 3, 0 })
                require("parley").new_thread()
            ]])
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.kind, t.first, t.last }, { "ai", 3, 3 })
        end,
    },
    {
        "inside a thread, the new-thread key opens one below, then reuses it",
        function()
            local child, p = open({ { first = 5, last = 7, comments = TWO } })
            child:keys("]rj<leader>inx<Esc>")
            child:settle()
            H.eq(#saved(p), 2)
            H.eq({ saved(p)[2].first, saved(p)[2].last }, { 5, 7 })
            child:keys("kk<leader>iny<Esc>")
            child:settle()
            local all = saved(p)
            H.eq(#all, 2)
            H.eq(all[2].reply, { "xy" })
        end,
    },
    {
        "]r and [r go round the threads",
        function()
            local child = open({ { first = 5, comments = TWO }, { first = 20, comments = TWO } })
            local function line()
                return child:lua([[return vim.api.nvim_win_get_cursor(0)[1] ]])
            end
            child:keys("]r")
            H.eq(line(), 5)
            child:keys("]r")
            H.eq(line(), 20)
            child:keys("]r")
            H.eq(line(), 5)
            child:keys("[r")
            H.eq(line(), 20)
        end,
    },
    {
        "za folds and unfolds; zc and zo from inside",
        function()
            local child = open({ { first = 5, comments = TWO } })
            child:keys("]rza")
            child:settle()
            H.has(child:screen()[6], "▸ AI you and Claude · 2 comments")
            child:keys("zo")
            child:settle()
            H.has(child:screen()[6], "╭─ AI")
            child:keys("jzc")
            child:settle()
            H.has(child:screen()[6], "▸ AI")
            H.eq(in_code(child), true)
        end,
    },
    {
        "za where there is no thread is the plain key",
        function()
            local child = open({ { first = 5, comments = TWO } })
            -- A config may fold by expression, where a fold cannot be made by hand.
            child:cmd("setlocal foldmethod=manual")
            child:cmd("10,12fold")
            child:keys("10Gza")
            H.eq(child:lua([[return vim.fn.foldclosed(10)]]), -1)
        end,
    },
    {
        "<leader>ir starts a reply in the thread on the cursor line",
        function()
            local child, p = open({ { first = 5, comments = TWO } })
            child:keys("]r<leader>irok<Esc>")
            child:settle()
            H.eq(saved(p)[1].reply, { "ok" })
        end,
    },
    {
        "when the thread cannot be entered, the reply key warns and leaves the code alone",
        function()
            local child = open({ { first = 5, comments = TWO } })
            child:lua([[
                _G.notes = {}
                vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
                require("parley.view.code_win").float = function() return nil end
            ]])
            child:keys("]r<leader>ir")
            child:settle()
            H.eq(child:lua([[return vim.fn.mode()]]), "n")
            H.eq(in_code(child), true)
            H.eq(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), numbered(40))
            local notes = child:lua([[return _G.notes]])
            H.eq(#notes, 1)
            H.eq(notes[1][2], vim.log.levels.WARN)
        end,
    },
    {
        "<leader>id resolves and unresolves",
        function()
            local child, p = open({ { first = 5, comments = TWO } })
            child:keys("]r<leader>id")
            child:settle()
            H.eq(saved(p)[1].resolved, true)
            H.has(child:screen()[6], "▸ AI you and Claude · resolved")
            child:keys("<leader>id")
            child:settle()
            H.eq(saved(p)[1].resolved, false)
            H.has(child:screen()[6], "╭─ AI you and Claude ─")
        end,
    },
    {
        "resolving from inside a thread goes back to its code line",
        function()
            local child, p = open({ { first = 5, comments = TWO } })
            child:keys("]rj")
            child:cmd("Parley resolve")
            child:settle()
            H.eq(saved(p)[1].resolved, true)
            H.eq(in_code(child), true)
            H.eq(child:lua([[return vim.api.nvim_win_get_cursor(0)[1] ]]), 5)
        end,
    },
    {
        "<leader>ix asks before deleting a thread with text",
        function()
            local child, p = open({ { first = 5, comments = TWO } })
            child:keys("]r<leader>ixn")
            child:settle()
            H.eq(#saved(p), 1)
            child:keys("<leader>ixy")
            child:settle()
            H.eq(#saved(p), 0)
            H.has(child:screen()[6], "line 6")
        end,
    },
    {
        "<leader>ix deletes an empty new thread without asking",
        function()
            local child, p = open()
            child:keys("<leader>in<Esc>")
            child:settle()
            H.eq(#saved(p), 1)
            child:keys("<leader>ix")
            child:settle()
            H.eq(#saved(p), 0)
        end,
    },
    {
        "threads come back when the file is opened again",
        function()
            local child, p = open({ { first = 5, comments = TWO } })
            child:cmd("enew")
            child:cmd("bwipeout #")
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:settle()
            H.has(child:screen()[6], "╭─ AI you and Claude ─")
        end,
    },
    {
        "writing the code file writes no thread text",
        function()
            local child, p = open()
            child:keys("<leader>insecret<Esc>k")
            H.eq(in_code(child), true)
            child:cmd("write")
            H.eq(H.read(p.root .. "/a.lua"), numbered(40))
        end,
    },
    {
        ":Parley subcommands",
        function()
            local child = open({ { first = 5, comments = TWO } })
            child:cmd("Parley next")
            H.eq(child:lua([[return vim.api.nvim_win_get_cursor(0)[1] ]]), 5)
            child:cmd("Parley bars")
            H.eq(child:lua([[return require("parley.config").bars]]), "author")
            H.eq(child:lua([[return vim.fn.getcompletion("Parley re", "cmdline")]]), { "reload", "reply", "resolve" })
        end,
    },
    {
        "a wrong subcommand or kind is reported as a notification, not an error",
        function()
            local child = open()
            local got = child:lua([[
                _G.heard = {}
                vim.notify = function(msg, level)
                    table.insert(_G.heard, { msg, level })
                end
                local ok1 = pcall(vim.cmd, "Parley nonsense")
                local ok2 = pcall(vim.cmd, "Parley new gl")
                return { ok1, ok2, _G.heard }
            ]])
            H.eq({ got[1], got[2], #got[3] }, { true, true, 2 })
            H.has(got[3][1][1], "parley: unknown subcommand")
            H.has(got[3][1][1], "bars, delete, edit, fetch, list, new, next, post, prev, reload, reply, resolve")
            H.eq(got[3][1][2], vim.log.levels.ERROR)
            H.has(got[3][2][1], 'unknown kind "gl", use one of: ai, review')
            H.eq(got[3][2][2], vim.log.levels.ERROR)
        end,
    },
    {
        ":Parley new review starts a review draft, and the kinds complete after :Parley new",
        function()
            local child, p = open()
            on_fake(child, p)
            child:keys("jj:Parley new review<CR>x<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.kind, t.first, t.last, t.reply }, { "review", 3, 3, { "x" } })
            H.eq(child:lua([[return vim.fn.getcompletion("Parley new ", "cmdline")]]), { "ai", "review" })
        end,
    },
    {
        "a new review draft is stamped with its forge",
        function()
            local child, p = open()
            on_fake(child, p)
            child:keys("jj:Parley new review<CR>x<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq(t.forge, { name = "fake", host = "forge.example", repo = "group/repo" })
            H.eq(require("parley.format").is_fetched(t), false)
            H.has(child:screen()[4], "╭─ FK change draft, not posted ─")
            -- An AI thread is not stamped.
            child:keys("<leader>inx<Esc>")
            child:settle()
            local ai = vim.iter(saved(p)):find(function(thread)
                return thread.kind == "ai"
            end)
            H.eq(ai.forge, nil)
        end,
    },
    {
        "a review draft cannot be started where no forge serves the checkout",
        function()
            local child, p = open()
            H.git(p.root, "remote", "add", "origin", "git@other.example:group/repo.git")
            record(child)
            child:keys("jj:Parley new review<CR>")
            child:settle()
            local unknown = child:lua([[return require("parley.forge").unknown("other.example")]])
            H.eq(child:lua([[return _G.notes]]), { { "parley: " .. unknown, vim.log.levels.WARN } })
            H.eq(saved(p), {})
            H.ok(in_code(child))
        end,
    },
    {
        "inside a thread, an empty thread on other lines is not reused",
        function()
            local child, p = open({ { first = 5, last = 7, comments = TWO }, { first = 7 } })
            child:keys("]rj<leader>inx<Esc>")
            child:settle()
            local all = saved(p)
            H.eq(#all, 3)
            H.eq({ all[3].first, all[3].last, all[3].reply }, { 5, 7, { "x" } })
            H.eq(all[2].reply, nil)
        end,
    },
    {
        "inside an empty thread, the new-thread key stays in it",
        function()
            local child, p = open()
            child:keys("jj<leader>inx<Esc><leader>iny<Esc>")
            child:settle()
            local all = saved(p)
            H.eq(#all, 1)
            H.eq(all[1].reply, { "xy" })
        end,
    },
    {
        "new_thread checks the lines it is given",
        function()
            local child, p = open()
            local got = child:lua([[
                _G.heard = {}
                vim.notify = function(msg, level)
                    table.insert(_G.heard, { msg, level })
                end
                local ok = pcall(require("parley").new_thread, "ai", 45, 50)
                vim.cmd("stopinsert")
                return { ok, _G.heard }
            ]])
            H.eq({ got[1], #got[2], got[2][1] and got[2][1][2] }, { true, 1, vim.log.levels.ERROR })
            H.eq(#saved(p), 0)
            child:lua([[require("parley").new_thread("ai", 7, 5)]])
            child:settle()
            local all = saved(p)
            H.eq({ #all, all[1] and all[1].first, all[1] and all[1].last }, { 1, 5, 7 })
        end,
    },
    {
        "an action outside a git repository warns and does nothing",
        function()
            local child = open()
            local got = child:lua([[
                _G.heard = {}
                vim.notify = function(msg, level)
                    table.insert(_G.heard, { msg, level })
                end
                vim.cmd("enew")
                local ok = pcall(require("parley").new_thread)
                local folded = pcall(require("parley").fold, "toggle")
                return { ok and folded, _G.heard, vim.fn.mode() }
            ]])
            H.eq(got[1], true)
            H.eq(#got[2], 2)
            H.eq(got[2][2][2], vim.log.levels.WARN)
            H.has(got[2][1][1], "parley: ")
            H.eq(got[2][1][2], vim.log.levels.WARN)
            H.eq(got[3], "n")
        end,
    },
    {
        "a key set to false is not mapped, and setup can run twice",
        function()
            local child = open()
            H.ok(local_map(child, "za"))
            child:lua([[
                local dir = require("parley.config").dir
                require("parley").setup({ dir = dir, keys = { fold_toggle = false } })
            ]])
            H.eq(local_map(child, "za"), false)
            H.eq(local_map(child, "zo"), { desc = "Open thread fold (Parley)" })
        end,
    },
    {
        "a key changed by a second setup moves in attached buffers",
        function()
            local child = open()
            child:lua([[
                local dir = require("parley.config").dir
                require("parley").setup({ dir = dir, keys = { fold_toggle = "zA" } })
            ]])
            H.eq(local_map(child, "za"), false)
            H.eq(local_map(child, "zA"), { desc = "Toggle thread fold (Parley)" })
        end,
    },
    {
        "a buffer-local map the user already has is kept",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = H.child()
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:lua(
                [[
                vim.keymap.set("n", "za", "<Nop>", { buffer = 0, desc = "mine" })
                require("parley").setup({ dir = ... })
            ]],
                p.base
            )
            child:settle()
            H.eq(local_map(child, "za"), { desc = "mine" })
            H.eq(local_map(child, "zo"), { desc = "Open thread fold (Parley)" })
        end,
    },
    {
        "setup maps no global keys",
        function()
            local child = H.child()
            local found = child:lua(
                [[
                local function parley_maps()
                    local found = {}
                    for _, mode in ipairs({ "n", "x", "o", "i" }) do
                        for _, m in ipairs(vim.api.nvim_get_keymap(mode)) do
                            if (m.desc or ""):find("Parley", 1, true) then
                                found[mode .. " " .. m.lhs] = true
                            end
                        end
                    end
                    return found
                end
                local before, leader_in = parley_maps(), vim.fn.maparg("<leader>in", "n")
                require("parley").setup({ dir = ... })
                local found = {}
                for key in pairs(parley_maps()) do
                    if not before[key] then
                        table.insert(found, key)
                    end
                end
                return { found, leader_in, vim.fn.maparg("<leader>in", "n"), vim.tbl_keys(before) }
            ]],
                H.tmpdir()
            )
            H.eq(found[1], {})
            H.eq(found[3], found[2])
            -- The user's own config may map parley's keys; without it, sourcing the plugin file maps none either.
            if child.opts.init ~= "real" then
                H.eq(found[4], {})
                H.eq(found[2], "")
            end
        end,
    },
    {
        ":Parley fetch fetches for the current buffer, also from inside a thread, and takes a number",
        function()
            local child = open({ { first = 5, comments = TWO } })
            record(child)
            local code = child:lua([[return vim.api.nvim_get_current_buf()]])
            child:cmd("Parley fetch")
            child:keys("]rj")
            child:settle()
            H.eq(in_code(child), false)
            child:cmd("Parley fetch")
            child:cmd("Parley fetch 9")
            child:lua([[require("parley").fetch(3)]])
            local fetches = child:lua([[return _G.fetches]])
            H.eq(#fetches, 4)
            for i, number in ipairs({ vim.NIL, vim.NIL, 9, 3 }) do
                H.eq({ fetches[i][1], fetches[i][2] }, { code, number }, "fetch " .. i)
                H.ok(fetches[i][3]:match("a%.lua$"), fetches[i][3])
            end
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        ":Parley fetch with a wrong argument says so, and fetch completes after :Parley f",
        function()
            local child = open()
            record(child)
            child:cmd("Parley fetch x")
            H.eq(child:lua([[return _G.fetches]]), {})
            local notes = child:lua([[return _G.notes]])
            H.eq(#notes, 1)
            H.eq(notes[1][1], 'parley: unknown argument "x", use :Parley fetch or :Parley fetch <number>')
            H.eq(notes[1][2], vim.log.levels.ERROR)
            H.eq(child:lua([[return vim.fn.getcompletion("Parley f", "cmdline")]]), { "fetch" })
        end,
    },
    {
        "delete on a fetched thread without one is refused, and its file is left",
        function()
            local child, p = open({ { kind = "review", first = 5, comments = TWO, forge = FORGE_REF } })
            store_request(p)
            record(child)
            local path = saved(p)[1].rt.dir .. "/" .. saved(p)[1].id .. ".md"
            local before = text_of(path)
            child:keys("]r<leader>ix")
            child:settle()
            -- Typed rather than run over RPC, so that a question asked by a delete cannot block the test.
            child:keys("]rj:Parley delete<CR>")
            child:settle()
            H.eq(text_of(path), before)
            local said = vim.tbl_map(function(note)
                return { note[1], note[2] }
            end, child:lua([[return _G.notes]]))
            local delete = "parley: a posted review thread cannot be deleted from here"
            local warn = vim.log.levels.WARN
            H.eq(said, { { delete, warn }, { delete, warn } })
            H.has(child:screen()[6], "╭─ ")
        end,
    },
    {
        "delete on a fetched thread with a reply discards only the reply",
        function()
            local child, p = open_posting({})
            -- The question is kept as it is asked; the prompt itself still waits for a key.
            child:lua([[
                local Util = require("parley.util")
                local ask = Util.ask
                Util.ask = function(question)
                    _G.question = question
                    return ask(question)
                end
            ]])
            child:keys("<leader>ixn")
            child:settle()
            H.eq(child:lua([[return _G.question]]), "Discard your unsent reply?")
            H.eq(saved(p)[1].reply, { "hello" })
            H.ok(child:row("You (draft)  hello"), "the reply is not shown")
            child:keys("<leader>ixy")
            child:settle()
            local t = saved(p)
            H.eq(#t, 1)
            H.eq({ t[1].reply, t[1].posting, #t[1].comments, t[1].forge.thread_id }, { nil, nil, 1, "d1" })
            H.ok(not child:row("You (draft)"), "the reply is still shown")
            H.eq(fake_calls(child), {})
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "delete while the reply is being posted says it may still reach the forge",
        function()
            local child, p = open_posting({}, { hold = "reply" })
            child:lua([[
                local Util = require("parley.util")
                local ask = Util.ask
                Util.ask = function(question)
                    _G.question = question
                    return ask(question)
                end
            ]])
            child:cmd("Parley post")
            wait_calls(child, { "request", "reply" })
            child:keys("<leader>ixy")
            child:settle()
            H.eq(
                child:lua([[return _G.question]]),
                "Your reply is being posted and may still reach Fake. Discard it here anyway?"
            )
            H.eq({ saved(p)[1].reply, saved(p)[1].posting }, { nil, nil })
            child:lua([[require("tests.forge_fake").held[1]()]])
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            child:settle()
            H.eq({ saved(p)[1].reply, saved(p)[1].posting }, { nil, nil })
        end,
    },
    {
        "delete of a reply typed after one was discarded mid-post asks only whether to discard it",
        function()
            local child, p = open_posting({}, { hold = "reply" })
            child:lua([[
                local Util = require("parley.util")
                local ask = Util.ask
                Util.ask = function(question)
                    _G.question = question
                    return ask(question)
                end
            ]])
            child:cmd("Parley post")
            wait_calls(child, { "request", "reply" })
            child:keys("<leader>ixy")
            child:settle()
            H.eq({ saved(p)[1].reply, saved(p)[1].posting }, { nil, nil })
            child:lua([[
                local Threads = require("parley.threads")
                Threads.set_reply(Threads.for_buf(0)[1], { "again" })
            ]])
            child:keys("<leader>ixn")
            child:settle()
            H.eq(child:lua([[return _G.question]]), "Discard your unsent reply?")
            H.eq(saved(p)[1].reply, { "again" })
            child:lua([[require("tests.forge_fake").held[1]()]])
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            child:settle()
            -- The discarded post's answer and the fetch after leave the new reply as it was: unsent, unmarked.
            H.eq({ saved(p)[1].reply, saved(p)[1].posting }, { { "again" }, nil })
            local live = child:lua([[
                local t = require("parley.threads").for_buf(0)[1]
                return { t.reply, t.posting or vim.NIL, t.rt.post_running or vim.NIL }
            ]])
            H.eq(live, { { "again" }, vim.NIL, vim.NIL })
            H.ok(child:row("You (draft)  again"), "the new reply is not shown")
            H.ok(not child:row("posting"), "a header still says posting")
        end,
    },
    {
        "delete clears a may-have-been-posted mark",
        function()
            local child, p = open_posting({ posting = { lines = { "hello" }, at = "2026-12-08T10:00:00Z" } })
            H.ok(
                child:row("╭─ FK change thread · may have been posted ─"),
                "no header says may have been posted"
            )
            child:keys("<leader>ixy")
            child:settle()
            local t = saved(p)
            H.eq(#t, 1)
            H.eq({ t[1].reply, t[1].posting, #t[1].comments }, { nil, nil, 1 })
            H.ok(not child:row("may have been posted"), "a header still says may have been posted")
            H.ok(child:row("╭─ FK change thread ─"), "the review thread is not shown")
            H.eq(fake_calls(child), {})
        end,
    },
    {
        "the resolve key on a fetched thread resolves it on the forge, then fetches",
        function()
            local child, p = open_posting({}, { hold = "threads" })
            child:keys("<leader>id")
            wait_calls(child, { "request", "resolve", "user", "request", "threads" })
            local call = child:lua([[
                local call = require("tests.forge_fake").calls[2]
                return { call[4], call[5] }
            ]])
            H.eq(call, { "d1", true })
            H.eq({ saved(p)[1].resolved, saved(p)[1].reply }, { true, { "hello" } })
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: resolved the review thread on line 5 of a.lua in #7", vim.log.levels.INFO },
            })
        end,
    },
    {
        "a fetched review thread of another request than the one last fetched deletes, asking first",
        function()
            local ref = vim.tbl_extend("force", FORGE_REF, { number = 8 })
            local child, p = open({ { kind = "review", first = 5, comments = TWO, forge = ref } })
            store_request(p)
            record(child)
            child:keys("]r<leader>ixn")
            child:settle()
            H.eq(#saved(p), 1)
            child:keys("<leader>ixy")
            child:settle()
            H.eq(#saved(p), 0)
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "a fetched review thread marked gone from the forge deletes, asking first, though it holds a reply",
        function()
            local child, p = open({
                {
                    kind = "review",
                    first = 5,
                    comments = TWO,
                    forge = FORGE_REF,
                    reply = { "my draft" },
                    outdated = "not on Fake any more",
                },
            })
            store_request(p)
            record(child)
            child:lua(
                [[
                    package.path = ... .. "/?.lua;" .. package.path
                    require("tests.forge_fake").install()
                ]],
                H.root
            )
            child:keys("]r<leader>ixn")
            child:settle()
            H.eq(#saved(p), 1)
            child:keys("<leader>ixy")
            child:settle()
            H.eq(#saved(p), 0)
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "a review draft still resolves and deletes",
        function()
            local child, p = open({ { kind = "review", first = 5, comments = { { "You", "a draft" } } } })
            child:keys("]r<leader>id")
            child:settle()
            H.eq(saved(p)[1].resolved, true)
            child:keys("<leader>ixy")
            child:settle()
            H.eq(#saved(p), 0)
        end,
    },
    {
        "the post key on a draft Claude changed opens it and asks again",
        function()
            local child, p = open_posting({ changed_by_claude = true })
            child:cmd("Parley post")
            child:settle()
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: Claude changed this draft: read it, then post again", vim.log.levels.WARN },
            })
            H.eq(in_code(child), false)
            H.eq(child:lua([[return vim.fn.mode()]]), "n")
            H.eq(fake_calls(child), {})
            H.eq(saved(p)[1].changed_by_claude, nil)
            child:cmd("Parley post")
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            H.eq(child:lua([[return require("tests.forge_fake").calls[2][5] ]]), { "hello" })
        end,
    },
    {
        "a draft being posted cannot be typed in",
        function()
            local child = open_posting({}, { hold = "reply" })
            child:cmd("Parley post")
            wait_calls(child, { "request", "reply" })
            child:cmd("Parley reply")
            child:settle()
            H.eq(in_code(child), false)
            H.eq(child:lua([[return { vim.bo.modifiable, vim.fn.mode() }]]), { false, "n" })
            H.eq(child:lua([[return _G.notes[#_G.notes] ]]), {
                "parley: this draft is being posted: it cannot change",
                vim.log.levels.WARN,
            })
            child:keys("ix<Esc>")
            child:settle()
            H.has(child:lua([[return vim.v.errmsg]]), "E21")
            H.eq(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), { "note", "hello" })
            child:lua([[require("tests.forge_fake").held[1]()]])
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            child:settle()
            H.eq(child:lua([[return vim.bo.modifiable]]), true)
        end,
    },
    {
        "the header says posting, then may have been posted",
        function()
            local child = open_posting(
                {},
                { hold = "reply", fail = { call = "reply", err = "HTTP 502", status = 502 } }
            )
            child:cmd("Parley post")
            wait_calls(child, { "request", "reply" })
            child:settle()
            H.ok(child:row("╭─ FK change thread · posting ─"), "no header says posting")
            child:lua([[require("tests.forge_fake").held[1]()]])
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            child:settle(150)
            H.ok(
                child:row("╭─ FK change thread · may have been posted ─"),
                "no header says may have been posted"
            )
            H.has(child:lua([[return _G.notes[1][1] ]]), "may have been posted")
        end,
    },
    {
        ":Parley post all lists and posts",
        function()
            local child, p = open_posting({})
            -- The question is kept as it is asked; the prompt itself still waits for a key.
            child:lua([[
                local Util = require("parley.util")
                local ask = Util.ask
                Util.ask = function(question)
                    _G.question = question
                    return ask(question)
                end
            ]])
            child:cmd("Parley post all")
            H.ok(
                vim.wait(5000, function()
                    return child:lua([[return _G.question ~= nil]])
                end, 20),
                "post all did not ask"
            )
            -- Nothing is sent while the question waits.
            vim.wait(100)
            H.eq(fake_calls(child), { "request" })
            child:keys("y")
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            child:settle()
            H.eq(
                child:lua([[return _G.question]]),
                "1 draft to post to #7:\n  a.lua line 5: hello\nPost the draft listed to #7?"
            )
            H.eq(child:lua([[return _G.notes]]), { { "parley: posted 1 draft to #7", vim.log.levels.INFO } })
            H.eq(child:lua([[return require("tests.forge_fake").calls[2][5] ]]), { "hello" })
            H.eq(saved(p)[1].reply, nil)
        end,
    },
    {
        ":Parley post adds to the pending review by default, and :Parley post comment posts as a comment once",
        function()
            local child, p = open_posting({}, nil, false)
            child:cmd("Parley post")
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            child:settle()
            H.eq(child:lua([[return require("tests.forge_fake").calls[2][6] ]]), { pending = true })
            H.eq(child:lua([[return _G.notes]]), { { "parley: added your pending reply to #7", vim.log.levels.INFO } })
            H.eq(saved(p)[1].reply, nil)
            child:lua([[
                _G.notes = {}
                require("parley.threads").set_reply(require("parley.threads").for_buf(0)[1], { "live" })
            ]])
            child:cmd("Parley post comment")
            -- Who the user is was found by the first fetch.
            local calls = { "request", "reply", "user", "request", "threads" }
            wait_calls(child, vim.list_extend(calls, { "request", "reply", "request", "threads" }))
            child:settle()
            H.eq(child:lua([[return require("tests.forge_fake").calls[7][6] ]]), {})
            H.eq(child:lua([[return _G.notes]]), { { "parley: posted your reply to #7", vim.log.levels.INFO } })
        end,
    },
    {
        ":Parley post all pending adds every draft without asking",
        function()
            local child, p = open_posting({})
            child:lua([[
                _G.asked = false
                require("parley.util").ask = function()
                    _G.asked = true
                    return false
                end
            ]])
            child:cmd("Parley post all pending")
            wait_calls(child, { "request", "reply", "user", "request", "threads" })
            child:settle()
            H.eq(child:lua([[return _G.asked]]), false)
            H.eq(child:lua([[return require("tests.forge_fake").calls[2][6] ]]), { pending = true })
            H.eq(child:lua([[return _G.notes]]), { { "parley: added 1 pending comment to #7", vim.log.levels.INFO } })
            H.eq(saved(p)[1].reply, nil)
        end,
    },
    {
        ":Parley submit fetches, lists your pending comments, and submits them as chosen with the summary written",
        function()
            local pending = {
                { comment_id = 50, lines = { "first" }, thread_id = "d1" },
                { comment_id = 51, lines = { "second" }, thread_id = "d1" },
            }
            local child = open_posting({ reply = vim.NIL, comments = with_pending() }, { pending = pending })
            child:lua([[
                require("parley.util").choose = function(question, buttons)
                    _G.picked = { question, buttons }
                    return 1
                end
            ]])
            child:cmd("Parley submit")
            local fetch = { "request", "threads" }
            local calls = vim.list_extend({ "user" }, fetch)
            wait_calls(child, vim.list_extend(calls, { "request", "pending" }))
            child:settle()
            H.ok(child:row("Summary of your review of #7 (empty for none)"), "no summary window")
            H.ok(child:row("closed saved (:wq) submits what was written; closed unsaved (:q!) cancels"), "no footer")
            H.eq(child:lua([[return vim.fn.mode()]]), "i")
            child:keys("Thanks for this.<CR>Two small things.<Esc>:wq<CR>")
            vim.list_extend(calls, { "pending", "submit" })
            wait_calls(child, vim.list_extend(calls, fetch))
            child:settle()
            H.eq(child:lua([[return _G.picked]]), {
                "2 pending comments on #7:\n  a.lua line 5: first\n  a.lua line 5: second\nSubmit your review of #7 as:",
                { "C&omment", "&Approve", "&Request changes", "&Cancel" },
            })
            H.eq(
                child:lua([[return require("tests.forge_fake").calls[7][4] ]]),
                { event = "comment", summary = { "Thanks for this.", "Two small things." }, ids = { 50, 51 } }
            )
            H.eq(
                child:lua([[return _G.notes]]),
                { { "parley: submitted your review of #7: 2 comments, commented", vim.log.levels.INFO } }
            )
            H.eq(child:row("Summary of your review"), nil)
        end,
    },
    {
        ":Parley submit lists your pending comments in a snacks picker, each one's text in its preview; <C-a> approves"
            .. (have_snacks and "" or " (skipped: no snacks)"),
        function()
            if not have_snacks then
                return
            end
            local pending = {
                { comment_id = 50, lines = { "first" }, thread_id = "d1" },
                { comment_id = 51, lines = { "second", "with more to it" }, thread_id = "d1" },
            }
            local child = open_posting(
                { reply = vim.NIL, comments = with_pending() },
                { pending = pending, events = { "comment", "approve" } }
            )
            child:lua(
                [[
                    vim.opt.rtp:prepend(...)
                    require("parley.config").forge.review_list = "auto"
                    -- Wide enough for snacks' layout with the preview beside the list.
                    vim.o.columns = 140
                ]],
                SNACKS
            )
            child:cmd("Parley submit")
            local calls = { "user", "request", "threads", "request", "pending" }
            wait_calls(child, calls)
            H.ok(
                vim.wait(5000, function()
                    return child:row("Submit your review of #7 (2 pending)") ~= nil
                end, 50),
                "no picker"
            )
            child:settle(200)
            H.ok(child:row("a.lua line 5: first"), "no first item")
            H.ok(child:row("a.lua line 5: second"), "no second item")
            H.ok(child:row("<CR>  Comment   <C-a>  Approve"), "no keys above the picker's list")
            H.eq(child:row("Request changes"), nil)
            child:keys("j")
            child:settle(200)
            H.ok(child:row("with more to it"), "the preview does not show the second comment's text")
            child:keys("<C-a>")
            H.ok(
                vim.wait(5000, function()
                    return child:row("Summary of your review of #7 (empty for none)") ~= nil
                end, 50),
                "no summary window"
            )
            H.eq(child:row("Submit your review of #7"), nil)
            -- The summary window takes the text at once, as after the question.
            H.eq(child:lua([[return vim.fn.mode()]]), "i")
            child:keys("Fine by me.<Esc>:wq<CR>")
            vim.list_extend(calls, { "pending", "submit", "request", "threads" })
            wait_calls(child, calls)
            child:settle()
            H.eq(
                child:lua([[return require("tests.forge_fake").calls[7][4] ]]),
                { event = "approve", summary = { "Fine by me." }, ids = { 50, 51 } }
            )
            H.eq(
                child:lua([[return _G.notes]]),
                { { "parley: submitted your review of #7: 2 comments, approved", vim.log.levels.INFO } }
            )
        end,
    },
    {
        ":Parley submit's snacks picker shows its keys at 80x24, where snacks stacks the preview below the list"
            .. (have_snacks and "" or " (skipped: no snacks)"),
        function()
            if not have_snacks then
                return
            end
            local pending = { { comment_id = 50, lines = { "first" }, thread_id = "d1" } }
            local child = open_posting({ reply = vim.NIL, comments = with_pending() }, { pending = pending })
            H.eq(child:lua([[return { vim.o.columns, vim.o.lines }]]), { 80, 24 })
            child:lua(
                [[
                    vim.opt.rtp:prepend(...)
                    require("parley.config").forge.review_list = "auto"
                ]],
                SNACKS
            )
            child:cmd("Parley submit")
            local calls = { "user", "request", "threads", "request", "pending" }
            wait_calls(child, calls)
            H.ok(
                vim.wait(5000, function()
                    return child:row("Submit your review of #7 (1 pending)") ~= nil
                end, 50),
                "no picker"
            )
            child:settle(200)
            H.ok(child:row("<CR>  Comment   <C-a>  Approve   <C-r>  Request changes"), "no keys on screen")
            H.ok(child:row("a.lua line 5: first"), "no item")
            child:keys("<Esc>")
            child:settle(200)
            H.eq(child:row("Submit your review of #7"), nil)
            H.eq(fake_calls(child), calls)
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        ":Parley submit's summary window closed without writing submits nothing",
        function()
            local pending = { { comment_id = 50, lines = { "first" }, thread_id = "d1" } }
            local child = open_posting({ reply = vim.NIL, comments = with_pending() }, { pending = pending })
            child:lua([[
                require("parley.util").choose = function()
                    return 1
                end
            ]])
            child:cmd("Parley submit")
            local calls = { "user", "request", "threads", "request", "pending" }
            wait_calls(child, calls)
            child:settle()
            H.ok(child:row("Summary of your review of #7 (empty for none)"), "no summary window")
            child:keys("Never mind.<Esc>:q!<CR>")
            child:settle(200)
            H.eq(fake_calls(child), calls)
            H.eq(child:lua([[return _G.notes]]), {})
            H.eq(child:row("Summary of your review"), nil)
        end,
    },
    {
        "a question with several buttons gives the one chosen by its key, and none for <Esc>",
        function()
            local child = open()
            local buttons = "{ 'C&omment', '&Approve', '&Cancel' }"
            local ask = (":lua _G.chosen = require('parley.util').choose('Submit?', %s)"):format(buttons)
            for _, case in ipairs({ { "o", 1 }, { "a", 2 }, { "c", 3 }, { "<Esc>", "none" } }) do
                child:lua([[_G.chosen = "unanswered"]])
                child:keys(ask .. "<CR>")
                child:keys(case[1])
                child:settle()
                H.eq(child:lua([[return _G.chosen == nil and "none" or _G.chosen]]), case[2], case[1])
            end
        end,
    },
    {
        ":Parley post takes all, then pending or comment, completes them, and refuses anything else",
        function()
            local child = open_posting({})
            local complete = child:lua([[
                return {
                    vim.fn.getcompletion("Parley post ", "cmdline"),
                    vim.fn.getcompletion("Parley post all ", "cmdline"),
                    vim.fn.getcompletion("Parley post p", "cmdline"),
                    vim.fn.getcompletion("Parley send ", "cmdline"),
                }
            ]])
            H.eq(complete, { { "all", "comment", "pending" }, { "comment", "pending" }, { "pending" }, { "all" } })
            child:cmd("Parley post live")
            child:cmd("Parley post all comment now")
            child:cmd("Parley post pending all")
            child:settle()
            H.eq(fake_calls(child), {})
            local use = "use :Parley post [all] [pending|comment]"
            H.eq(child:lua([[return _G.notes]]), {
                { ('parley: unknown argument "live", %s'):format(use), vim.log.levels.ERROR },
                { ('parley: unknown argument "all comment now", %s'):format(use), vim.log.levels.ERROR },
                { ('parley: unknown argument "pending all", %s'):format(use), vim.log.levels.ERROR },
            })
        end,
    },
    {
        "a draft left posting by a restart says may have been posted",
        function()
            local child = open_posting({ posting = { lines = { "hello" }, at = "2026-12-08T10:00:00Z" } })
            H.ok(
                child:row("╭─ FK change thread · may have been posted ─"),
                "no header says may have been posted"
            )
            child:cmd("Parley post")
            child:settle()
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: this draft may have been posted: the next fetch will tell", vim.log.levels.WARN },
            })
            H.eq(fake_calls(child), {})
        end,
    },
    {
        ":Parley edit takes the thread's last pending comment into its reply, and discarding it puts it back",
        function()
            -- The fetch that follows the discard is held at its first call, so the file is as the discard left it.
            local child, p = open_posting({ reply = vim.NIL, comments = with_pending() }, { hold = "user" })
            child:cmd("Parley edit")
            child:settle()
            H.eq(child:lua([[return vim.fn.mode()]]), "i")
            child:keys("<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.reply, t.editing, comment_ids(t) }, { { "second" }, { comment_id = 51 }, { false, 50 } })
            H.ok(child:row("You (draft)  second"), "the reply is not shown")
            H.eq(child:lua([[return _G.notes]]), {})
            keep_questions(child)
            child:keys("<leader>ixy")
            child:settle()
            H.eq(child:lua([[return _G.question]]), "Discard your edit of a pending comment?")
            t = saved(p)[1]
            H.eq({ t.reply, t.editing, comment_ids(t) }, { nil, nil, { false, 50, 51 } })
            H.eq({ t.comments[3].lines, t.comments[3].pending }, { { "second" }, true })
            H.ok(not child:row("You (draft)"), "the reply is still shown")
            wait_calls(child, { "user" })
            H.eq(child:lua([[return _G.notes]]), {})
        end,
    },
    {
        "an edit whose reply was emptied is still an edit, said in its header: delete discards it, putting it back",
        function()
            local child, p = open_posting({ reply = vim.NIL, comments = with_pending() }, { hold = "user" })
            child:cmd("Parley edit")
            child:keys("<Esc>")
            child:settle()
            -- The reply's only line deleted leaves no reply.
            child:keys("dd")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.reply, t.editing, comment_ids(t) }, { nil, { comment_id = 51 }, { false, 50 } })
            H.ok(child:row("╭─ FK change thread · editing · pending ─"), "no header says editing")
            child:cmd("Parley edit")
            child:settle()
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: this thread has an unsent reply: post or discard it first", vim.log.levels.WARN },
            })
            keep_questions(child)
            child:keys("<leader>ixy")
            child:settle()
            H.eq(child:lua([[return _G.question]]), "Discard your edit of a pending comment?")
            t = saved(p)[1]
            H.eq({ t.reply, t.editing, comment_ids(t) }, { nil, nil, { false, 50, 51 } })
            H.ok(not child:row("editing"), "a header still says editing")
            wait_calls(child, { "user" })
        end,
    },
    {
        "inside a thread, :Parley edit takes the pending comment the cursor is in",
        function()
            local child, p = open_posting({ reply = vim.NIL, comments = with_pending() })
            child:keys("jj")
            H.eq(child:lua([[return vim.api.nvim_get_current_line()]]), "first")
            child:cmd("Parley edit")
            child:keys("<Esc>")
            child:settle()
            local t = saved(p)[1]
            H.eq({ t.reply, t.editing, comment_ids(t) }, { { "first" }, { comment_id = 50 }, { false, 51 } })
            H.ok(child:row("You (draft)  first"), "the reply is not shown")
        end,
    },
    {
        ":Parley edit is refused with a post of unknown outcome, an unsent reply, or no pending comment",
        function()
            local posting = { lines = { "hello" }, at = "2026-12-08T10:00:00Z" }
            local child, p = open_posting({ comments = with_pending(), posting = posting })
            local warn = vim.log.levels.WARN
            child:cmd("Parley edit")
            child:keys("<leader>ixy")
            child:settle()
            child:lua([[
                local Threads = require("parley.threads")
                Threads.set_reply(Threads.for_buf(0)[1], { "typed" })
            ]])
            child:cmd("Parley edit")
            child:settle()
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: this thread's reply may have been posted: the next fetch will tell", warn },
                { "parley: this thread has an unsent reply: post or discard it first", warn },
            })
            local t = saved(p)[1]
            H.eq({ t.reply, t.editing, comment_ids(t) }, { { "typed" }, nil, { false, 50, 51 } })
            child = open_posting({ reply = vim.NIL })
            child:cmd("Parley edit")
            child:settle()
            H.eq(child:lua([[return _G.notes]]), { { "parley: this thread holds no pending comment of yours", warn } })
        end,
    },
    {
        "delete on a thread with a pending comment and no reply deletes the comment on its forge, asking first",
        function()
            local child, p = open_posting({ reply = vim.NIL, comments = with_pending() })
            keep_questions(child)
            child:keys("<leader>ixn")
            child:settle()
            H.eq(child:lua([[return _G.question]]), "Delete your pending comment on Fake: second?")
            H.eq(fake_calls(child), {})
            child:keys("<leader>ixy")
            wait_calls(child, { "request", "delete_pending", "user", "request", "threads" })
            child:settle()
            H.eq(child:lua([[return require("tests.forge_fake").calls[2][4] ]]), 51)
            H.eq(child:lua([[return _G.notes]]), {
                { "parley: deleted your pending comment on #7", vim.log.levels.INFO },
            })
            -- The forge's list after it holds the reviewer's note only.
            H.eq(comment_ids(saved(p)[1]), { false })
        end,
    },
}
