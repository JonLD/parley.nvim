local H = require("tests.harness")
local Store = require("parley.store")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end

-- A child with parley set up for `p`, saving 400 ms after the last change, every notification kept in _G.notes and
-- a.lua open.
local function start(p)
    local child = H.child()
    child:lua([[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
    ]])
    child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 400 })]], p.base)
    H.map_action_keys(child)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:settle()
    return child
end
local function notes_at(child, level)
    return vim.tbl_filter(function(note)
        return note[2] == level
    end, child:lua([[return _G.notes]]))
end
local function file_of(t)
    return t.rt.dir .. "/" .. t.id .. ".md"
end
-- Changes the thread's file from this process, as Claude's tool would.
local function change_file(t, fn)
    local thread, _, err = Store.read(t.rt.dir, t.id)
    assert(thread, err)
    fn(thread)
    assert(Store.save(t.rt.dir, thread, Store.quote(t.rt.dir, thread)))
end
local function on_disk(t)
    return (assert(Store.read(t.rt.dir, t.id)))
end
local function texts(thread)
    return vim.tbl_map(function(c)
        return c.author .. ": " .. table.concat(c.lines, "\n")
    end, thread.comments)
end
local ASK = { { "You", "is this right?" } }
-- File events can arrive late on Windows: long enough for one, and the debounce after it.
local EVENT_MS = 300

-- The screen row that holds `plain`, as text, or nil.
local function line_with(child, plain)
    local row = child:row(plain)
    return row and child:screen()[row] or nil
end
local function add_comment(t, author, text)
    change_file(t, function(thread)
        table.insert(thread.comments, { author = author, time = "2026-01-02T00:00:00Z", lines = { text } })
    end)
end
-- Counts the "merged" events of the child's threads in _G.merged.
local function count_merges(child)
    child:lua([[
        _G.merged = 0
        require("parley.threads").on_change(function(event)
            if event == "merged" then
                _G.merged = _G.merged + 1
            end
        end)
    ]])
end
-- Settles the child until `cond()` holds, for up to `ms`, as file events can be slow to arrive.
local function settle_until(child, cond, ms)
    local deadline = vim.uv.hrtime() + (ms or 5000) * 1e6
    while not cond() and vim.uv.hrtime() < deadline do
        child:settle(50)
    end
    return cond()
end
-- Where the first thread of the current buffer is shown.
local function shown_at(child)
    return child:lua([[
        local Threads = require("parley.threads")
        return { Threads.range(0, Threads.for_buf(0)[1]) }
    ]])
end
local function live(child, t)
    return child:lua(
        [[
            local thread = require("parley.threads").get(...)
            return thread and { thread.first, thread.last, thread.rt.collapsed, thread.resolved } or vim.NIL
        ]],
        t.rt.dir,
        t.id
    )
end

return {
    {
        "a comment written to the file during a delayed save is kept",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            child:lua([[require("parley.threads").for_buf(0)[1].rt.with_agent = true]])
            child:keys("]r<leader>irhello<Esc>")
            change_file(t, function(thread)
                table.insert(thread.comments, { author = "Claude", time = "2026-01-02T00:00:00Z", lines = { "yes" } })
            end)
            child:settle(700)
            local saved = on_disk(t)
            H.eq(texts(saved), { "You: is this right?", "Claude: yes" })
            H.eq(saved.reply, { "hello" })
            H.eq(
                child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]),
                { "is this right?", "yes", "hello" }
            )
            H.ok(child:row("Claude  yes"), "the float does not show Claude's comment")
            H.ok(child:row("You (draft)  hello"), "the float does not show the reply")
            -- Answered while the cursor is in the thread: no longer with Claude, and not unread.
            H.eq(
                child:lua([[
                    local rt = require("parley.threads").for_buf(vim.fn.bufnr("a.lua"))[1].rt
                    return { rt.with_agent or false, rt.unread or false }
                ]]),
                { false, false }
            )
        end,
    },
    {
        "a save does not rewrite a thread file broken by hand",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            child:keys("]r<leader>irhello<Esc>")
            H.write(file_of(t), { "broken" })
            child:settle(700)
            H.eq(H.read(file_of(t)), { "broken" })
            -- Still pending: a flush tries again, and is not reported again.
            child:lua([[require("parley.threads").flush()]])
            H.eq(H.read(file_of(t)), { "broken" })
            local errs = notes_at(child, vim.log.levels.ERROR)
            H.eq(#errs, 1)
            H.has(errs[1][1], file_of(t))
        end,
    },
    {
        "both changed the reply: Jon's text is kept and he is told",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            child:keys("]r<leader>irmine<Esc>")
            change_file(t, function(thread)
                thread.reply = { "theirs" }
            end)
            child:settle(700)
            H.eq(on_disk(t).reply, { "mine" })
            local warns = notes_at(child, vim.log.levels.WARN)
            H.eq(#warns, 1)
            H.has(warns[1][1], "your text was kept")
        end,
    },
    {
        "what a save takes in while the cursor is in the code is marked unread and changed by Claude",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, kind = "review", comments = ASK, reply = { "draft" } })
            local child = start(p)
            change_file(t, function(thread)
                table.insert(thread.comments, { author = "Claude", time = "2026-01-02T00:00:00Z", lines = { "yes" } })
                thread.reply = { "better" }
            end)
            child:lua([[
                local Threads = require("parley.threads")
                Threads.set_resolved(Threads.for_buf(0)[1], true)
            ]])
            local saved = on_disk(t)
            H.eq(
                { texts(saved), saved.reply, saved.resolved },
                { { "You: is this right?", "Claude: yes" }, { "better" }, true }
            )
            H.eq(
                child:lua([[
                    local rt = require("parley.threads").for_buf(0)[1].rt
                    return { rt.unread or false, rt.changed or false }
                ]]),
                { true, true }
            )
        end,
    },
    {
        "a comment Claude writes appears in the open thread, marked unread",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            add_comment(t, "Claude", "looks fine")
            child:settle(EVENT_MS)
            H.ok(child:row("looks fine"), "the float does not show Claude's comment")
            H.has(line_with(child, "AI you and Claude"), "unread")
        end,
    },
    {
        "a reply from the tool shows in a running Neovim",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            local cmd = { vim.v.progpath, "--clean", "-l", H.root .. "/claude/skills/parley/parley.lua" }
            vim.list_extend(cmd, { "reply", t.id, "--dir", p.base })
            local res = vim.system(cmd, { cwd = p.root, text = true, stdin = "from the tool\n" }):wait()
            H.eq({ res.code, res.stderr }, { 0, "" })
            child:settle(EVENT_MS)
            H.ok(child:row("from the tool"), "the float does not show the tool's reply")
            H.has(line_with(child, "AI you and Claude"), "unread")
        end,
    },
    {
        "entering the thread clears unread",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            add_comment(t, "Claude", "looks fine")
            child:settle(EVENT_MS)
            H.has(line_with(child, "AI you and Claude"), "unread")
            child:keys("]rj")
            child:settle()
            H.ok(child:lua([[return require("parley.view").focused() ~= nil]]), "the cursor is not in the thread")
            local header = line_with(child, "AI you and Claude")
            H.ok(header and not header:find("unread", 1, true), ("the header still says unread: %s"):format(header))
        end,
    },
    {
        "an answer the watcher takes in is unread only when the cursor is not in its thread",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            local function unread()
                return child:lua([[
                    return require("parley.threads").for_buf(vim.fn.bufnr("a.lua"))[1].rt.unread or false
                ]])
            end
            child:keys("]rj")
            child:settle()
            H.ok(child:lua([[return require("parley.view").focused() ~= nil]]), "the cursor is not in the thread")
            add_comment(t, "Claude", "looks fine")
            H.ok(
                settle_until(child, function()
                    return child:row("looks fine") ~= nil
                end),
                "the float does not show Claude's comment"
            )
            H.eq(unread(), false)
            local header = line_with(child, "AI you and Claude")
            H.ok(header and not header:find("unread", 1, true), ("the header says unread: %s"):format(header))

            child:lua([[require("parley.view").leave(5)]])
            child:settle()
            add_comment(t, "Claude", "one more thing")
            H.ok(
                settle_until(child, function()
                    return child:row("one more thing") ~= nil
                end),
                "the float does not show Claude's second comment"
            )
            H.eq(unread(), true)
            H.has(line_with(child, "AI you and Claude"), "unread")
        end,
    },
    {
        "a thread Claude creates appears on its line",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            H.seed(p, { path = "a.lua", first = 12, comments = { { "Claude", "spotted this" } } })
            child:settle(EVENT_MS)
            local code = child:row("line 12")
            H.ok(code, "line 12 is not on screen")
            local header = child:screen()[code + 1]
            H.has(header, "AI you and Claude")
            H.has(header, "unread")
            H.ok(child:row("spotted this"), "the new thread's comment is not shown")
        end,
    },
    {
        "a thread file deleted by hand goes away",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            H.ok(child:row("is this right?"), "the thread is not shown")
            H.ok(os.remove(file_of(t)))
            child:settle(EVENT_MS)
            H.eq(child:row("is this right?"), nil)
            H.eq(child:row("you and Claude"), nil)
            H.eq(live(child, t), vim.NIL)
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 0)
        end,
    },
    {
        "Neovim's own save does not mark anything",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            count_merges(child)
            child:keys("]r<leader>irhello<Esc>")
            child:lua([[require("parley.view").leave(5)]])
            child:settle(400 + 2 * EVENT_MS)
            H.eq(on_disk(t).reply, { "hello" })
            local header = line_with(child, "AI you and Claude")
            H.ok(header and not header:find("unread", 1, true), ("the header says unread: %s"):format(header))
            H.eq(child:lua([[return _G.merged]]), 0)
        end,
    },
    {
        "a Claude edit of a GitLab draft shows as an undoable edit, marked changed by Claude",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, kind = "review", comments = ASK, reply = { "draft" } })
            local child = start(p)
            H.ok(child:row("You (draft)  draft"), "the draft is not shown")
            change_file(t, function(thread)
                thread.reply = { "better" }
            end)
            child:settle(EVENT_MS)
            H.ok(child:row("You (draft)  better"), "the float does not show Claude's text")
            H.has(line_with(child, "MR discussion"), "changed by Claude")
            child:keys("]rj")
            child:keys("u")
            child:settle()
            H.ok(child:row("You (draft)  draft"), "undo did not bring the draft back")
            H.eq(child:row("better"), nil)
        end,
    },
    {
        "a hand-broken file is reported once and the thread stays",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            H.write(file_of(t), { "broken" })
            child:settle(EVENT_MS)
            -- A second change to the same broken file is not reported again.
            H.write(file_of(t), { "broken", "still" })
            child:settle(EVENT_MS)
            local warns = notes_at(child, vim.log.levels.WARN)
            H.eq(#warns, 1)
            H.has(warns[1][1], file_of(t))
            H.ok(child:row("is this right?"), "the thread is no longer drawn")
            H.eq(H.read(file_of(t)), { "broken", "still" })
        end,
    },
    {
        "a thread file that cannot be looked at is reported and its thread stays",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            child:lua(
                [[
                    local dir, id = ...
                    local stat = vim.uv.fs_stat
                    vim.uv.fs_stat = function(path)
                        if path:find(id, 1, true) then
                            return nil, "EACCES: permission denied: " .. path, "EACCES"
                        end
                        return stat(path)
                    end
                    require("parley.threads").sync_file(dir, id)
                    vim.uv.fs_stat = stat
                ]],
                t.rt.dir,
                t.id
            )
            local warns = notes_at(child, vim.log.levels.WARN)
            H.eq(#warns, 1)
            H.has(warns[1][1], "EACCES")
            H.eq(live(child, t), { 5, 5, false, false })
            H.ok(child:row("is this right?"), "the thread is no longer drawn")
        end,
    },
    {
        "a thread moved and resolved in its file moves and folds",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            change_file(t, function(thread)
                thread.first, thread.last = 12, 12
            end)
            child:settle(EVENT_MS)
            H.eq(shown_at(child), { 12, 12 })
            local code = child:row("line 12")
            H.ok(code, "line 12 is not on screen")
            H.has(child:screen()[code + 1], "AI you and Claude")
            change_file(t, function(thread)
                thread.resolved = true
            end)
            child:settle(EVENT_MS)
            H.eq(live(child, t), { 12, 12, true, true })
            H.has(child:screen()[code + 1], "▸ AI")
        end,
    },
    {
        "threads written into a folder that did not exist show up",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = start(p)
            local dir = child:lua([[return require("parley.pane").of(0).dir]])
            H.eq(vim.fn.isdirectory(dir), 0)
            H.eq(child:lua([[return require("parley.watch").folders()]]), {})
            H.seed(p, { path = "a.lua", first = 12, comments = { { "Claude", "spotted this" } } })
            H.ok(
                settle_until(child, function()
                    return child:row("spotted this") ~= nil
                end),
                "the thread written into the new folder is not shown"
            )
            local code = assert(child:row("line 12"))
            H.has(child:screen()[code + 1], "unread")
            H.eq(child:lua([[return require("parley.watch").folders()]]), { dir })
        end,
    },
    {
        "a thread folder deleted and made again is watched again",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            H.ok(child:row("is this right?"), "the thread is not shown")
            H.eq(vim.fn.delete(t.rt.dir, "rf"), 0)
            H.ok(
                settle_until(child, function()
                    return child:row("is this right?") == nil
                end),
                "the thread of the deleted folder is still shown"
            )
            H.eq(child:lua([[return require("parley.watch").folders()]]), {})
            H.seed(p, { path = "a.lua", first = 12, comments = { { "Claude", "back again" } } })
            H.ok(
                settle_until(child, function()
                    return child:row("back again") ~= nil
                end),
                "the thread written into the folder made again is not shown"
            )
            H.eq(child:lua([[return require("parley.watch").folders()]]), { t.rt.dir })
        end,
    },
    {
        "a save takes in a move and a resolve as the watcher does",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            -- Without the watcher, only the save sees the change.
            child:lua([[require("parley.watch").stop_all()]])
            change_file(t, function(thread)
                thread.first, thread.last, thread.resolved = 12, 12, true
            end)
            child:lua([[
                local Threads = require("parley.threads")
                local thread = Threads.for_buf(0)[1]
                Threads.set_reply(thread, { "hello" })
                Threads.flush()
            ]])
            child:settle()
            H.eq(live(child, t), { 12, 12, true, true })
            H.eq(shown_at(child), { 12, 12 })
            H.eq(on_disk(t).reply, { "hello" })
        end,
    },
}
