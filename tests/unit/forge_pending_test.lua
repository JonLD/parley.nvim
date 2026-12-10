local Config = require("parley.config")
local Fake = require("tests.forge_fake")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local H = require("tests.harness")
local Pending = require("parley.forge.pending")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Util = require("parley.util")

-- A token no message would hold by chance.
local TOKEN = "s3cret-TOKEN"
local STAMP = { name = "fake", host = "forge.example", repo = "group/repo" }
local INFO, WARN, ERROR = vim.log.levels.INFO, vim.log.levels.WARN, vim.log.levels.ERROR

--- A project whose origin is on the made-up forge, with request 7 stored in its thread folder as a fetch of it would.
local function project()
    local lines = {}
    for i = 1, 10 do
        lines[i] = ("line %d"):format(i)
    end
    local p = H.project({ ["a.lua"] = lines })
    H.git(p.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
    Config.setup({ dir = p.base, forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
    p.dir = assert(Store.locate(p.root)).dir
    p.head = H.git(p.root, "rev-parse", "HEAD")
    assert(Store.write_request(p.dir, {
        forge = "fake",
        host = "forge.example",
        repo = "group/repo",
        number = 7,
        title = "First",
        url = "https://forge.example/group/repo/7",
        state = "open",
        fetched = "2026-12-08T09:00:00Z",
    }))
    return p
end

--- Your pending comments in review thread d1: 50, "first", and 51, "second" and "more".
---@return parley.ForgeComment[]
local function mine()
    return {
        { author = "You", lines = { "first" }, forge_id = 50, pending = true },
        { author = "You", lines = { "second", "more" }, forge_id = 51, pending = true },
    }
end

--- Review thread d1 of request 7 as the forge gives it: a reviewer's note on line 3 of a.lua, then `comments`.
---@param comments parley.ForgeComment[]
---@return parley.ForgeThread
local function d1(p, comments)
    local list = { { author = "Rhea Viewer", time = "2026-12-08T09:00:00Z", lines = { "note" }, forge_id = 100 } }
    vim.list_extend(list, comments)
    return {
        id = "20261208T090000Z-d001",
        path = "a.lua",
        side = "new",
        first = 3,
        last = 3,
        base = { commit = p.head, path = "a.lua" },
        resolved = false,
        comments = list,
        forge = vim.tbl_extend("force", STAMP, { number = 7, thread_id = "d1", position = { line = 3 } }),
    }
end

--- Writes `given` into `p`'s thread folder as a fetch would, and gives its live thread.
---@param given parley.ForgeThread
---@return parley.Thread
local function fetched(p, given)
    H.eq(Forge.apply(p.dir, assert(Store.read_request(p.dir)), { given }).errors, {})
    Threads.all(p.dir)
    Threads.sync_dir(p.dir)
    return assert(Threads.get(p.dir, given.id))
end

local function on_disk(p, id)
    return assert((Store.read(p.dir, id)))
end

--- The forge ids of `thread`'s comments, in order.
local function ids(thread)
    return vim.tbl_map(function(comment)
        return comment.forge_id
    end, thread.comments)
end

--- `thread`'s comments, reply and edit, as its file holds them.
local function held(thread)
    return { comments = thread.comments, reply = thread.reply, editing = thread.editing }
end

-- The notifications of the test running, as { msg, level }.
local notes = {}

---@return string[]
local function call_names()
    return vim.tbl_map(function(call)
        return call[1]
    end, Fake.calls)
end

--- Runs `body` with a project of its own on the made-up forge answering `spec`, and every notification kept in
--- `notes`, none holding the token; then puts everything back.
---@param spec? parley.FakeForgeSpec
local function with_forge(spec, body)
    local p = project()
    Fake.install(spec)
    notes = {}
    local leaked = false
    local notify, ask, update = vim.notify, Util.ask, Store.update
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
        leaked = leaked or tostring(msg):find(TOKEN, 1, true) ~= nil
    end
    local ok, err = pcall(body, p)
    vim.notify, Util.ask, Store.update = notify, ask, update
    Fake.uninstall()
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
        "the flow did not end"
    )
    vim.wait(50)
end

--- Answers the next question with `yes`, keeping it in the table given.
---@param yes boolean
---@return { question?: string }
local function answer(yes)
    local asked = {}
    Util.ask = function(question)
        asked.question = question
        return yes
    end
    return asked
end

--- The made-up forge's review threads: d1 holding your pending comments but those `delete_pending` was called for.
local function deleting(p)
    return function()
        local gone = {}
        for _, call in ipairs(Fake.calls) do
            if call[1] == "delete_pending" then
                gone[call[4]] = true
            end
        end
        return {
            d1(
                p,
                vim.tbl_filter(function(comment)
                    return not gone[comment.forge_id]
                end, mine())
            ),
        }
    end
end

return {
    {
        "taking a pending comment back makes its text the reply, an edit of it, and leaves it out of the comments",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                local before = on_disk(p, t.id)
                H.eq({ Threads.take_back(t, t.comments[2]) }, { true })
                -- As forge_post_test's `edit` sets it by hand.
                local expected = vim.deepcopy(before)
                expected.comments = { before.comments[1], before.comments[3] }
                expected.reply, expected.editing = { "first" }, { comment_id = 50 }
                H.eq(held(on_disk(p, t.id)), held(expected))
                local live = assert(Threads.get(p.dir, t.id))
                H.eq(held(live), held(expected))
                -- A fetch leaves it out while the reply is an edit of it.
                fetched(p, d1(p, mine()))
                H.eq(held(on_disk(p, t.id)), held(expected))
            end)
        end,
    },
    {
        "a pending comment is found by its forge id, and one the thread does not hold is refused",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                H.eq({ Threads.take_back(t, vim.deepcopy(t.comments[3])) }, { true })
                H.eq(
                    { on_disk(p, t.id).reply, on_disk(p, t.id).editing },
                    { { "second", "more" }, { comment_id = 51 } }
                )
                local other =
                    { author = "You", lines = { "x" }, forge_id = 99, pending = true, time = "2026-12-08T09:00:00Z" }
                local ok, err = Threads.take_back(t, other)
                H.eq({ ok, err }, { false, "the thread holds no pending comment with forge id 99" })
                -- A comment that is not pending is not taken back.
                ok, err = Threads.take_back(t, t.comments[1])
                H.eq({ ok, err }, { false, "the thread holds no pending comment with forge id 100" })
            end)
        end,
    },
    {
        "a file that cannot be written leaves the thread as it was",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                local before = held(vim.deepcopy(t))
                Store.update = function()
                    return nil, "disk full"
                end
                local ok, err = Threads.take_back(t, t.comments[2])
                H.eq({ ok, err }, { false, "disk full" })
                H.eq(held(assert(Threads.get(p.dir, t.id))), before)
            end)
        end,
    },
    {
        "discarding an edit's reply puts the pending comment back where it was, and the edit goes",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                local before = on_disk(p, t.id)
                H.ok(Threads.take_back(t, t.comments[2]))
                Threads.set_reply(t, { "changed" })
                H.eq({ Threads.discard_reply(t) }, { true })
                local file = on_disk(p, t.id)
                H.eq(held(file), held(before))
                H.eq(held(assert(Threads.get(p.dir, t.id))), held(before))
                -- The next fetch changes nothing.
                local result = Forge.apply(p.dir, assert(Store.read_request(p.dir)), { d1(p, mine()) })
                H.eq({ result.new, result.changed }, { 0, 0 })
            end)
        end,
    },
    {
        "after a reload, discarding an edit's reply clears the edit, says the comment comes back, and fetches it",
        function()
            local spec = {
                requests = { { number = 7, title = "First", url = "u", state = "open" } },
                threads = {},
            }
            with_forge(spec, function(p)
                spec.threads = { d1(p, mine()) }
                local t = fetched(p, d1(p, mine()))
                H.ok(Threads.take_back(t, t.comments[2]))
                Threads.reload()
                Threads.all(p.dir)
                t = assert(Threads.get(p.dir, t.id))
                H.eq(t.rt.taken_back, nil)
                H.eq({ Threads.discard_reply(vim.deepcopy(t)) }, { true, nil, true })
                local file = on_disk(p, t.id)
                H.eq({ ids(file), file.reply, file.editing }, { { 100, 51 }, nil, nil })
                -- As the delete key discards it, comment 51 this time.
                H.ok(Threads.take_back(t, t.comments[2]))
                Threads.reload()
                Threads.all(p.dir)
                t = assert(Threads.get(p.dir, t.id))
                Pending.discard(t)
                H.eq(notes, { { "parley: your pending comment comes back with the fetch", INFO } })
                wait_idle(p)
                H.eq(call_names(), { "user", "request", "threads" })
                file = on_disk(p, t.id)
                H.eq({ file.reply, file.editing }, { nil, nil })
                H.eq(
                    { ids(file), file.comments[2].lines, file.comments[2].pending },
                    { { 100, 50, 51 }, { "first" }, true }
                )
            end)
        end,
    },
    {
        "discarding an edit puts its comment back and fetches at once, so a stale copy goes, saying nothing",
        function()
            local spec = {
                requests = { { number = 7, title = "First", url = "u", state = "open" } },
                threads = {},
            }
            with_forge(spec, function(p)
                local t = fetched(p, d1(p, mine()))
                H.ok(Threads.take_back(t, t.comments[3]))
                -- Meanwhile the review was submitted on the web: comment 51 is published with another id.
                local published = { author = "You", time = "2026-12-08T10:00:00Z", lines = { "second", "more" } }
                published.forge_id = 61
                spec.threads = { d1(p, { mine()[1], published }) }
                Fake.install(spec)
                Pending.discard(t)
                -- Put back at once from memory.
                H.eq(ids(on_disk(p, t.id)), { 100, 50, 51 })
                wait_idle(p)
                H.eq(call_names(), { "user", "request", "threads" })
                H.eq(notes, {})
                local file = on_disk(p, t.id)
                H.eq({ ids(file), file.reply, file.editing }, { { 100, 50, 61 }, nil, nil })
            end)
        end,
    },
    {
        "discarding a reply that is no edit leaves the comments as they are, and fetches nothing",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                Threads.set_reply(t, { "hello" })
                Pending.discard(t)
                wait_idle(p)
                local file = on_disk(p, t.id)
                H.eq({ ids(file), file.reply }, { { 100, 50, 51 }, nil })
                H.eq({ Fake.calls, notes }, { {}, {} })
            end)
        end,
    },
    {
        "the comment kept for a discard goes when the edit does: posted, made an edit of none, or a draft again",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                H.ok(Threads.take_back(t, t.comments[2]))
                H.ok(Threads.set_editing(t, nil))
                H.eq(t.rt.taken_back, nil)
                H.ok(Threads.set_editing(t, { comment_id = 50 }))
                t.rt.taken_back = { comment = { forge_id = 50 }, index = 2 }
                H.ok(Threads.make_draft(t, STAMP))
                H.eq(t.rt.taken_back, nil)
                local mark = { lines = { "first" }, at = "2026-12-08T10:00:00Z", pending = true, comment_id = 50 }
                H.ok(Threads.set_editing(t, { comment_id = 50 }))
                H.ok(Threads.set_posting(t, mark))
                t.rt.taken_back = { comment = { forge_id = 50 }, index = 2 }
                local comment = { author = "You", time = mark.at, lines = { "first" }, forge_id = 50, pending = true }
                Threads.posted(t, comment, mark)
                H.eq({ t.rt.taken_back, t.editing }, { nil, nil })
            end)
        end,
    },
    {
        "delete asks, then deletes the pending comment on its forge, takes it out, and fetches after",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                Fake.install({
                    requests = { { number = 7, title = "First", url = "u", state = "open" } },
                    threads = deleting(p),
                    -- The fetch after fails, so the file is as the delete left it.
                    fail = { call = "threads", err = "HTTP 500", status = 500 },
                })
                local asked = answer(true)
                Pending.delete(t, 50, { toplevel = p.root })
                wait_idle(p)
                -- The question names the comment by its first line.
                H.eq(asked.question, "Delete your pending comment on Fake: first?")
                H.eq(call_names(), { "request", "delete_pending", "user", "request", "threads" })
                H.eq({ Fake.calls[2][3].number, Fake.calls[2][4] }, { 7, 50 })
                H.eq(notes[1], { "parley: deleted your pending comment on #7", INFO })
                H.eq(ids(on_disk(p, t.id)), { 100, 51 })
                H.eq(ids(assert(Threads.get(p.dir, t.id))), { 100, 51 })
            end)
            -- The fetch after shows what the forge holds.
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                Fake.install({
                    requests = { { number = 7, title = "First", url = "u", state = "open" } },
                    threads = deleting(p),
                })
                local asked = answer(true)
                Pending.delete(t, 51, { toplevel = p.root })
                wait_idle(p)
                H.eq(asked.question, "Delete your pending comment on Fake: second?")
                H.eq(call_names(), { "request", "delete_pending", "user", "request", "threads" })
                H.eq(notes, { { "parley: deleted your pending comment on #7", INFO } })
                H.eq(ids(on_disk(p, t.id)), { 100, 50 })
            end)
        end,
    },
    {
        "delete said no to sends nothing",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                local before = on_disk(p, t.id)
                local asked = answer(false)
                Pending.delete(t, 50, { toplevel = p.root })
                wait_idle(p)
                H.eq(asked.question, "Delete your pending comment on Fake: first?")
                H.eq({ Fake.calls, notes }, { {}, {} })
                H.eq(on_disk(p, t.id), before)
            end)
        end,
    },
    {
        "a delete the forge refuses keeps the comment, and one of unknown outcome says so and fetches",
        function()
            local requests = { { number = 7, title = "First", url = "u", state = "open" } }
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                Fake.install({ requests = requests, fail = { call = "delete_pending", err = "HTTP 403", status = 403 } })
                answer(true)
                Pending.delete(t, 50, { toplevel = p.root })
                wait_idle(p)
                H.eq(call_names(), { "request", "delete_pending" })
                H.eq(notes, { { "parley: could not delete your pending comment on #7: HTTP 403", ERROR } })
                H.eq(ids(on_disk(p, t.id)), { 100, 50, 51 })
            end)
            -- One the forge no longer holds is said so, and the fetch after shows what it holds.
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                local submitted = { author = "You", time = "2026-12-08T10:00:00Z", lines = { "first" }, forge_id = 60 }
                Fake.install({
                    requests = requests,
                    threads = { d1(p, { submitted }) },
                    fail = { call = "delete_pending", err = "HTTP 404", status = 404 },
                })
                answer(true)
                Pending.delete(t, 50, { toplevel = p.root })
                wait_idle(p)
                H.eq(call_names(), { "request", "delete_pending", "user", "request", "threads" })
                H.eq(notes, {
                    {
                        "parley: your pending comment is no longer on Fake (submitted or deleted): the fetch after it "
                            .. "shows what is there",
                        WARN,
                    },
                })
                H.eq(ids(on_disk(p, t.id)), { 100, 60 })
            end)
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                Fake.install({
                    requests = requests,
                    threads = deleting(p),
                    fail = { call = "delete_pending", err = "HTTP 502", status = 502 },
                })
                answer(true)
                Pending.delete(t, 50, { toplevel = p.root })
                wait_idle(p)
                H.eq(call_names(), { "request", "delete_pending", "user", "request", "threads" })
                H.eq(notes, {
                    {
                        "parley: your pending comment on #7 may have been deleted: HTTP 502; the fetch after it will tell",
                        WARN,
                    },
                })
                -- The forge's list after it holds the comment no longer.
                H.eq(ids(on_disk(p, t.id)), { 100, 51 })
            end)
        end,
    },
    {
        "a delete from a checkout of another repo is refused before asking",
        function()
            with_forge({}, function(p)
                local t = fetched(p, d1(p, mine()))
                H.git(p.root, "remote", "set-url", "origin", "git@forge.example:group/other.git")
                local asked = answer(true)
                Pending.delete(t, 50, { toplevel = p.root })
                wait_idle(p)
                H.eq({ asked.question, Fake.calls }, { nil, {} })
                H.eq(notes, {
                    {
                        "parley: this review thread is for group/repo on forge.example, and this checkout's is "
                            .. "group/other on forge.example: delete your pending comment in it from a checkout of "
                            .. "group/repo",
                        WARN,
                    },
                })
            end)
        end,
    },
}
