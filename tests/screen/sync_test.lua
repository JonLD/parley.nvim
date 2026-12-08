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
local REVIEWER = "Rhea Viewer"
local GONE = "not on Fake any more"
--- Review thread `n` of request 7 on the made-up forge, on line `line` of a.lua at commit `head`, with `comments` given
--- as { author, text } pairs.
---@return parley.ForgeThread
local function review_thread(head, n, line, comments, fields)
    local list = {}
    for i, c in ipairs(comments) do
        local time = ("2026-12-02T16:%02d:00Z"):format(i)
        list[i] = { author = c[1], time = time, lines = { c[2] }, forge_id = 100 * n + i }
    end
    return vim.tbl_extend("force", {
        id = ("20261202T1647%02dZ-d%d"):format(n, n),
        path = "a.lua",
        side = "new",
        first = line,
        last = line,
        base = { commit = head, path = "a.lua" },
        resolved = false,
        comments = list,
        forge = {
            name = "fake",
            host = "forge.example",
            repo = "group/repo",
            number = 7,
            thread_id = "d" .. n,
            position = { line = line },
        },
    }, fields or {})
end
-- A child as `start` makes, for a project whose origin is on the made-up forge, which the child can load.
local function start_forge(p, opts)
    H.git(p.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
    local child = H.child(opts)
    child:lua(
        [[
            _G.notes = {}
            vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
            package.path = ... .. "/?.lua;" .. package.path
        ]],
        H.root
    )
    child:lua(
        [[
            local forge = { token = { ["forge.example"] = "t" }, auto_fetch = false }
            require("parley").setup({ dir = ..., save_delay_ms = 400, forge = forge })
        ]],
        p.base
    )
    H.map_action_keys(child)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:settle()
    return child
end
-- Fetches request 7 into the child from the made-up forge, which gives `threads`, and waits for the fetch to finish.
local function fetch_in(child, threads)
    child:lua(
        [[
            local request = { number = 7, title = "First", url = "https://forge.example/7", state = "open" }
            require("tests.forge_fake").install({ requests = { request }, threads = ... })
            _G.fetched = false
            require("parley.forge").fetch(vim.fn.bufnr("a.lua"), {
                done = function(_, err)
                    _G.fetched = err or true
                end,
            })
        ]],
        threads
    )
    H.ok(
        settle_until(child, function()
            return child:lua([[return _G.fetched]]) ~= false
        end),
        "the fetch did not finish"
    )
    H.eq(child:lua([[return _G.fetched]]), true)
    child:settle()
end
-- The screen row under the code line `text`: the header or summary of the thread on it.
local function under(child, text)
    local row = child:row(text)
    H.ok(row, text .. " is not on screen")
    return child:screen()[row + 1]
end
local function dir_of(child)
    return child:lua([[return require("parley.pane").of(vim.fn.bufnr("a.lua")).dir]])
end
-- Runs the tool's draft on thread `t` of `p` with `text`, as Claude would.
local function tool_draft(p, t, text)
    local cmd = { vim.v.progpath, "--clean", "-l", H.root .. "/claude/skills/parley/parley.lua" }
    vim.list_extend(cmd, { "draft", t.id, "--dir", p.base })
    local res = vim.system(cmd, { cwd = p.root, text = true, stdin = text }):wait()
    H.eq({ res.code, res.stderr }, { 0, "" })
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
            -- Without the watcher, only the save sees the change.
            child:lua([[require("parley.watch").stop_all()]])
            change_file(t, function(thread)
                table.insert(thread.comments, { author = "Claude", time = "2026-01-02T00:00:00Z", lines = { "yes" } })
                thread.reply = { "better" }
                thread.changed_by_claude = true
            end)
            -- Saves the thread as it is, so the save takes in what changed in its file.
            child:lua([[
                local Threads = require("parley.threads")
                local thread = Threads.for_buf(0)[1]
                Threads.set_reply(thread, thread.reply)
                Threads.flush()
            ]])
            local saved = on_disk(t)
            H.eq(
                { texts(saved), saved.reply, saved.resolved, saved.changed_by_claude },
                { { "You: is this right?", "Claude: yes" }, { "better" }, false, true }
            )
            H.eq(
                child:lua([[
                    local thread = require("parley.threads").for_buf(0)[1]
                    return { thread.rt.unread or false, thread.changed_by_claude or false }
                ]]),
                { true, true }
            )
        end,
    },
    {
        "a resolved local draft is not marked unread",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, kind = "review", comments = ASK, reply = { "draft" } })
            local child = start(p)
            -- Without the watcher, only the save sees the change.
            child:lua([[require("parley.watch").stop_all()]])
            change_file(t, function(thread)
                table.insert(thread.comments, { author = "Claude", time = "2026-01-02T00:00:00Z", lines = { "yes" } })
                thread.reply = { "better" }
                thread.changed_by_claude = true
            end)
            child:lua([[
                local Threads = require("parley.threads")
                Threads.set_resolved(Threads.for_buf(0)[1], true)
            ]])
            local saved = on_disk(t)
            H.eq(
                { texts(saved), saved.reply, saved.resolved, saved.changed_by_claude },
                { { "You: is this right?", "Claude: yes" }, { "better" }, true, true }
            )
            H.eq(
                child:lua([[
                    local thread = require("parley.threads").for_buf(0)[1]
                    return { thread.rt.unread or false, thread.changed_by_claude or false }
                ]]),
                -- Claude's comment is an answer, but a resolved review thread is not marked unread.
                { false, true }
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
                thread.changed_by_claude = true
            end)
            child:settle(EVENT_MS)
            H.ok(child:row("You (draft)  better"), "the float does not show Claude's text")
            H.has(line_with(child, "review thread"), "changed by Claude")
            child:keys("]rj")
            child:keys("u")
            child:settle()
            H.ok(child:row("You (draft)  draft"), "undo did not bring the draft back")
            H.eq(child:row("better"), nil)
        end,
    },
    {
        "a draft changed by the tool shows changed by Claude after a reload",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, kind = "review", comments = ASK, reply = { "draft" } })
            local child = start(p)
            tool_draft(p, t, "better\n")
            H.ok(
                settle_until(child, function()
                    return child:row("You (draft)  better") ~= nil
                end),
                "the float does not show Claude's text"
            )
            child:cmd("Parley reload")
            child:settle()
            H.ok(child:row("You (draft)  better"), "the draft is not shown after the reload")
            H.has(line_with(child, "review thread"), "changed by Claude")
        end,
    },
    {
        "having the cursor in a changed draft clears the mark in its file",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, kind = "review", comments = ASK, reply = { "draft" } })
            local child = start(p)
            tool_draft(p, t, "better\n")
            H.ok(
                settle_until(child, function()
                    local header = line_with(child, "review thread")
                    return header ~= nil and header:find("changed by Claude", 1, true) ~= nil
                end),
                "the header does not say changed by Claude"
            )
            H.eq(on_disk(t).changed_by_claude, true)
            child:keys("]rj")
            child:settle()
            H.ok(child:lua([[return require("parley.view").focused() ~= nil]]), "the cursor is not in the thread")
            local saved = on_disk(t)
            H.eq({ saved.changed_by_claude, saved.reply }, { nil, { "better" } })
            local header = line_with(child, "review thread")
            H.ok(
                header and not header:find("changed by Claude", 1, true),
                "the header still says it: " .. tostring(header)
            )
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
    {
        "a fetch draws each review thread under its line, unread unless resolved or only yours",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local head = H.git(p.root, "rev-parse", "HEAD")
            local child = start_forge(p, { lines = 40 })
            fetch_in(child, {
                review_thread(head, 1, 5, { { REVIEWER, "please rename" } }),
                review_thread(head, 2, 12, { { REVIEWER, "fine now" } }, { resolved = true }),
                review_thread(head, 3, 18, { { "You", "note to self" } }),
            })
            local header = under(child, "line 5")
            H.has(header, "change thread")
            H.has(header, "unread")
            H.ok(child:row(REVIEWER .. "  please rename"), "the reviewer's comment is not shown")
            local folded = under(child, "line 12")
            H.has(folded, "▸ FK change thread")
            H.ok(not folded:find("unread", 1, true), "the resolved thread is unread: " .. folded)
            local mine = under(child, "line 18")
            H.has(mine, "change thread")
            H.ok(not mine:find("unread", 1, true), "the thread only you wrote in is unread: " .. mine)
            H.eq(
                child:lua([[
                    return vim.tbl_map(function(t)
                        return { t.first, t.rt.unread or false, t.rt.collapsed }
                    end, require("parley.threads").for_buf(vim.fn.bufnr("a.lua")))
                ]]),
                { { 5, true, false }, { 12, false, true }, { 18, false, false } }
            )
        end,
    },
    {
        "a fetch while a reply is being typed keeps the typed text, beside the reviewer's new comment",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local head = H.git(p.root, "rev-parse", "HEAD")
            local child = start_forge(p)
            local a = review_thread(head, 1, 5, { { REVIEWER, "please rename" } })
            local b = review_thread(head, 2, 12, { { REVIEWER, "and this" } })
            fetch_in(child, { a, b })
            local dir = dir_of(child)
            child:keys("]r<leader>ir")
            child:keys("hello")
            H.eq(Store.read(dir, a.id).reply, nil)
            local answered = vim.deepcopy(a)
            local more = { author = REVIEWER, time = "2026-12-02T17:00:00Z", lines = { "any news?" }, forge_id = 999 }
            table.insert(answered.comments, more)
            fetch_in(child, { answered })
            H.eq(
                child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]),
                { "please rename", "any news?", "hello" }
            )
            H.eq(child:lua([[return vim.fn.mode()]]), "i")
            child:settle(700)
            local saved = assert(Store.read(dir, a.id))
            H.eq(texts(saved), { REVIEWER .. ": please rename", REVIEWER .. ": any news?" })
            H.eq(saved.reply, { "hello" })
            H.eq(H.read(dir .. "/" .. b.id .. ".md"), nil)
        end,
    },
    {
        "a second fetch that adds a comment to a thread the cursor is not in marks it unread",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local head = H.git(p.root, "rev-parse", "HEAD")
            local child = start_forge(p)
            local a = review_thread(head, 1, 5, { { REVIEWER, "please rename" } })
            local b = review_thread(head, 2, 12, { { REVIEWER, "and this" } })
            fetch_in(child, { a, b })
            child:lua([[
                local Threads = require("parley.threads")
                for _, thread in ipairs(Threads.for_buf(0)) do
                    Threads.read(thread)
                end
            ]])
            child:settle()
            H.ok(not under(child, "line 12"):find("unread", 1, true), "the thread is still unread")
            local answered = vim.deepcopy(b)
            local more = { author = REVIEWER, time = "2026-12-02T17:00:00Z", lines = { "any news?" }, forge_id = 999 }
            table.insert(answered.comments, more)
            fetch_in(child, { a, answered })
            H.has(under(child, "line 12"), "unread")
            H.ok(not under(child, "line 5"):find("unread", 1, true), "the unchanged thread is unread")
        end,
    },
    {
        "a new forge comment in a resolved fetched thread marks it unread",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local head = H.git(p.root, "rev-parse", "HEAD")
            local child = start_forge(p, { lines = 40 })
            local b = review_thread(head, 2, 12, { { REVIEWER, "fine now" } }, { resolved = true })
            fetch_in(child, { b })
            local folded = under(child, "line 12")
            H.has(folded, "▸ FK change thread")
            H.ok(not folded:find("unread", 1, true), "the resolved thread is unread: " .. folded)
            local answered = vim.deepcopy(b)
            local more = { author = REVIEWER, time = "2026-12-02T17:00:00Z", lines = { "one more" }, forge_id = 999 }
            table.insert(answered.comments, more)
            fetch_in(child, { answered })
            folded = under(child, "line 12")
            H.has(folded, "▸ FK change thread")
            H.has(folded, "unread")
        end,
    },
    {
        "a resolved review thread new to the folder is not unread",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            local forge = { name = "fake", host = "forge.example", repo = "group/repo", number = 7, thread_id = "d2" }
            forge.position = { line = 12 }
            local t = H.seed(p, {
                path = "a.lua",
                first = 12,
                kind = "review",
                comments = { { REVIEWER, "fine now" } },
                resolved = true,
                forge = forge,
            })
            H.ok(
                settle_until(child, function()
                    local row = child:row("line 12")
                    return row ~= nil and child:screen()[row + 1]:find("review thread", 1, true) ~= nil
                end),
                "the new thread is not shown"
            )
            local folded = under(child, "line 12")
            H.has(folded, "▸ RV review thread")
            H.ok(not folded:find("unread", 1, true), "the resolved thread is unread: " .. folded)
            H.eq(live(child, t), { 12, 12, true, true })
        end,
    },
    {
        "a fetched thread whose line is rewritten and saved stays outdated until the forge moves it",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local head = H.git(p.root, "rev-parse", "HEAD")
            local draft = H.seed(p, { path = "a.lua", first = 6, kind = "review", reply = { "mine" } })
            local child = start_forge(p, { lines = 40 })
            local a = review_thread(head, 1, 5, { { REVIEWER, "please rename" } })
            fetch_in(child, { a })
            local dir = dir_of(child)
            child:lua([[vim.api.nvim_buf_set_lines(0, 4, 6, false, { "line five", "line six" })]])
            child:cmd("write")
            child:settle()
            local saved = assert(Store.read(dir, a.id))
            H.eq(saved.outdated, "outdated")
            H.ok(saved.base.snapshot, "the thread was not rebased")
            H.has(under(child, "line five"), "outdated")
            H.eq(assert(Store.read(dir, draft.id)).outdated, false)

            fetch_in(child, { a })
            H.eq(assert(Store.read(dir, a.id)).outdated, "outdated")
            H.has(under(child, "line five"), "outdated")

            local moved = vim.deepcopy(a)
            moved.first, moved.last, moved.forge.position = 8, 8, { line = 8 }
            fetch_in(child, { moved })
            saved = assert(Store.read(dir, a.id))
            H.eq({ saved.outdated, saved.base, saved.first }, { false, a.base, 8 })
            local header = under(child, "line 8")
            H.has(header, "change thread")
            H.ok(not header:find("outdated", 1, true), "the moved thread is still outdated: " .. header)
        end,
    },
    {
        "a review thread gone from the forge with your unsent reply stays marked, placed again and saved",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local head = H.git(p.root, "rev-parse", "HEAD")
            local child = start_forge(p, { lines = 40 })
            local a = review_thread(head, 1, 5, { { REVIEWER, "please rename" } })
            local b = review_thread(head, 2, 12, { { REVIEWER, "and this" } })
            fetch_in(child, { a, b })
            local dir = dir_of(child)
            child:keys("]r<leader>irmy draft<Esc>")
            child:lua([[require("parley.view").leave(5)]])
            child:settle(700)
            H.eq(Store.read(dir, a.id).reply, { "my draft" })
            fetch_in(child, { b })
            H.eq(assert(Store.read(dir, a.id)).outdated, GONE)
            H.has(under(child, "line 5"), GONE)

            child:lua([[vim.api.nvim_buf_set_lines(0, 29, 30, false, { "line thirty" })]])
            child:cmd("write")
            child:settle()
            H.eq(assert(Store.read(dir, a.id)).outdated, GONE)
            H.has(under(child, "line 5"), GONE)

            child:lua([[require("parley.threads").reload()]])
            child:settle()
            H.has(under(child, "line 5"), GONE)
        end,
    },
    {
        "a fetch that drops the review thread a reply is being typed in keeps the typed text and its file",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local head = H.git(p.root, "rev-parse", "HEAD")
            local child = start_forge(p)
            local a = review_thread(head, 1, 5, { { REVIEWER, "please rename" } })
            local b = review_thread(head, 2, 12, { { REVIEWER, "and this" } })
            fetch_in(child, { a, b })
            local dir = dir_of(child)
            child:keys("]r<leader>ir")
            child:keys("hello")
            H.eq(Store.read(dir, a.id).reply, nil)
            fetch_in(child, { b })
            H.eq(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), { "please rename", "hello" })
            local saved = assert(Store.read(dir, a.id))
            H.eq({ saved.reply, saved.outdated }, { { "hello" }, GONE })
        end,
    },
}
