local Config = require("parley.config")
local Diff = require("parley.forge.diff")
local Fake = require("tests.forge_fake")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local H = require("tests.harness")
local Post = require("parley.forge.post")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Util = require("parley.util")
local Write = require("parley.forge.write")

-- A token no message would hold by chance.
local TOKEN = "s3cret-TOKEN"
local REMOTE = "git@forge.example:group/repo.git"
-- A commit id no repo of these tests has.
local UNKNOWN = "0123456789abcdef0123456789abcdef01234567"

---@param n integer
---@param word string
---@return string[]
local function numbered(n, word)
    local out = {}
    for i = 1, n do
        out[i] = ("%s %d"):format(word, i)
    end
    return out
end

-- The `forge.post` of the test running: "comment" unless `with_post` is told otherwise, as most tests here post as
-- comments; nil for the default.
local post_mode = "comment" ---@type string|nil

local function set_forge(p)
    local forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false, post = post_mode }
    Config.setup({ dir = p.base, forge = forge })
end

--- A project on the made-up forge whose a.lua has a base commit, "line 1..20", and a head commit that adds "new A"
--- after line 5 and rewrites line 15; src/c.lua's head rewrites its line 2 of "c 1..6"; src/b.lua is the same in
--- both. `p.file` is a.lua's diff as the forge gives it, `p.file_c` src/c.lua's.
local function project()
    local lines = numbered(20, "line")
    local p = H.project({ ["a.lua"] = lines, ["src/b.lua"] = numbered(6, "b"), ["src/c.lua"] = numbered(6, "c") })
    p.old = H.git(p.root, "rev-parse", "HEAD")
    local head = vim.list_slice(lines, 1, 5)
    table.insert(head, "new A")
    vim.list_extend(head, vim.list_slice(lines, 6, 20))
    head[16] = "changed 15"
    p.lines = head
    H.write(p.root .. "/a.lua", head)
    local c = numbered(6, "c")
    c[2] = "changed c2"
    H.write(p.root .. "/src/c.lua", c)
    H.commit(p.root)
    p.head = H.git(p.root, "rev-parse", "HEAD")
    H.git(p.root, "remote", "add", "origin", REMOTE)
    set_forge(p)
    p.dir = assert(Store.locate(p.root)).dir
    p.refs = { base_sha = p.old, start_sha = p.old, head_sha = p.head }
    ---@type parley.ForgeFileDiff
    p.file = {
        old_path = "a.lua",
        new_path = "a.lua",
        new_file = false,
        deleted_file = false,
        renamed_file = false,
        diff = H.git(p.root, "diff", p.old, p.head, "--", "a.lua"),
    }
    ---@type parley.ForgeFileDiff
    p.file_c = {
        old_path = "src/c.lua",
        new_path = "src/c.lua",
        new_file = false,
        deleted_file = false,
        renamed_file = false,
        diff = H.git(p.root, "diff", p.old, p.head, "--", "src/c.lua"),
    }
    return p
end

--- Request 7, open, at `p`'s commits, with `fields` over that.
---@return parley.ForgeRequest
local function request(p, fields)
    local url = "https://forge.example/group/repo/7"
    return vim.tbl_extend(
        "force",
        { number = 7, title = "First", url = url, state = "open", refs = p.refs },
        fields or {}
    )
end

--- Writes the request file of request 7 in `p`'s thread folder, as a fetch of it would.
local function store_request(p)
    local file = vim.tbl_extend("force", request(p), {
        forge = "fake",
        host = "forge.example",
        repo = "group/repo",
        fetched = "2026-12-08T09:00:00Z",
    })
    assert(Store.write_request(p.dir, file))
end

local STAMP = { name = "fake", host = "forge.example", repo = "group/repo" }

--- Review thread d1 of request 7 as the forge gives it: a reviewer's note on line 3 of a.lua at the head commit, and
--- `mine`, the comments of yours the forge holds in it.
---@param mine? parley.ForgeComment[]
---@return parley.ForgeThread
local function d1(p, mine)
    local comments = { { author = "Rhea Viewer", time = "2026-12-08T09:00:00Z", lines = { "note" }, forge_id = 100 } }
    vim.list_extend(comments, mine or {})
    return {
        id = "20261208T090000Z-d001",
        path = "a.lua",
        side = "new",
        first = 3,
        last = 3,
        base = { commit = p.head, path = "a.lua" },
        resolved = false,
        comments = comments,
        forge = vim.tbl_extend("force", STAMP, { number = 7, thread_id = "d1", position = { line = 3 } }),
    }
end

local WRITES = { post = true, reply = true, comment = true, resolve = true }

--- The review threads the made-up forge holds after the calls made so far: d1, with each reply posted to it, and a
--- review thread for each new one posted, a pending one for a pending post, whose comments are pending and have no
--- time, as a forge may give none. With `writes` false, d1 only, as when no write reached it.
---@return parley.ForgeThread[]
local function on_forge(p, writes)
    local mine, list, n = {}, {}, 0
    for _, call in ipairs(Fake.calls) do
        if WRITES[call[1]] then
            n = n + 1
        end
        local time = ("2026-12-08T10:00:%02dZ"):format(n)
        if writes ~= false and call[1] == "reply" then
            local pending = call[6].pending
            local comment = { author = "You", time = not pending and time or nil, lines = call[5], forge_id = n }
            comment.pending = pending
            table.insert(mine, comment)
        elseif writes ~= false and call[1] == "post" then
            local draft, pending = call[4], call[5].pending
            local comment = { author = "You", time = not pending and time or nil, lines = draft.lines, forge_id = n }
            comment.pending = pending
            table.insert(list, {
                id = ("20261208T1000%02dZ-p%03d"):format(n, n),
                path = draft.new_path,
                side = "new",
                first = draft.first.new_line,
                last = draft.last.new_line,
                base = { commit = p.head, path = draft.new_path },
                resolved = false,
                comments = { comment },
                forge = vim.tbl_extend(
                    "force",
                    STAMP,
                    { number = 7, thread_id = (pending and "pending-" or "thread-") .. n, position = { n = n } },
                    { pending = pending }
                ),
            })
        end
    end
    table.insert(list, 1, d1(p, mine))
    return list
end

--- What the made-up forge answers: request 7 at `p`'s commits, the diffs of a.lua and src/c.lua, and the review
--- threads `on_forge` gives, with `fields` over that.
---@param fields? parley.FakeForgeSpec
---@return parley.FakeForgeSpec
local function serve(p, fields)
    return vim.tbl_extend("force", {
        requests = { request(p) },
        diffs = { p.file, p.file_c },
        threads = function()
            return on_forge(p)
        end,
    }, fields or {})
end

--- Thread d1 written into `p`'s thread folder as a fetch would, with the unsent reply `reply`, and loaded.
---@return parley.Thread
local function fetched(p, reply)
    local result = Forge.apply(p.dir, assert(Store.read_request(p.dir)), { d1(p) })
    H.eq(result.errors, {})
    local id = d1(p).id
    assert(Store.update(p.dir, id, function(thread)
        thread.reply = reply
        return thread, Store.quote(p.dir, thread)
    end))
    Threads.all(p.dir)
    return assert(Threads.get(p.dir, id))
end

--- A review draft on `spec`'s lines of a.lua (or `spec.path`), stamped with the forge unless `spec.forge` is false,
--- with the reply "hello", seeded and loaded.
---@return parley.Thread
local function draft(p, spec)
    local fields = vim.tbl_extend("force", { path = "a.lua", kind = "review", reply = { "hello" } }, spec)
    if spec.forge == nil then
        fields.forge = STAMP
    elseif spec.forge == false then
        fields.forge = nil
    end
    local seeded = H.seed(p, fields)
    set_forge(p)
    Threads.all(p.dir)
    Threads.sync_dir(p.dir)
    return assert(Threads.get(p.dir, seeded.id))
end

local function on_disk(p, id)
    return (Store.read(p.dir, id))
end

-- The notifications of the test running, as { msg, level }.
local notes = {}

---@return string[]
local function messages()
    return vim.tbl_map(function(note)
        return note[1]
    end, notes)
end

---@return string[]
local function call_names()
    return vim.tbl_map(function(call)
        return call[1]
    end, Fake.calls)
end

--- Runs `body` with a project of its own, request 7 stored in its thread folder unless `opts.stored` is false, the
--- made-up forge answering `serve(p, opts.spec)`, `forge.post` set to `opts.mode` ("comment" when nil, the default
--- when false), and every notification kept in `notes`, none holding the token; then puts everything back.
local function with_post(opts, body)
    if opts.mode == false then
        post_mode = nil
    else
        post_mode = opts.mode or "comment"
    end
    local p = project()
    if opts.stored ~= false then
        store_request(p)
    end
    Fake.install(serve(p, opts.spec))
    notes = {}
    local leaked = false
    local notify, select, ask, update, now = vim.notify, vim.ui.select, Util.ask, Store.update, Format.now
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
        leaked = leaked or tostring(msg):find(TOKEN, 1, true) ~= nil
    end
    local ok, err = pcall(body, p)
    vim.notify, vim.ui.select, Util.ask, Store.update, Format.now = notify, select, ask, update, now
    Fake.uninstall()
    post_mode = "comment"
    Config.setup()
    assert(ok, err)
    H.eq(leaked, false, "a message held the token")
end

--- Waits until no flow claims `p`'s thread folder, then a little longer for anything that would follow.
local function wait_idle(p)
    H.ok(
        vim.wait(5000, function()
            local claim = Flow._folder(p.dir)
            return #claim.writes == 0 and not claim.fetch and not claim.waiting
        end),
        "the post did not end"
    )
    vim.wait(50)
end

--- Gives each answer the made-up forge holds, as it comes, until no flow claims `p`'s thread folder.
local function release(p)
    local given = 0
    H.ok(
        vim.wait(5000, function()
            while given < #Fake.held do
                given = given + 1
                Fake.held[given]()
            end
            local claim = Flow._folder(p.dir)
            return #claim.writes == 0 and not claim.fetch and not claim.waiting
        end),
        "the post did not end"
    )
    vim.wait(50)
end

--- Posts `thread` from `p`'s checkout and waits for the post and the fetch after it.
local function post(p, thread)
    Post.one(thread, { toplevel = p.root })
    wait_idle(p)
end

--- Checks that `thread`'s draft is as it was before it was posted: its reply kept, no mark in its file or in memory.
local function kept(p, thread, reply)
    local file = assert(on_disk(p, thread.id))
    H.eq({ file.reply, file.posting }, { reply or { "hello" }, nil })
    local live = assert(Threads.get(p.dir, thread.id))
    H.eq({ live.posting, live.rt.post_running }, { nil, nil })
end

--- The notification whose message holds `plain`, or an error.
---@return { [1]: string, [2]: integer }
local function note_with(plain)
    for _, note in ipairs(notes) do
        if note[1]:find(plain, 1, true) then
            return note
        end
    end
    error(("no message holds %q: %s"):format(plain, vim.inspect(notes)))
end

--- Runs the tool's `draft` on thread `id` in this process, as Claude would, with `text` as its standard input.
---@return integer code, string stderr
local function tool_draft(p, id, text)
    local errs = {}
    local io = {
        stdin = function()
            return text
        end,
        out = function() end,
        err = function(s)
            table.insert(errs, s)
        end,
    }
    local cwd = vim.fn.getcwd()
    vim.fn.chdir(p.root)
    local ran, code = pcall(require("parley.cli").main, { "draft", id, "--dir", p.base }, io)
    vim.fn.chdir(cwd)
    assert(ran, code)
    return code, table.concat(errs)
end

--- Answers post all's question with `yes`, after running `during`, as if it were done while the question waits.
--- Gives a table that holds the question asked last, how many were asked, and the messages said before the first.
---@param yes boolean
---@param during? fun()
---@return { question?: string, count?: integer, said?: string[] }
local function confirm(yes, during)
    local asked = {}
    Util.ask = function(question)
        asked.question, asked.count = question, (asked.count or 0) + 1
        asked.said = asked.said or messages()
        if during then
            during()
        end
        return yes
    end
    return asked
end

--- The calls' posted lines, in order.
---@return string[][]
local function posted_lines()
    local out = {}
    for _, call in ipairs(Fake.calls) do
        if call[1] == "post" then
            table.insert(out, call[4].lines)
        end
    end
    return out
end

--- A clock that stands still but for `clock.shift` seconds, so each time is exact; `with_post` puts it back.
---@return { base: integer, shift: integer }
local function frozen_clock()
    local clock = { base = assert(Format.seconds(Format.now())), shift = 0 }
    Format.now = function()
        return os.date("!%Y-%m-%dT%H:%M:%SZ", clock.base + clock.shift) --[[@as string]]
    end
    return clock
end

--- Writes `changed_by_claude` into `t`'s file, as the tool's `draft` does, and lets Neovim take it in.
local function claude_changed(p, t)
    assert(Store.update(p.dir, t.id, function(thread)
        thread.changed_by_claude = true
        return thread, Store.quote(p.dir, thread)
    end))
    Threads.sync_file(p.dir, t.id)
end

--- The review threads `on_forge` gives but review thread `thread_id`, as when that post never reached the forge.
local function forge_without(p, thread_id)
    return function()
        return vim.tbl_filter(function(thread)
            return thread.forge.thread_id ~= thread_id
        end, on_forge(p))
    end
end

--- Three drafts, made out of order: "third" on line 2 of src/c.lua, "second" on line 10 of a.lua, "first" on line 6.
---@return parley.Thread first, parley.Thread second, parley.Thread third
local function three(p)
    local third = draft(p, { path = "src/c.lua", first = 2, reply = { "third" } })
    local second = draft(p, { first = 10, reply = { "second" } })
    local first = draft(p, { first = 6, reply = { "first" } })
    return first, second, third
end

--- Posts all of `p`'s drafts from its checkout.
local function post_all(p)
    Post.all(p.dir, { toplevel = p.root })
end

--- Resolves or unresolves `thread` from `p`'s checkout and waits for the flow and the fetch after it.
local function resolve(p, thread)
    require("parley.forge.resolve").toggle(thread, { toplevel = p.root })
    wait_idle(p)
end

--- The review threads `on_forge` gives, d1 resolved as the last resolve call reaching the forge left it, or as
--- `landed` says when it is given.
---@param landed? boolean
local function resolving(p, landed)
    return function()
        local list = on_forge(p)
        for _, call in ipairs(Fake.calls) do
            if call[1] == "resolve" then
                list[1].resolved = call[5]
            end
        end
        if landed ~= nil then
            list[1].resolved = landed
        end
        return list
    end
end

--- `given` written into `p`'s thread folder as a fetch would, then changed by `change`, and loaded.
---@param given parley.ForgeThread
---@param change fun(thread: parley.Thread)
---@return parley.Thread
local function written(p, given, change)
    H.eq(Forge.apply(p.dir, assert(Store.read_request(p.dir)), { given }).errors, {})
    assert(Store.update(p.dir, given.id, function(thread)
        change(thread)
        return thread, Store.quote(p.dir, thread)
    end))
    Threads.all(p.dir)
    return assert(Threads.get(p.dir, given.id))
end

--- Takes your pending comment `id` out of `thread`'s comments into its reply as `:Parley edit` does, the reply then
--- changed to `lines`.
---@param thread parley.Thread
---@param id integer
---@param lines string[]
local function edit(thread, id, lines)
    thread.comments = vim.tbl_filter(function(comment)
        return comment.forge_id ~= id
    end, thread.comments)
    thread.reply, thread.editing = lines, { comment_id = id }
end

-- Your pending comment 50 in review thread d1, as the forge gives it.
local MINE = { author = "You", lines = { "old" }, forge_id = 50, pending = true }

--- Thread d1 holding your pending comment 50, written as a fetch would, then taken back into its reply as `:Parley
--- edit` takes it and changed to "new text"; loaded.
---@return parley.Thread
local function editing(p)
    return written(p, d1(p, { vim.deepcopy(MINE) }), function(thread)
        edit(thread, 50, { "new text" })
    end)
end

--- The review threads the made-up forge holds: d1 with your pending comment 50, holding the text of the last call to
--- edit it, "old" before any.
local function edited(p)
    return function()
        local lines = MINE.lines
        for _, call in ipairs(Fake.calls) do
            if call[1] == "edit_pending" then
                lines = call[5]
            end
        end
        return { d1(p, { vim.tbl_extend("force", MINE, { lines = lines }) }) }
    end
end

--- A pending new review thread on line 3 of a.lua as the forge gives it: stand-in id "pending-9", your pending
--- comment 9.
---@return parley.ForgeThread
local function pending_new(p)
    local thread = d1(p)
    thread.id = "20261208T090000Z-p009"
    thread.comments = { { author = "You", lines = { "mine" }, forge_id = 9, pending = true } }
    thread.forge = vim.tbl_extend("force", thread.forge, { thread_id = "pending-9", pending = true })
    return thread
end

return {
    {
        "a reply is posted and the thread refetched",
        function()
            with_post({}, function(p)
                local t = fetched(p, { "hello", "" })
                post(p, t)
                H.eq(call_names(), { "request", "reply", "user", "request", "threads" })
                H.eq(Fake.calls[1][3], 7)
                H.eq({ Fake.calls[2][4], Fake.calls[2][5], Fake.calls[2][6] }, { "d1", { "hello" }, {} })
                local file = assert(on_disk(p, t.id))
                local last = file.comments[#file.comments]
                H.eq({ last.author, last.lines, last.forge_id }, { "You", { "hello" }, 1 })
                H.eq({ file.reply, file.posting }, { nil, nil })
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.reply, live.posting, live.rt.post_running }, { nil, nil, nil })
                H.eq(notes, { { "parley: posted your reply to #7", vim.log.levels.INFO } })
            end)
        end,
    },
    {
        "a new thread on a line in the diff is posted at its paired lines",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6 })
                post(p, t)
                H.eq(call_names(), { "request", "diff", "post", "user", "request", "threads" })
                local sent = Fake.calls[3][4]
                local at = assert(Diff.pair(p.file, "new", 6))
                H.eq(at, { new_line = 6, kind = "added" })
                H.eq(
                    sent,
                    { old_path = "a.lua", new_path = "a.lua", side = "new", first = at, last = at, lines = { "hello" } }
                )
                H.eq(Fake.calls[3][3].refs, p.refs)
                H.eq(Fake.calls[3][5], {})
                local file = assert(on_disk(p, t.id))
                H.eq({ file.forge.thread_id, file.forge.number }, { "thread-1", 7 })
                H.eq(#file.comments, 1)
                H.eq(
                    { file.comments[1].author, file.comments[1].lines, file.comments[1].forge_id },
                    { "You", { "hello" }, 1 }
                )
                H.eq({ file.reply, file.posting }, { nil, nil })
                -- The fetch after found the file by its review thread, so no second file was written.
                H.eq(#Store.load(p.dir), 2)
                H.eq(messages(), { "parley: posted a review thread on line 6 of a.lua to #7" })
            end)
        end,
    },
    {
        "a range is posted with both ends",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 5, last = 7 })
                post(p, t)
                local sent = Fake.calls[3][4]
                H.eq(sent.first, { old_line = 5, new_line = 5, kind = "unmodified" })
                H.eq(sent.last, { old_line = 6, new_line = 7, kind = "unmodified" })
                H.eq(sent.first, Diff.pair(p.file, "new", 5))
                H.eq(sent.last, Diff.pair(p.file, "new", 7))
                H.eq(messages(), { "parley: posted a review thread on lines 5-7 of a.lua to #7" })
            end)
        end,
    },
    {
        "a draft whose lines moved is posted where they are in the request's head",
        function()
            with_post({}, function(p)
                -- Written before "new A" was added: its line 7 is the head's line 8.
                local text = vim.deepcopy(p.lines)
                table.remove(text, 6)
                local t = draft(p, { first = 7, text = text })
                post(p, t)
                H.eq(Fake.calls[3][4].first, { old_line = 7, new_line = 8, kind = "unmodified" })
            end)
        end,
    },
    {
        "a draft saved as outdated is refused, though its text now is the request's head",
        function()
            for _, word in ipairs({ "lines removed", "position unsure" }) do
                with_post({}, function(p)
                    -- As a save leaves a draft whose lines were deleted: on the line they collapsed to, of a new base.
                    local t = draft(p, { first = 9, outdated = word })
                    post(p, t)
                    H.eq(call_names(), { "request", "diff" })
                    local note = note_with(("the draft on line 9 of a.lua is marked '%s'"):format(word))
                    H.eq(note[2], vim.log.levels.WARN)
                    kept(p, t)
                end)
            end
        end,
    },
    {
        "a draft saved as outdated on a file outside the diff is refused, not offered as a general comment",
        function()
            with_post({}, function(p)
                local t = draft(p, { path = "src/b.lua", first = 3, outdated = "lines removed" })
                local asked = false
                vim.ui.select = function(_, _, cb)
                    asked = true
                    cb(nil, nil)
                end
                post(p, t)
                H.eq(asked, false)
                H.eq(call_names(), { "request", "diff" })
                local note = note_with("the draft on line 3 of src/b.lua is marked 'lines removed'")
                H.eq(note[2], vim.log.levels.WARN)
                kept(p, t)
            end)
            with_post({}, function(p)
                local t = draft(p, { path = "src/b.lua", first = 3, outdated = "lines removed" })
                local asked = confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq({ call_names(), asked.question }, { { "request", "diff" }, nil })
                local msg = "parley: nothing to post to #7; left out:\n  src/b.lua line 3: the draft on line 3 of "
                    .. "src/b.lua is marked 'lines removed': its lines are not the ones it was written on"
                H.eq(notes, { { msg, vim.log.levels.WARN } })
                kept(p, t)
            end)
        end,
    },
    {
        "a draft whose line differs from the request's head is refused",
        function()
            with_post({}, function(p)
                local text = vim.deepcopy(p.lines)
                text[6] = "new A, as typed here"
                local t = draft(p, { first = 5, last = 7, text = text })
                post(p, t)
                H.eq(call_names(), { "request", "diff" })
                local note = note_with("line 6 of a.lua differs from the head of #7")
                H.eq(note[2], vim.log.levels.WARN)
                kept(p, t)
            end)
        end,
    },
    {
        "a draft whose range has a line added inside it at the request's head is refused",
        function()
            with_post({}, function(p)
                -- Written before "new A" was added between its two lines.
                local text = vim.deepcopy(p.lines)
                table.remove(text, 6)
                local t = draft(p, { first = 5, last = 6, text = text })
                post(p, t)
                H.eq(call_names(), { "request", "diff" })
                local note = note_with("lines were added inside lines 5-6 of a.lua in the head of #7")
                H.eq(note[2], vim.log.levels.WARN)
                kept(p, t)
            end)
        end,
    },
    {
        "a draft on a commit not in the repo is refused",
        function()
            with_post({}, function(p)
                local refs = { base_sha = p.old, start_sha = p.old, head_sha = UNKNOWN }
                Fake.install(serve(p, { requests = { request(p, { refs = refs }) } }))
                local t = draft(p, { first = 6 })
                post(p, t)
                H.eq(call_names(), { "request", "diff" })
                local note = note_with("git fetch may bring it")
                H.has(note[1], UNKNOWN:sub(1, 12))
                H.eq(note[2], vim.log.levels.WARN)
                kept(p, t)
            end)
        end,
    },
    {
        "a request with no commit ids refuses a new thread before asking for its diff",
        function()
            with_post({}, function(p)
                local refs = { base_sha = p.old, head_sha = p.head }
                Fake.install(serve(p, { requests = { request(p, { refs = refs }) } }))
                local t = draft(p, { first = 6 })
                post(p, t)
                H.eq(call_names(), { "request" })
                H.eq(note_with("gave no commit ids for #7")[2], vim.log.levels.ERROR)
                kept(p, t)
            end)
        end,
    },
    {
        "a draft on a file outside the diff offers a general comment",
        function()
            with_post({}, function(p)
                local t = draft(p, { path = "src/b.lua", first = 3, last = 4 })
                local asked
                vim.ui.select = function(items, opts, cb)
                    asked = { items = items, prompt = opts.prompt }
                    cb(items[1], 1)
                end
                post(p, t)
                H.has(asked.prompt, "src/b.lua is not among the files #7 changes")
                H.eq(asked.items[1], "Post it as a general comment")
                H.eq(call_names(), { "request", "diff", "comment", "user", "request", "threads" })
                H.eq(Fake.calls[3][4], { "On `src/b.lua` lines 3-4:", "", "hello" })
                H.eq(Fake.calls[3][5], {})
                H.eq(on_disk(p, t.id), nil)
                H.eq(Threads.get(p.dir, t.id), nil)
                H.has(messages()[1], "posted the draft as a general comment on #7")
            end)
        end,
    },
    {
        "a draft outside the diff stays a draft when no general comment is chosen",
        function()
            with_post({}, function(p)
                local t = draft(p, { path = "src/b.lua", first = 3 })
                vim.ui.select = function(_, _, cb)
                    cb(nil, nil)
                end
                post(p, t)
                H.eq(call_names(), { "request", "diff" })
                kept(p, t)
            end)
        end,
    },
    {
        "an unsent failure leaves the draft as it was",
        function()
            local fail = { call = "reply", err = "could not connect", unsent = true }
            with_post({ spec = { fail = fail } }, function(p)
                local t = fetched(p, { "hello" })
                post(p, t)
                H.eq(call_names(), { "request", "reply" })
                local note = note_with("could not connect")
                H.eq(note[2], vim.log.levels.ERROR)
                H.has(note[1], "the draft is kept")
                kept(p, t)
            end)
        end,
    },
    {
        "a 4xx failure leaves the draft as it was",
        function()
            local fail = { call = "post", err = "HTTP 422", status = 422 }
            with_post({ spec = { fail = fail } }, function(p)
                local t = draft(p, { first = 6 })
                post(p, t)
                H.eq(call_names(), { "request", "diff", "post" })
                H.eq(note_with("HTTP 422")[2], vim.log.levels.ERROR)
                kept(p, t)
            end)
        end,
    },
    {
        "an unknown outcome keeps the mark and fetches",
        function()
            for _, fail in ipairs({
                { call = "reply", err = "HTTP 502", status = 502 },
                { call = "reply", err = "the connection was reset" },
            }) do
                with_post({}, function(p)
                    -- The forge's list after it does not hold the reply.
                    local threads = function()
                        return on_forge(p, false)
                    end
                    Fake.install(serve(p, { fail = fail, threads = threads }))
                    local t = fetched(p, { "hello" })
                    post(p, t)
                    H.eq(call_names(), { "request", "reply", "user", "request", "threads" })
                    local note = note_with("may have been posted")
                    H.has(note[1], fail.err)
                    H.eq(note[2], vim.log.levels.WARN)
                    local file = assert(on_disk(p, t.id))
                    H.eq(file.reply, { "hello" })
                    H.eq(file.posting and file.posting.lines, { "hello" })
                    local live = assert(Threads.get(p.dir, t.id))
                    H.eq({ live.posting and live.posting.lines, live.rt.post_running }, { { "hello" }, nil })
                end)
            end
        end,
    },
    {
        "a post with no answer in time may have been posted",
        function()
            with_post({}, function(p)
                -- The forge's list after it does not hold the post.
                local threads = function()
                    return on_forge(p, false)
                end
                Fake.install(serve(p, { hold = "post", threads = threads }))
                local limit = Flow._write_limit_ms
                Flow._write_limit_ms = 50
                local ok, err = pcall(function()
                    local t = draft(p, { first = 6 })
                    post(p, t)
                    H.has(note_with("may have been posted")[1], "Fake gave no answer in time")
                    local file = assert(on_disk(p, t.id))
                    H.eq(file.reply, { "hello" })
                    H.eq(file.posting and file.posting.paths, { "a.lua" })
                end)
                Flow._write_limit_ms = limit
                assert(ok, err)
            end)
        end,
    },
    {
        "a mark's minute runs from when the outcome became unknown, not from the key press",
        function()
            with_post({}, function(p)
                -- The forge's list after it does not hold the post.
                local threads = function()
                    return on_forge(p, false)
                end
                Fake.install(serve(p, { hold = "post", threads = threads }))
                -- A clock that stands still but for `shift`, so each time below is exact.
                local now, limit, shift = Format.now, Flow._write_limit_ms, 0
                local base = assert(Format.seconds(now()))
                Format.now = function()
                    return os.date("!%Y-%m-%dT%H:%M:%SZ", base + shift) --[[@as string]]
                end
                Flow._write_limit_ms = 50
                local ok, err = pcall(function()
                    local t = draft(p, { first = 6 })
                    local pressed = Format.now()
                    Post.one(t, { toplevel = p.root })
                    -- The mark is written before `one` returns. The write call gives no answer until a minute after
                    -- the key press, as curl's limit ends one: the clock moves on before the flow's first answer.
                    shift = 61
                    local marked = assert(on_disk(p, t.id)).posting
                    H.eq({ marked.at, marked.number }, { pressed, 7 })
                    Fake.wait_held(1)
                    wait_idle(p)
                    H.eq(call_names(), { "request", "diff", "post", "user", "request", "threads" })
                    local file = assert(on_disk(p, t.id))
                    H.eq({ file.reply, file.posting and file.posting.lines }, { { "hello" }, { "hello" } })
                    H.eq(Format.seconds(file.posting.at), Format.seconds(pressed) + 61)
                    H.eq(Post.can(assert(Threads.get(p.dir, t.id))), false)
                    -- A fetch a minute after that counts the miss.
                    shift = 122
                    local done = false
                    require("parley.forge.fetch").dir(p.dir, {
                        done = function()
                            done = true
                        end,
                    })
                    H.ok(
                        vim.wait(5000, function()
                            return done
                        end),
                        "the fetch did not end"
                    )
                    file = assert(on_disk(p, t.id))
                    H.eq({ file.reply, file.posting }, { { "hello" }, nil })
                    H.eq(Post.can(assert(Threads.get(p.dir, t.id))), true)
                end)
                Format.now, Flow._write_limit_ms = now, limit
                assert(ok, err)
            end)
        end,
    },
    {
        "an unknown outcome whose post reached the forge is settled by the fetch after",
        function()
            with_post({ spec = { fail = { call = "post", err = "HTTP 504", status = 504 } } }, function(p)
                local t = draft(p, { first = 6 })
                post(p, t)
                H.eq(call_names(), { "request", "diff", "post", "user", "request", "threads" })
                H.eq(messages(), {
                    "parley: the draft may have been posted to #7: HTTP 504; the next fetch will tell",
                    "parley: 1 post found on Fake",
                })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.posting, file.forge.thread_id }, { nil, nil, "thread-1" })
                H.eq(file.comments[1].lines, { "hello" })
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.reply, live.posting, live.rt.post_running }, { nil, nil, nil })
            end)
        end,
    },
    {
        "the text posted is the text when the key was pressed",
        function()
            with_post({ spec = { hold = "request" } }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                local file = assert(on_disk(p, t.id))
                H.eq(file.posting and file.posting.lines, { "hello" })
                Threads.set_reply(t, { "changed in memory" })
                Threads.flush()
                local code, stderr = tool_draft(p, t.id, "changed by the tool\n")
                -- The tool sets parley up for itself.
                set_forge(p)
                H.eq(code, 1)
                H.has(stderr, "is being posted or may have been posted")
                release(p)
                H.eq(Fake.calls[2][1], "reply")
                H.eq(Fake.calls[2][5], { "hello" })
            end)
        end,
    },
    {
        "a draft deleted or discarded while its post waits is not sent",
        function()
            with_post({ spec = { hold = "request" } }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                H.ok(Threads.delete(t))
                release(p)
                H.eq(call_names(), { "request" })
                H.eq(note_with("nothing was posted")[2], vim.log.levels.WARN)
            end)
            with_post({ spec = { hold = "request" } }, function(p)
                local t = draft(p, { first = 6 })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                H.ok(Threads.set_posting(t, nil))
                release(p)
                H.eq(call_names(), { "request", "diff" })
                H.eq(note_with("nothing was posted")[2], vim.log.levels.WARN)
                kept(p, t)
            end)
        end,
    },
    {
        "a draft Claude changed before Neovim heard of it is not posted",
        function()
            with_post({}, function(p)
                local t = fetched(p, { "hello" })
                -- The tool writes the file; Neovim's watch has not taken it in yet.
                local code = tool_draft(p, t.id, "Claude's text\n")
                set_forge(p)
                H.eq(code, 0)
                H.eq({ t.reply, t.changed_by_claude }, { { "hello" }, nil })
                post(p, t)
                H.eq(Fake.calls, {})
                H.eq(notes, { { "parley: " .. Post.CHANGED, vim.log.levels.WARN } })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.changed_by_claude, file.posting }, { { "Claude's text" }, true, nil })
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.posting, live.rt.post_running }, { nil, nil })
            end)
        end,
    },
    {
        "a draft the mark cannot be written for is not posted",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6 })
                local update = Store.update
                Store.update = function()
                    return nil, "the disk is full"
                end
                local ok, err = pcall(Post.one, t, { toplevel = p.root })
                Store.update = update
                assert(ok, err)
                wait_idle(p)
                H.eq(Fake.calls, {})
                H.eq(note_with("the disk is full")[2], vim.log.levels.ERROR)
                kept(p, t)
            end)
        end,
    },
    {
        "a failed mark write leaves the forge stamp unset",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6, forge = false })
                local update = Store.update
                Store.update = function()
                    return nil, "the disk is full"
                end
                local ok, err = pcall(Post.one, t, { toplevel = p.root })
                Store.update = update
                assert(ok, err)
                wait_idle(p)
                H.eq(Fake.calls, {})
                kept(p, t)
                H.eq({ assert(Threads.get(p.dir, t.id)).forge, assert(on_disk(p, t.id)).forge }, { nil, nil })
            end)
        end,
    },
    {
        "a mark written with a forge stamp writes both, and a failed write puts both back",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6, forge = false })
                local mark = { lines = { "hello" }, at = Format.now(), number = 7 }
                local update = Store.update
                Store.update = function()
                    return nil, "the disk is full"
                end
                local failed = { Threads.set_posting(t, mark, STAMP) }
                Store.update = update
                H.eq(failed, { false, "the disk is full" })
                H.eq({ t.posting, t.forge }, { nil, nil })
                H.ok(Threads.set_posting(t, mark, STAMP))
                local file = assert(on_disk(p, t.id))
                H.eq({ file.posting and file.posting.lines, file.forge }, { { "hello" }, STAMP })
                H.eq({ t.posting and t.posting.lines, t.forge }, { { "hello" }, STAMP })
            end)
        end,
    },
    {
        "removing a mark that cannot be written answers false and keeps the mark",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6 })
                local mark = { lines = { "hello" }, at = Format.now(), number = 7 }
                H.ok(Threads.set_posting(t, mark))
                local update = Store.update
                Store.update = function()
                    return nil, "the disk is full"
                end
                local unmarked = { Threads.set_posting(t, nil) }
                local discarded = { Threads.discard_reply(t) }
                Store.update = update
                H.eq({ unmarked, discarded }, { { false, "the disk is full" }, { false, "the disk is full" } })
                H.eq({ t.posting, t.reply }, { mark, { "hello" } })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.posting and file.posting.lines, file.reply }, { { "hello" }, { "hello" } })
            end)
        end,
    },
    {
        "a stamped draft for another repo is refused",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6, forge = vim.tbl_extend("force", STAMP, { repo = "group/other" }) })
                post(p, t)
                H.eq(Fake.calls, {})
                local note = note_with("group/other")
                H.has(note[1], "group/repo")
                H.eq(note[2], vim.log.levels.WARN)
                kept(p, t)
            end)
        end,
    },
    {
        "a folder with no fetched request says to fetch first",
        function()
            with_post({ stored = false }, function(p)
                local t = draft(p, { first = 6 })
                post(p, t)
                H.eq(Fake.calls, {})
                H.eq(notes, { { "parley: fetch the request first: :Parley fetch", vim.log.levels.WARN } })
                kept(p, t)
            end)
        end,
    },
    {
        "a folder whose request is for another repo says so, then to fetch first, for a post and post all",
        function()
            with_post({ stored = false }, function(p)
                local file = vim.tbl_extend("force", request(p), {
                    forge = "fake",
                    host = "forge.example",
                    repo = "group/other",
                    fetched = "2026-12-08T09:00:00Z",
                })
                assert(Store.write_request(p.dir, file))
                local t = draft(p, { first = 6 })
                post(p, t)
                Post.all(p.dir, { toplevel = p.root })
                wait_idle(p)
                H.eq(Fake.calls, {})
                local msg = "parley: this thread folder's request is now for #7 in group/other on forge.example: fetch "
                    .. "the request first: :Parley fetch"
                H.eq(notes, { { msg, vim.log.levels.WARN }, { msg, vim.log.levels.WARN } })
                kept(p, t)
            end)
        end,
    },
    {
        "a request no longer open refuses a new thread, a reply and post all",
        function()
            for _, state in ipairs({ "merged", "closed" }) do
                local refused = { { ("parley: #7 is %s, so nothing was posted"):format(state), vim.log.levels.WARN } }
                for _, make in ipairs({
                    function(p)
                        return draft(p, { first = 6 })
                    end,
                    function(p)
                        return fetched(p, { "hello" })
                    end,
                }) do
                    with_post({}, function(p)
                        Fake.install(serve(p, { requests = { request(p, { state = state }) } }))
                        local t = make(p)
                        post(p, t)
                        H.eq(call_names(), { "request" })
                        H.eq(notes, refused)
                        kept(p, t)
                    end)
                end
                with_post({}, function(p)
                    Fake.install(serve(p, { requests = { request(p, { state = state }) } }))
                    local first, second, third = three(p)
                    local asked = confirm(true)
                    post_all(p)
                    wait_idle(p)
                    H.eq({ call_names(), asked.question }, { { "request" }, nil })
                    H.eq(notes, refused)
                    kept(p, first, { "first" })
                    kept(p, second, { "second" })
                    kept(p, third, { "third" })
                end)
            end
        end,
    },
    {
        "an unstamped draft is stamped when posted",
        function()
            with_post({ spec = { hold = "request" } }, function(p)
                local t = draft(p, { first = 6, forge = false })
                H.eq(t.forge, nil)
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                H.eq(assert(on_disk(p, t.id)).forge, STAMP)
                release(p)
                local file = assert(on_disk(p, t.id))
                H.eq(file.forge.name, "fake")
                H.eq(
                    { file.forge.host, file.forge.repo, file.forge.thread_id },
                    { "forge.example", "group/repo", "thread-1" }
                )
            end)
        end,
    },
    {
        "a review draft the tool made is refused until it has been seen, then posted to the pending review",
        function()
            with_post({ mode = false }, function(p)
                local out = {}
                local io = {
                    stdin = function()
                        return "Claude's comment\n"
                    end,
                    out = function(s)
                        table.insert(out, s)
                    end,
                    err = error,
                }
                local cwd = vim.fn.getcwd()
                vim.fn.chdir(p.root)
                local ran, code =
                    pcall(require("parley.cli").main, { "new", "a.lua", "6", "--review", "--dir", p.base }, io)
                vim.fn.chdir(cwd)
                assert(ran, code)
                H.eq(code, 0)
                -- The tool's own Config.setup replaced the test's.
                set_forge(p)
                local id = assert(table.concat(out):match("^([%w%-]+)\n$"))
                Threads.all(p.dir)
                Threads.sync_dir(p.dir)
                local t = assert(Threads.get(p.dir, id))
                H.eq(
                    { t.kind, t.reply, t.changed_by_claude, t.forge },
                    { "review", { "Claude's comment" }, true, STAMP }
                )

                post(p, t)
                H.eq(Fake.calls, {})
                H.eq(notes, { { "parley: " .. Post.CHANGED, vim.log.levels.WARN } })

                Threads.seen(t)
                post(p, t)
                H.eq(call_names(), { "request", "diff", "post", "user", "request", "threads" })
                H.eq({ Fake.calls[3][4].lines, Fake.calls[3][5] }, { { "Claude's comment" }, { pending = true } })
                local file = assert(on_disk(p, id))
                H.eq({ file.reply, file.forge.pending, file.comments[1].pending }, { nil, true, true })
            end)
        end,
    },
    {
        "post all posts every postable draft in path then line order, then fetches once",
        function()
            with_post({}, function(p)
                local first, second, third = three(p)
                -- a.lua is open in a buffer; src/c.lua is not.
                vim.cmd.edit(vim.fn.fnameescape(p.root .. "/a.lua"))
                local attached = Threads.attach(vim.api.nvim_get_current_buf())
                local asked = confirm(true)
                post_all(p)
                wait_idle(p)
                vim.cmd("silent! %bwipeout!")
                H.ok(attached, "a.lua is not attached")
                H.eq(call_names(), { "request", "diff", "post", "post", "post", "user", "request", "threads" })
                local sent = vim.tbl_map(function(call)
                    return { call[4].new_path, call[4].first.new_line, call[4].last.new_line, call[4].lines }
                end, vim.list_slice(Fake.calls, 3, 5))
                H.eq(sent, {
                    { "a.lua", 6, 6, { "first" } },
                    { "a.lua", 10, 10, { "second" } },
                    { "src/c.lua", 2, 2, { "third" } },
                })
                H.eq(
                    asked.question,
                    table.concat({
                        "3 drafts to post to #7:",
                        "  a.lua line 6: first",
                        "  a.lua line 10: second",
                        "  src/c.lua line 2: third",
                        "Post the 3 drafts listed to #7?",
                    }, "\n")
                )
                H.eq({ asked.count, asked.said }, { 1, {} })
                for i, t in ipairs({ first, second, third }) do
                    local file = assert(on_disk(p, t.id))
                    H.eq({ file.reply, file.posting, file.forge.thread_id }, { nil, nil, "thread-" .. i })
                    H.eq(assert(Threads.get(p.dir, t.id)).rt.post_running, nil)
                end
                H.eq(notes, { { "parley: posted 3 drafts to #7", vim.log.levels.INFO } })
            end)
        end,
    },
    {
        "post all leaves out and names drafts changed by Claude, being posted, off the diff, or failing the line check",
        function()
            with_post({}, function(p)
                draft(p, { first = 6 })
                claude_changed(p, draft(p, { first = 10 }))
                local posting = draft(p, { first = 12 })
                H.ok(Threads.set_posting(posting, { lines = { "hello" }, at = Format.now(), number = 7 }))
                draft(p, { path = "src/b.lua", first = 3, last = 4 })
                local text = vim.deepcopy(p.lines)
                text[6] = "new A, as typed here"
                draft(p, { first = 5, last = 7, text = text })
                local asked = confirm(false)
                post_all(p)
                wait_idle(p)
                H.eq(
                    asked.question,
                    table.concat({
                        "1 draft to post to #7:",
                        "  a.lua line 6: hello",
                        "left out:",
                        "  a.lua lines 5-7: line 6 of a.lua differs from the head of #7: the checkout differs from Fake"
                            .. " there",
                        "  a.lua line 10: " .. Post.CHANGED,
                        "  a.lua line 12: this draft may have been posted: the next fetch will tell",
                        "  src/b.lua lines 3-4: src/b.lua is not among the files #7 changes",
                        "Post the draft listed to #7?",
                    }, "\n")
                )
            end)
        end,
    },
    {
        "post all with nothing to post says why and asks nothing",
        function()
            with_post({}, function(p)
                draft(p, { first = 6, kind = "ai", forge = false })
                local asked = confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq(Fake.calls, {})
                H.eq(asked.question, nil)
                local msg = "parley: no review draft in this thread folder has text to post"
                H.eq(notes, { { msg, vim.log.levels.INFO } })
            end)
            with_post({}, function(p)
                claude_changed(p, draft(p, { first = 6 }))
                local asked = confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq(Fake.calls, {})
                H.eq(asked.question, nil)
                local msg = "parley: nothing to post to #7; left out:\n  a.lua line 6: " .. Post.CHANGED
                H.eq(notes, { { msg, vim.log.levels.WARN } })
            end)
            with_post({}, function(p)
                local t = draft(p, { path = "src/b.lua", first = 3 })
                local asked = confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq(call_names(), { "request", "diff" })
                H.eq(asked.question, nil)
                local msg = "parley: nothing to post to #7; left out:\n  src/b.lua line 3: src/b.lua is not among the "
                    .. "files #7 changes"
                H.eq(notes, { { msg, vim.log.levels.WARN } })
                kept(p, t)
            end)
        end,
    },
    {
        "post all asks before posting, and no posts nothing",
        function()
            with_post({}, function(p)
                local first, second, third = three(p)
                local asked = confirm(false)
                post_all(p)
                wait_idle(p)
                H.eq(asked.count, 1)
                H.eq(call_names(), { "request", "diff" })
                kept(p, first, { "first" })
                kept(p, second, { "second" })
                kept(p, third, { "third" })
                H.eq(notes, {})
            end)
        end,
    },
    {
        "a failure stops post all, and the drafts not reached stay drafts",
        function()
            with_post({}, function(p)
                local fail = { call = "post", err = "HTTP 422", status = 422, nth = 2 }
                Fake.install(serve(p, { fail = fail, threads = forge_without(p, "thread-2") }))
                local first, second, third = three(p)
                confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq(call_names(), { "request", "diff", "post", "post", "user", "request", "threads" })
                local file = assert(on_disk(p, first.id))
                H.eq({ file.reply, file.posting, file.forge.thread_id }, { nil, nil, "thread-1" })
                kept(p, second, { "second" })
                kept(p, third, { "third" })
                H.eq(note_with("HTTP 422"), {
                    "parley: could not post to #7, so the draft on line 10 of a.lua is kept: HTTP 422",
                    vim.log.levels.ERROR,
                })
                H.eq(note_with("posted 1 of"), {
                    "parley: posted 1 of the 3 drafts to #7: post all stopped, and the 1 draft not reached stays a "
                        .. "draft",
                    vim.log.levels.WARN,
                })
            end)
        end,
    },
    {
        "an unknown outcome stops post all and keeps that draft's mark",
        function()
            with_post({}, function(p)
                local fail = { call = "post", err = "HTTP 502", status = 502, nth = 2 }
                Fake.install(serve(p, { fail = fail, threads = forge_without(p, "thread-2") }))
                local first, second, third = three(p)
                confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq(call_names(), { "request", "diff", "post", "post", "user", "request", "threads" })
                local file = assert(on_disk(p, first.id))
                H.eq({ file.reply, file.posting, file.forge.thread_id }, { nil, nil, "thread-1" })
                file = assert(on_disk(p, second.id))
                H.eq({ file.reply, file.posting and file.posting.lines }, { { "second" }, { "second" } })
                local live = assert(Threads.get(p.dir, second.id))
                H.eq({ live.posting and live.posting.lines, live.rt.post_running }, { { "second" }, nil })
                kept(p, third, { "third" })
                H.eq(note_with("may have been posted"), {
                    "parley: the draft on line 10 of a.lua may have been posted to #7: HTTP 502; the next fetch will tell",
                    vim.log.levels.WARN,
                })
                H.has(note_with("posted 1 of the 3 drafts")[1], "the 1 draft not reached stays a draft")
            end)
        end,
    },
    {
        "a draft Claude changes after the yes is left out",
        function()
            with_post({ spec = { hold = "post" } }, function(p)
                local _, _, third = three(p)
                confirm(true)
                post_all(p)
                Fake.wait_held(1)
                H.eq(assert(on_disk(p, third.id)).posting.lines, { "third" })
                claude_changed(p, third)
                release(p)
                H.eq(call_names(), { "request", "diff", "post", "post", "user", "request", "threads" })
                H.eq({ Fake.calls[3][4].lines, Fake.calls[4][4].lines }, { { "first" }, { "second" } })
                local file = assert(on_disk(p, third.id))
                H.eq({ file.reply, file.posting, file.changed_by_claude }, { { "third" }, nil, true })
                local live = assert(Threads.get(p.dir, third.id))
                H.eq({ live.posting, live.rt.post_running }, { nil, nil })
                H.eq(note_with("posted 2 of"), {
                    "parley: posted 2 of the 3 drafts to #7; left out:\n  src/c.lua line 2: " .. Post.CHANGED,
                    vim.log.levels.WARN,
                })
            end)
        end,
    },
    {
        "a draft whose mark takes in Claude's change at the yes is left out, and the others are posted",
        function()
            with_post({}, function(p)
                local _, _, third = three(p)
                confirm(true, function()
                    -- The tool writes the file; Neovim's watch has not taken it in yet.
                    H.eq(tool_draft(p, third.id, "Claude's text\n"), 0)
                    set_forge(p)
                end)
                post_all(p)
                wait_idle(p)
                H.eq(posted_lines(), { { "first" }, { "second" } })
                local file = assert(on_disk(p, third.id))
                H.eq({ file.reply, file.changed_by_claude, file.posting }, { { "Claude's text" }, true, nil })
                local live = assert(Threads.get(p.dir, third.id))
                H.eq({ live.posting, live.rt.post_running }, { nil, nil })
                H.eq(note_with("posted 2 of"), {
                    "parley: posted 2 of the 3 drafts to #7; left out:\n  src/c.lua line 2: " .. Post.CHANGED,
                    vim.log.levels.WARN,
                })
                for _, note in ipairs(notes) do
                    H.ok(note[2] ~= vim.log.levels.ERROR, note[1])
                end
            end)
        end,
    },
    {
        "a draft whose text changed after it was listed is left out, keeping its new text",
        function()
            with_post({}, function(p)
                local _, _, third = three(p)
                confirm(true, function()
                    Threads.set_reply(third, { "third, edited" })
                end)
                post_all(p)
                wait_idle(p)
                Threads.flush()
                H.eq(posted_lines(), { { "first" }, { "second" } })
                kept(p, third, { "third, edited" })
                H.eq(note_with("posted 2 of"), {
                    "parley: posted 2 of the 3 drafts to #7; left out:\n"
                        .. "  src/c.lua line 2: its text changed after it was listed",
                    vim.log.levels.WARN,
                })
            end)
        end,
    },
    {
        "a draft deleted after it was listed is left out",
        function()
            with_post({}, function(p)
                local _, second = three(p)
                confirm(true, function()
                    H.ok(Threads.delete(second))
                end)
                post_all(p)
                wait_idle(p)
                H.eq(posted_lines(), { { "first" }, { "third" } })
                H.eq(on_disk(p, second.id), nil)
                H.eq(note_with("posted 2 of"), {
                    "parley: posted 2 of the 3 drafts to #7; left out:\n"
                        .. "  a.lua line 10: it was deleted after it was listed",
                    vim.log.levels.WARN,
                })
            end)
        end,
    },
    {
        "a draft posted on its own while post all asks is left out of it, and posted once",
        function()
            with_post({}, function(p)
                local first, second, third = three(p)
                confirm(true, function()
                    Post.one(second, { toplevel = p.root })
                end)
                post_all(p)
                wait_idle(p)
                H.eq(posted_lines(), { { "first" }, { "third" }, { "second" } })
                for _, t in ipairs({ first, second, third }) do
                    local file = assert(on_disk(p, t.id))
                    H.eq({ file.reply, file.posting }, { nil, nil })
                    H.eq(assert(Threads.get(p.dir, t.id)).rt.post_running, nil)
                end
                H.eq(note_with("posted 2 of"), {
                    "parley: posted 2 of the 3 drafts to #7; left out:\n  a.lua line 10: this draft is being posted",
                    vim.log.levels.WARN,
                })
            end)
        end,
    },
    {
        "a second post all while the first asks finds nothing left to post",
        function()
            with_post({}, function(p)
                three(p)
                local asked = confirm(true, function()
                    post_all(p)
                end)
                post_all(p)
                wait_idle(p)
                H.eq(asked.count, 1)
                H.eq(posted_lines(), { { "first" }, { "second" }, { "third" } })
                H.eq(note_with("nothing to post"), { "parley: nothing to post to #7", vim.log.levels.WARN })
            end)
        end,
    },
    {
        "a mark that cannot be written at the yes stops post all before anything is sent",
        function()
            with_post({}, function(p)
                local first, second, third = three(p)
                local update = Store.update
                confirm(true, function()
                    Store.update = function()
                        return nil, "the disk is full"
                    end
                end)
                post_all(p)
                wait_idle(p)
                Store.update = update
                H.eq(call_names(), { "request", "diff" })
                H.eq(note_with("the disk is full"), {
                    "parley: could not mark the draft on line 6 of a.lua before posting it, so nothing was posted: the "
                        .. "disk is full",
                    vim.log.levels.ERROR,
                })
                H.eq(note_with("posted 0 of"), {
                    "parley: posted 0 of the 3 drafts to #7: post all stopped, and the 3 drafts not reached stay drafts",
                    vim.log.levels.WARN,
                })
                kept(p, first, { "first" })
                kept(p, second, { "second" })
                kept(p, third, { "third" })
            end)
        end,
    },
    {
        "a mark that cannot be rewritten before a post stops post all, names the draft and unmarks it",
        function()
            with_post({ spec = { hold = "post" } }, function(p)
                local clock = frozen_clock()
                local _, second, third = three(p)
                confirm(true)
                post_all(p)
                Fake.wait_held(1)
                -- The rewritten mark's time differs from the one in the file.
                clock.shift = 5
                local update, failed = Store.update, false
                Store.update = function(dir, id, ...)
                    if id == second.id and not failed then
                        failed = true
                        return nil, "the disk is full"
                    end
                    return update(dir, id, ...)
                end
                release(p)
                H.eq(call_names(), { "request", "diff", "post", "user", "request", "threads" })
                H.eq(note_with("the disk is full"), {
                    "parley: could not mark the draft on line 10 of a.lua before posting it, so it was not posted: the "
                        .. "disk is full",
                    vim.log.levels.ERROR,
                })
                H.eq(note_with("posted 1 of"), {
                    "parley: posted 1 of the 3 drafts to #7: post all stopped, and the 2 drafts not reached stay drafts",
                    vim.log.levels.WARN,
                })
                kept(p, second, { "second" })
                kept(p, third, { "third" })
            end)
        end,
    },
    {
        "each draft's mark in post all is timed from just before its post",
        function()
            with_post({ spec = { hold = "post" } }, function(p)
                local clock = frozen_clock()
                local first, second, third = three(p)
                confirm(true)
                post_all(p)
                Fake.wait_held(1)
                local function at(t)
                    return Format.seconds(assert(on_disk(p, t.id)).posting.at) - clock.base
                end
                H.eq({ at(first), at(second), at(third) }, { 0, 0, 0 })
                clock.shift = 30
                Fake.held[1]()
                Fake.wait_held(2)
                H.eq({ at(second), at(third) }, { 30, 0 })
                release(p)
                H.eq(posted_lines(), { { "first" }, { "second" }, { "third" } })
            end)
        end,
    },
    {
        "a post's mark is timed from just before its send, not from the key press",
        function()
            for _, call in ipairs({ "post", "reply" }) do
                with_post({ spec = { hold = call } }, function(p)
                    local clock = frozen_clock()
                    local t = call == "post" and draft(p, { first = 6 }) or fetched(p, { "hello" })
                    Post.one(t, { toplevel = p.root })
                    local function at()
                        return Format.seconds(assert(on_disk(p, t.id)).posting.at) - clock.base
                    end
                    H.eq(at(), 0)
                    -- The clock moves on before the flow's first answer, as when the post waits behind another write.
                    clock.shift = 40
                    Fake.wait_held(1)
                    H.eq({ Fake.calls[#Fake.calls][1], at() }, { call, 40 })
                    release(p)
                    H.eq(assert(on_disk(p, t.id)).posting, nil)
                end)
            end
        end,
    },
    {
        "a reply whose review thread is on another request is left out",
        function()
            with_post({}, function(p)
                local t = fetched(p, { "hello" })
                assert(Store.update(p.dir, t.id, function(thread)
                    thread.forge.number = 8
                    return thread, Store.quote(p.dir, thread)
                end))
                Threads.sync_file(p.dir, t.id)
                local asked = confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq({ Fake.calls, asked.question }, { {}, nil })
                local msg = "parley: nothing to post to #7; left out:\n  a.lua line 3: its review thread is not on #7"
                H.eq(notes, { { msg, vim.log.levels.WARN } })
            end)
        end,
    },
    {
        "Post.can says why a thread cannot be posted",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6 })
                H.eq({ Post.can(t) }, { true })
                local ai = draft(p, { first = 6, kind = "ai", forge = false })
                H.eq(Post.can(ai), false)
                local empty = draft(p, { first = 6, reply = { " ", "" } })
                H.eq(Post.can(empty), false)
                t.posting = { lines = { "hello" }, at = "2026-12-08T10:00:00Z" }
                t.rt.post_running = true
                H.eq({ Post.can(t) }, { false, "this draft is being posted" })
                t.rt.post_running = nil
                local _, why = Post.can(t)
                H.has(why, "may have been posted")
                t.posting.general = true
                _, why = Post.can(t)
                H.eq(why, "this draft may have been posted as a general comment: check the change request's page")
                t.posting.pending = true
                _, why = Post.can(t)
                H.eq(
                    why,
                    "this draft may have been added as a pending general comment: :Parley submit lists it if it was"
                )
            end)
        end,
    },
    {
        "Write.outcome reads each answer",
        function()
            H.eq(Write.outcome(nil, nil, nil), "done")
            H.eq(Write.outcome("could not connect", nil, true), "failed")
            H.eq(Write.outcome("HTTP 400", 400, nil), "failed")
            H.eq(Write.outcome("HTTP 499", 499, nil), "failed")
            H.eq(Write.outcome("HTTP 502", 502, nil), "unknown")
            H.eq(Write.outcome("the connection was reset", nil, nil), "unknown")
        end,
    },
    {
        "resolve sends resolved true for an open thread and false for a resolved one",
        function()
            with_post({}, function(p)
                Fake.install(serve(p, { threads = resolving(p) }))
                local t = fetched(p)
                resolve(p, t)
                H.eq(call_names(), { "request", "resolve", "user", "request", "threads" })
                H.eq({ Fake.calls[1][3], Fake.calls[2][3].number }, { 7, 7 })
                H.eq({ Fake.calls[2][4], Fake.calls[2][5] }, { "d1", true })
                H.eq(assert(on_disk(p, t.id)).resolved, true)
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.resolved, live.rt.collapsed }, { true, true })
                H.eq(notes, { { "parley: resolved the review thread on line 3 of a.lua in #7", vim.log.levels.INFO } })
                notes = {}
                resolve(p, live)
                local sent = vim.tbl_filter(function(call)
                    return call[1] == "resolve"
                end, Fake.calls)
                H.eq({ #sent, sent[2][4], sent[2][5] }, { 2, "d1", false })
                H.eq(assert(on_disk(p, t.id)).resolved, false)
                live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.resolved, live.rt.collapsed }, { false, false })
                H.eq(notes, {
                    { "parley: unresolved the review thread on line 3 of a.lua in #7", vim.log.levels.INFO },
                })
            end)
        end,
    },
    {
        "resolve does not post the unsent reply",
        function()
            with_post({}, function(p)
                Fake.install(serve(p, { threads = resolving(p) }))
                local t = fetched(p, { "hello" })
                resolve(p, t)
                H.eq(call_names(), { "request", "resolve", "user", "request", "threads" })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.resolved, file.reply, file.posting, #file.comments }, { true, { "hello" }, nil, 1 })
                H.eq(assert(Threads.get(p.dir, t.id)).reply, { "hello" })
            end)
        end,
    },
    {
        "a failed resolve leaves the thread as it was",
        function()
            for _, fail in ipairs({
                { call = "resolve", err = "HTTP 403", status = 403 },
                { call = "resolve", err = "could not connect", unsent = true },
            }) do
                with_post({ spec = { fail = fail } }, function(p)
                    local t = fetched(p, { "hello" })
                    resolve(p, t)
                    H.eq(call_names(), { "request", "resolve" })
                    local note = note_with(fail.err)
                    H.eq(note[2], vim.log.levels.ERROR)
                    H.has(note[1], "could not resolve the review thread on line 3 of a.lua in #7")
                    local file = assert(on_disk(p, t.id))
                    H.eq({ file.resolved, file.reply }, { false, { "hello" } })
                    local live = assert(Threads.get(p.dir, t.id))
                    H.eq({ live.resolved, live.rt.collapsed }, { false, false })
                end)
            end
        end,
    },
    {
        "a write whose request cannot be fetched says what it fetched it for",
        function()
            local fail = { call = "request", err = "HTTP 500", status = 500 }
            with_post({ spec = { fail = fail } }, function(p)
                local t = fetched(p, { "hello" })
                post(p, t)
                H.eq(call_names(), { "request" })
                H.eq(notes, { { "parley: could not fetch #7 to post to it: HTTP 500", vim.log.levels.ERROR } })
                kept(p, t)
                notes = {}
                resolve(p, t)
                H.eq(call_names(), { "request", "request" })
                H.eq(notes, {
                    { "parley: could not fetch #7 to resolve its review thread: HTTP 500", vim.log.levels.ERROR },
                })
                H.eq(assert(on_disk(p, t.id)).resolved, false)
            end)
        end,
    },
    {
        "an unknown resolve fetches",
        function()
            -- The fetch after tells whether the resolve reached the forge.
            for _, landed in ipairs({ true, false }) do
                with_post({}, function(p)
                    local fail = { call = "resolve", err = "HTTP 502", status = 502 }
                    Fake.install(serve(p, { fail = fail, threads = resolving(p, landed) }))
                    local t = fetched(p)
                    resolve(p, t)
                    H.eq(call_names(), { "request", "resolve", "user", "request", "threads" })
                    local note = note_with("may have been resolved")
                    H.has(note[1], "HTTP 502")
                    H.eq(note[2], vim.log.levels.WARN)
                    H.eq(assert(on_disk(p, t.id)).resolved, landed)
                    H.eq(assert(Threads.get(p.dir, t.id)).resolved, landed)
                end)
            end
        end,
    },
    {
        "resolving a review thread of another repo is refused, naming what to do",
        function()
            for _, resolved in ipairs({ false, true }) do
                with_post({}, function(p)
                    local t = fetched(p)
                    assert(Store.update(p.dir, t.id, function(thread)
                        thread.forge.repo, thread.resolved = "group/other", resolved
                        return thread, Store.quote(p.dir, thread)
                    end))
                    Threads.sync_file(p.dir, t.id)
                    resolve(p, assert(Threads.get(p.dir, t.id)))
                    H.eq(Fake.calls, {})
                    local verb = resolved and "unresolve" or "resolve"
                    local msg = "parley: this review thread is for group/other on forge.example, and this checkout's "
                        .. ("is group/repo on forge.example: %s it from a checkout of group/other"):format(verb)
                    H.eq(notes, { { msg, vim.log.levels.WARN } })
                end)
            end
        end,
    },
    {
        "a reply typed after its draft was discarded mid-post survives the post's answer",
        function()
            with_post({ spec = { hold = "reply" } }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                H.eq({ Threads.discard_reply(t) }, { true })
                Threads.set_reply(assert(Threads.get(p.dir, t.id)), { "second thoughts" })
                release(p)
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.posting }, { { "second thoughts" }, nil })
                H.eq(file.comments[#file.comments].lines, { "hello" })
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.reply, live.posting, live.rt.post_running }, { { "second thoughts" }, nil, nil })
            end)
        end,
    },
    {
        "a reply typed after its draft was discarded mid-post, and posted, is posted after the first",
        function()
            with_post({ spec = { hold = "reply" } }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                Threads.discard_reply(t)
                local live = assert(Threads.get(p.dir, t.id))
                Threads.set_reply(live, { "second thoughts" })
                Post.one(live, { toplevel = p.root })
                release(p)
                local sent = vim.tbl_filter(function(call)
                    return call[1] == "reply"
                end, Fake.calls)
                H.eq({ sent[1][5], sent[2] and sent[2][5] }, { { "hello" }, { "second thoughts" } })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.posting }, { nil, nil })
                local mine = vim.tbl_filter(function(comment)
                    return comment.author == "You"
                end, file.comments)
                H.eq(#mine, 2)
                H.eq(assert(Threads.get(p.dir, t.id)).rt.post_running, nil)
            end)
        end,
    },
    {
        "an unknown answer to a post whose draft was discarded leaves no mark",
        function()
            local spec = { hold = "reply", fail = { call = "reply", err = "HTTP 502", status = 502 } }
            with_post({ spec = spec }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                Threads.discard_reply(t)
                release(p)
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.posting }, { nil, nil })
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.reply, live.posting, live.rt.post_running }, { nil, nil, nil })
            end)
        end,
    },
    {
        "a post that ends before sending leaves a later post's mark alone",
        function()
            with_post({ spec = { hold = "request" } }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                Threads.discard_reply(t)
                local live = assert(Threads.get(p.dir, t.id))
                Threads.set_reply(live, { "second thoughts" })
                Post.one(live, { toplevel = p.root })
                local mark = assert(Threads.get(p.dir, t.id)).posting
                H.eq(mark and mark.lines, { "second thoughts" })
                release(p)
                local sent = vim.tbl_filter(function(call)
                    return call[1] == "reply"
                end, Fake.calls)
                H.eq(#sent, 1)
                H.eq(sent[1][5], { "second thoughts" })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.posting }, { nil, nil })
                H.eq(assert(Threads.get(p.dir, t.id)).rt.post_running, nil)
            end)
        end,
    },
    {
        "discarding a reply also clears changed by Claude",
        function()
            with_post({}, function(p)
                local t = fetched(p, { "hello" })
                claude_changed(p, t)
                H.eq(assert(Threads.get(p.dir, t.id)).changed_by_claude, true)
                H.eq({ Threads.discard_reply(t) }, { true })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.changed_by_claude }, { nil, nil })
                H.eq(assert(Threads.get(p.dir, t.id)).changed_by_claude, nil)
            end)
        end,
    },
    {
        "a local draft resolves locally, with no forge call",
        function()
            with_post({}, function(p)
                local t = draft(p, { first = 6 })
                resolve(p, t)
                H.eq(Fake.calls, {})
                H.eq(assert(on_disk(p, t.id)).resolved, true)
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.resolved, live.rt.collapsed }, { true, true })
                resolve(p, live)
                H.eq(Fake.calls, {})
                H.eq(assert(on_disk(p, t.id)).resolved, false)
                H.eq(notes, {})
            end)
        end,
    },
    {
        "pending mode is the default: a new review thread goes to the pending review, its mark saying so",
        function()
            with_post({ mode = false, spec = { hold = "post" } }, function(p)
                H.eq(Config.forge.post, "pending")
                local t = draft(p, { first = 6 })
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                local marked = assert(on_disk(p, t.id)).posting
                H.eq({ marked.pending, marked.lines }, { true, { "hello" } })
                release(p)
                H.eq(call_names(), { "request", "diff", "post", "user", "request", "threads" })
                H.eq(Fake.calls[3][5], { pending = true })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.forge.thread_id, file.forge.pending, file.forge.number }, { "pending-1", true, 7 })
                H.eq(#file.comments, 1)
                local comment = file.comments[1]
                H.eq(
                    { comment.author, comment.lines, comment.forge_id, comment.pending },
                    { "You", { "hello" }, 1, true }
                )
                H.eq({ file.reply, file.posting }, { nil, nil })
                -- The fetch after found the file by its pending review thread, so no second file was written.
                H.eq(#Store.load(p.dir), 2)
                H.eq(notes, {
                    {
                        "parley: added a pending review thread on line 6 of a.lua to #7: submit with :Parley submit",
                        vim.log.levels.INFO,
                    },
                })
            end)
        end,
    },
    {
        "a pending reply leaves your pending comment with its forge id",
        function()
            with_post({ mode = "pending" }, function(p)
                local t = fetched(p, { "hello" })
                post(p, t)
                H.eq(call_names(), { "request", "reply", "user", "request", "threads" })
                H.eq(Fake.calls[2][6], { pending = true })
                local file = assert(on_disk(p, t.id))
                local last = file.comments[#file.comments]
                H.eq({ last.author, last.lines, last.forge_id, last.pending }, { "You", { "hello" }, 1, true })
                H.eq({ file.reply, file.posting, file.editing }, { nil, nil, nil })
                H.eq(notes, { { "parley: added your pending reply to #7", vim.log.levels.INFO } })
            end)
        end,
    },
    {
        "the mode given posts once whatever forge.post says",
        function()
            with_post({ mode = false }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root, mode = "comment" })
                wait_idle(p)
                H.eq(Fake.calls[2][6], {})
                local last = assert(on_disk(p, t.id)).comments
                last = last[#last]
                H.eq({ last.lines, last.pending }, { { "hello" }, nil })
                H.eq(notes, { { "parley: posted your reply to #7", vim.log.levels.INFO } })
            end)
            with_post({ mode = "comment" }, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root, mode = "pending" })
                wait_idle(p)
                H.eq(Fake.calls[2][6], { pending = true })
                H.eq(notes, { { "parley: added your pending reply to #7", vim.log.levels.INFO } })
            end)
            -- post all as comments asks, whatever forge.post says.
            with_post({ mode = false }, function(p)
                three(p)
                local asked = confirm(false)
                Post.all(p.dir, { toplevel = p.root, mode = "comment" })
                wait_idle(p)
                H.eq({ asked.count, call_names() }, { 1, { "request", "diff" } })
            end)
        end,
    },
    {
        "a mode that is neither pending nor comment posts nothing",
        function()
            with_post({}, function(p)
                local t = fetched(p, { "hello" })
                Post.one(t, { toplevel = p.root, mode = "pendng" })
                Post.all(p.dir, { toplevel = p.root, mode = "pendng" })
                wait_idle(p)
                H.eq(Fake.calls, {})
                local msg = 'parley: a post goes "pending" or as a "comment", not "pendng"'
                H.eq(notes, { { msg, vim.log.levels.ERROR }, { msg, vim.log.levels.ERROR } })
                kept(p, t)
            end)
        end,
    },
    {
        "post all to the pending review asks nothing, and says what it added and what it left out",
        function()
            with_post({ mode = false }, function(p)
                local first, second, third = three(p)
                draft(p, { path = "src/b.lua", first = 3 })
                local asked = confirm(true)
                post_all(p)
                wait_idle(p)
                H.eq(asked.question, nil)
                H.eq(call_names(), { "request", "diff", "post", "post", "post", "user", "request", "threads" })
                for i = 3, 5 do
                    H.eq(Fake.calls[i][5], { pending = true })
                end
                for i, t in ipairs({ first, second, third }) do
                    local file = assert(on_disk(p, t.id))
                    H.eq({ file.reply, file.posting, file.forge.thread_id }, { nil, nil, "pending-" .. i })
                    H.eq(file.comments[1].pending, true)
                end
                local msg = "parley: added 3 pending comments to #7; left out:\n  src/b.lua line 3: src/b.lua is not "
                    .. "among the files #7 changes"
                H.eq(notes, { { msg, vim.log.levels.WARN } })
            end)
            with_post({ mode = false }, function(p)
                local fail = { call = "post", err = "HTTP 422", status = 422, nth = 2 }
                Fake.install(serve(p, { fail = fail, threads = forge_without(p, "pending-2") }))
                three(p)
                post_all(p)
                wait_idle(p)
                H.eq(note_with("added 1 of"), {
                    "parley: added 1 of the 3 drafts as pending comments to #7: post all stopped, and the 1 draft not "
                        .. "reached stays a draft",
                    vim.log.levels.WARN,
                })
            end)
        end,
    },
    {
        "a draft outside the diff is offered as a pending general comment where the forge can hold one",
        function()
            with_post({ mode = false }, function(p)
                local t = draft(p, { path = "src/b.lua", first = 3, last = 4 })
                local asked
                vim.ui.select = function(items, opts, cb)
                    asked = { items = items, prompt = opts.prompt }
                    cb(items[1], 1)
                end
                post(p, t)
                H.eq(asked.items, { "Add it as a pending general comment", "Keep it as a draft" })
                H.eq(
                    asked.prompt,
                    "src/b.lua is not among the files #7 changes: add the draft to your pending review as a general "
                        .. "comment instead?"
                )
                H.eq(call_names(), { "request", "diff", "comment", "user", "request", "threads" })
                H.eq(Fake.calls[3][4], { "On `src/b.lua` lines 3-4:", "", "hello" })
                H.eq(Fake.calls[3][5], { pending = true })
                H.eq({ on_disk(p, t.id), Threads.get(p.dir, t.id) }, { nil, nil })
                H.eq(notes, {
                    {
                        "parley: added the draft as a pending general comment on #7: submit with :Parley submit; its "
                            .. "file is removed",
                        vim.log.levels.INFO,
                    },
                })
            end)
        end,
    },
    {
        "a draft outside the diff is offered as a comment for everyone where the forge cannot hold one pending",
        function()
            with_post({ mode = false, spec = { pending_general = false } }, function(p)
                local t = draft(p, { path = "src/b.lua", first = 3 })
                local asked
                vim.ui.select = function(items, opts, cb)
                    asked = { items = items, prompt = opts.prompt }
                    cb(items[1], 1)
                end
                post(p, t)
                H.eq(asked.items, { "Post it as a general comment", "Keep it as a draft" })
                H.eq(
                    asked.prompt,
                    "src/b.lua is not among the files #7 changes: post the draft as a general comment instead? Fake "
                        .. "cannot hold one pending, so it is posted at once, for everyone"
                )
                H.eq(Fake.calls[3][1], "comment")
                H.eq(Fake.calls[3][5], {})
                H.has(messages()[1], "posted the draft as a general comment on #7: it is on its page")
            end)
        end,
    },
    {
        "an edit of a pending comment is saved to it, whatever the mode, and done replaces its text",
        function()
            for _, mode in ipairs({ "pending", "comment" }) do
                with_post({ mode = mode }, function(p)
                    Fake.install(serve(p, { hold = "edit_pending", threads = edited(p) }))
                    local t = editing(p)
                    Post.one(t, { toplevel = p.root })
                    Fake.wait_held(1)
                    local marked = assert(on_disk(p, t.id)).posting
                    H.eq({ marked.lines, marked.pending, marked.comment_id }, { { "new text" }, true, 50 })
                    release(p)
                    H.eq(call_names(), { "request", "edit_pending", "user", "request", "threads" })
                    H.eq({ Fake.calls[2][4], Fake.calls[2][5] }, { 50, { "new text" } })
                    local file = assert(on_disk(p, t.id))
                    local mine = vim.tbl_filter(function(comment)
                        return comment.forge_id == 50
                    end, file.comments)
                    H.eq(#mine, 1)
                    H.eq({ mine[1].author, mine[1].lines, mine[1].pending }, { "You", { "new text" }, true })
                    H.eq({ file.reply, file.posting, file.editing }, { nil, nil, nil })
                    local live = assert(Threads.get(p.dir, t.id))
                    H.eq({ live.reply, live.posting, live.editing, live.rt.post_running }, { nil, nil, nil, nil })
                    H.eq(notes, { { "parley: updated your pending comment on #7", vim.log.levels.INFO } })
                end)
            end
        end,
    },
    {
        "an edit done before any fetch shows the pending comment's new text",
        function()
            with_post({}, function(p)
                -- The fetch after fails, so the file is as the post left it.
                Fake.install(serve(p, { threads = edited(p), fail = { call = "threads", err = "HTTP 500" } }))
                local t = editing(p)
                post(p, t)
                local file = assert(on_disk(p, t.id))
                local last = file.comments[#file.comments]
                H.eq({ last.lines, last.forge_id, last.pending }, { { "new text" }, 50, true })
                H.eq({ file.reply, file.editing }, { nil, nil })
            end)
        end,
    },
    {
        "a pending comment posted takes the place of the pending comment with its forge id, not of a posted one",
        function()
            with_post({}, function(p)
                local posted = { author = "Rhea Viewer", lines = { "theirs" }, forge_id = 51 }
                local t = written(p, d1(p, { vim.deepcopy(MINE), posted }), function(thread)
                    thread.reply = { "new" }
                end)
                local mark = { lines = { "new" }, at = Format.now(), number = 7, pending = true, comment_id = 50 }
                H.ok(Threads.set_posting(t, mark))
                local comment = Format.comment("You", { "new" })
                comment.forge_id, comment.pending = 50, true
                Threads.posted(t, comment, mark)
                comment = Format.comment("You", { "another" })
                comment.forge_id, comment.pending = 51, true
                Threads.posted(t, comment, mark)
                local file = assert(on_disk(p, t.id))
                local held = vim.tbl_map(function(c)
                    return { c.author, c.lines, c.forge_id, c.pending or false }
                end, file.comments)
                H.eq(held, {
                    { "Rhea Viewer", { "note" }, 100, false },
                    { "You", { "new" }, 50, true },
                    { "Rhea Viewer", { "theirs" }, 51, false },
                    { "You", { "another" }, 51, true },
                })
                H.eq({ file.reply, file.posting }, { nil, nil })
            end)
        end,
    },
    {
        "an edit of a gone pending comment keeps the reply",
        function()
            local fail = { call = "edit_pending", err = "HTTP 404", status = 404 }
            -- The message says what posting again does in the mode the edit was posted in.
            for _, case in ipairs({
                { mode = false, again = "add it as a new pending comment", opts = { pending = true } },
                { mode = "comment", again = "post it as a new comment", opts = {} },
            }) do
                with_post({ mode = case.mode, spec = { fail = fail } }, function(p)
                    local t = editing(p)
                    post(p, t)
                    H.eq(call_names(), { "request", "edit_pending" })
                    H.eq(notes, {
                        {
                            "parley: your pending comment is no longer on Fake (submitted or deleted): post again to "
                                .. case.again,
                            vim.log.levels.ERROR,
                        },
                    })
                    local file = assert(on_disk(p, t.id))
                    H.eq({ file.reply, file.posting, file.editing }, { { "new text" }, nil, nil })
                    H.eq(file.forge.thread_id, "d1")
                    local live = assert(Threads.get(p.dir, t.id))
                    H.eq(
                        { live.reply, live.posting, live.editing, live.rt.post_running },
                        { { "new text" }, nil, nil, nil }
                    )
                    -- Posted again, it is a new comment in that mode.
                    post(p, live)
                    H.eq(Fake.calls[3][1], "request")
                    H.eq(
                        { Fake.calls[4][1], Fake.calls[4][5], Fake.calls[4][6] },
                        { "reply", { "new text" }, case.opts }
                    )
                end)
            end
            -- Any other refusal keeps the edit.
            with_post({ spec = { fail = { call = "edit_pending", err = "HTTP 403", status = 403 } } }, function(p)
                local t = editing(p)
                post(p, t)
                H.has(note_with("HTTP 403")[1], "could not post to #7, so the draft is kept")
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.posting, file.editing }, { { "new text" }, nil, { comment_id = 50 } })
            end)
        end,
    },
    {
        "an edit of a gone pending new review thread's comment makes it a draft again, posted again as a new one",
        function()
            local fail = { call = "edit_pending", err = "HTTP 404", status = 404 }
            for _, case in ipairs({
                {
                    mode = false,
                    again = "add it as a new pending review thread",
                    opts = { pending = true },
                    said = "parley: added a pending review thread on line 3 of a.lua to #7: submit with :Parley submit",
                },
                {
                    mode = "comment",
                    again = "post it as a new review thread",
                    opts = {},
                    said = "parley: posted a review thread on line 3 of a.lua to #7",
                },
            }) do
                with_post({ mode = case.mode, spec = { fail = fail } }, function(p)
                    local t = written(p, pending_new(p), function(thread)
                        edit(thread, 9, { "edited" })
                    end)
                    post(p, t)
                    H.eq(call_names(), { "request", "edit_pending" })
                    H.eq(notes, {
                        {
                            "parley: your pending review thread is no longer on Fake (submitted or deleted): it is a "
                                .. "draft again; post again to "
                                .. case.again,
                            vim.log.levels.ERROR,
                        },
                    })
                    local file = assert(on_disk(p, t.id))
                    H.eq({ file.reply, file.posting, file.editing, file.forge }, { { "edited" }, nil, nil, STAMP })
                    local live = assert(Threads.get(p.dir, t.id))
                    H.eq(
                        { live.reply, live.posting, live.editing, live.forge, live.rt.post_running },
                        { { "edited" }, nil, nil, STAMP, nil }
                    )
                    H.eq({ Post.can(live) }, { true })
                    -- Posted again, its lines are checked against the diff and it is a new review thread there.
                    notes = {}
                    post(p, live)
                    H.eq(vim.list_slice(call_names(), 3, 5), { "request", "diff", "post" })
                    local sent = Fake.calls[5]
                    H.eq({ sent[4].first.new_line, sent[4].lines, sent[5] }, { 3, { "edited" }, case.opts })
                    H.eq(notes[1], { case.said, vim.log.levels.INFO })
                end)
            end
        end,
    },
    {
        "a pending new review thread a fetch marked gone is a draft again without the word, and posts as a new one",
        function()
            local fail = { call = "edit_pending", err = "HTTP 404", status = 404 }
            with_post({ mode = false, spec = { fail = fail } }, function(p)
                local t = written(p, pending_new(p), function(thread)
                    edit(thread, 9, { "edited" })
                end)
                -- A fetch that no longer gives it, as once the review was submitted or the comment deleted on the web,
                -- keeps the file for its reply and marks it gone.
                H.eq(Forge.apply(p.dir, assert(Store.read_request(p.dir)), { d1(p) }).errors, {})
                Threads.sync_dir(p.dir)
                local gone = "not on Fake any more"
                t = assert(Threads.get(p.dir, t.id))
                H.eq({ assert(on_disk(p, t.id)).outdated, t.outdated, t.rt.saved_outdated }, { gone, gone, gone })
                post(p, t)
                H.eq(call_names(), { "request", "edit_pending" })
                H.eq(notes, {
                    {
                        "parley: your pending review thread is no longer on Fake (submitted or deleted): it is a draft "
                            .. "again; post again to add it as a new pending review thread",
                        vim.log.levels.ERROR,
                    },
                })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.outdated, file.forge, file.editing, file.reply }, { false, STAMP, nil, { "edited" } })
                local live = assert(Threads.get(p.dir, t.id))
                H.eq({ live.outdated, live.rt.saved_outdated }, { false, false })
                H.eq({ Post.can(live) }, { true })
                -- Posted again, it is a new pending review thread on its lines.
                notes = {}
                post(p, live)
                H.eq(vim.list_slice(call_names(), 3, 5), { "request", "diff", "post" })
                H.eq({ Fake.calls[5][4].first.new_line, Fake.calls[5][4].lines }, { 3, { "edited" } })
                H.eq(notes[1], {
                    "parley: added a pending review thread on line 3 of a.lua to #7: submit with :Parley submit",
                    vim.log.levels.INFO,
                })
            end)
        end,
    },
    {
        "an edit discarded while it was posted, its comment gone, is said gone and left as it is",
        function()
            with_post({ mode = false }, function(p)
                local fail = { call = "edit_pending", err = "HTTP 404", status = 404 }
                Fake.install(serve(p, { hold = "edit_pending", fail = fail }))
                local t = written(p, pending_new(p), function(thread)
                    edit(thread, 9, { "edited" })
                end)
                Post.one(t, { toplevel = p.root })
                Fake.wait_held(1)
                H.ok(Threads.discard_reply(t))
                release(p)
                H.eq(notes, {
                    {
                        "parley: your pending review thread is no longer on Fake (submitted or deleted)",
                        vim.log.levels.ERROR,
                    },
                })
                local file = assert(on_disk(p, t.id))
                H.eq({ file.forge.thread_id, file.reply, file.editing, file.posting }, { "pending-9", nil, nil, nil })
            end)
        end,
    },
    {
        "a general comment of unknown outcome points to submit's list when pending, else to the request's page",
        function()
            for _, case in ipairs({
                {
                    mode = false,
                    said = "parley: the draft may have been added to your pending review on #7 as a general comment: "
                        .. "HTTP 502; :Parley submit lists it if it was",
                },
                {
                    mode = "comment",
                    said = "parley: the draft may have been posted to #7 as a general comment: HTTP 502; check its "
                        .. "page",
                },
            }) do
                local fail = { call = "comment", err = "HTTP 502", status = 502 }
                with_post({ mode = case.mode, spec = { fail = fail } }, function(p)
                    local t = draft(p, { path = "src/b.lua", first = 3 })
                    vim.ui.select = function(items, _, cb)
                        cb(items[1], 1)
                    end
                    post(p, t)
                    H.eq(note_with("HTTP 502"), { case.said, vim.log.levels.WARN })
                end)
            end
        end,
    },
    {
        "an edit whose outcome is unknown keeps the mark, and the fetch after settles it against the comment",
        function()
            local fail = { call = "edit_pending", err = "HTTP 502", status = 502 }
            with_post({ mode = false }, function(p)
                Fake.install(serve(p, { fail = fail, threads = edited(p) }))
                local t = editing(p)
                post(p, t)
                H.eq(call_names(), { "request", "edit_pending", "user", "request", "threads" })
                H.eq(
                    note_with("HTTP 502")[1],
                    "parley: the draft may have been saved to your pending comment on #7: HTTP 502; the next fetch will "
                        .. "tell"
                )
                local file = assert(on_disk(p, t.id))
                H.eq({ file.reply, file.posting, file.editing }, { nil, nil, nil })
                local last = file.comments[#file.comments]
                H.eq({ last.lines, last.forge_id, last.pending }, { { "new text" }, 50, true })
            end)
        end,
    },
    {
        "a pending post whose outcome is unknown says it may have been added to your pending review",
        function()
            with_post({ mode = false }, function(p)
                -- The forge's list after it does not hold the reply.
                local threads = function()
                    return on_forge(p, false)
                end
                Fake.install(serve(p, { fail = { call = "reply", err = "HTTP 502", status = 502 }, threads = threads }))
                local t = fetched(p, { "hello" })
                post(p, t)
                H.eq(
                    note_with("HTTP 502")[1],
                    "parley: the draft may have been added to your pending review on #7: HTTP 502; the next fetch will "
                        .. "tell"
                )
                H.eq(assert(on_disk(p, t.id)).posting.pending, true)
            end)
        end,
    },
    {
        "a reply or a resolve on a pending new review thread is refused before anything is sent",
        function()
            with_post({ mode = false }, function(p)
                local t = written(p, pending_new(p), function(thread)
                    thread.reply = { "more" }
                end)
                local why = "this review thread is still pending on Fake: edit its comment with :Parley edit, or "
                    .. "submit your review first"
                H.eq({ Post.can(t) }, { false, why })
                post(p, t)
                resolve(p, t)
                post_all(p)
                wait_idle(p)
                H.eq(Fake.calls, {})
                local warn = vim.log.levels.WARN
                H.eq(notes, {
                    { "parley: " .. why, warn },
                    { "parley: " .. why, warn },
                    { "parley: nothing to post to #7; left out:\n  a.lua line 3: " .. why, warn },
                })
                kept(p, t, { "more" })
                H.eq(assert(on_disk(p, t.id)).resolved, false)
            end)
            -- An edit of its comment is saved to that comment.
            with_post({ mode = false }, function(p)
                local t = written(p, pending_new(p), function(thread)
                    edit(thread, 9, { "edited" })
                end)
                H.eq({ Post.can(t) }, { true })
                post(p, t)
                H.eq({ Fake.calls[2][1], Fake.calls[2][4], Fake.calls[2][5] }, { "edit_pending", 9, { "edited" } })
            end)
        end,
    },
}
