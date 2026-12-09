local Config = require("parley.config")
local Fake = require("tests.forge_fake")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local H = require("tests.harness")
local Store = require("parley.store")
local Submit = require("parley.forge.submit")
local Threads = require("parley.threads")

-- A token no message would hold by chance.
local TOKEN = "s3cret-TOKEN"
local STAMP = { name = "fake", host = "forge.example", repo = "group/repo" }
local INFO, WARN, ERROR = vim.log.levels.INFO, vim.log.levels.WARN, vim.log.levels.ERROR
local REQUESTS = { { number = 7, title = "First", url = "u", state = "open" } }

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

--- Review thread d1 of request 7 as the forge gives it: a reviewer's note on line 3 of a.lua, then your pending
--- comment 50, "first".
---@return parley.ForgeThread
local function d1(p)
    return {
        id = "20261208T090000Z-d001",
        path = "a.lua",
        side = "new",
        first = 3,
        last = 3,
        base = { commit = p.head, path = "a.lua" },
        resolved = false,
        comments = {
            { author = "Rhea Viewer", time = "2026-12-08T09:00:00Z", lines = { "note" }, forge_id = 100 },
            { author = "You", lines = { "first" }, forge_id = 50, pending = true },
        },
        forge = vim.tbl_extend("force", STAMP, { number = 7, thread_id = "d1", position = { line = 3 } }),
    }
end

--- Your pending comment 50 in review thread d1, as `pending` gives it.
local PENDING_50 = { comment_id = 50, lines = { "first" }, thread_id = "d1" }

-- The notifications of the test running, as { msg, level }.
local notes = {}

-- What the test's pickers and inputs were asked, each as { items, opts } or { opts }.
local asked = { select = {}, input = {} }

---@return string[]
local function call_names()
    return vim.tbl_map(function(call)
        return call[1]
    end, Fake.calls)
end

--- The review given to the made-up forge's `submit`, or nil when it was not called.
local function submitted()
    for _, call in ipairs(Fake.calls) do
        if call[1] == "submit" then
            return call[4]
        end
    end
end

--- Answers each picker with the item `choice` names, none when nil, and each input with `text`, keeping what they were
--- asked in `asked`.
---@param choice string|nil
---@param text string|nil
local function answering(choice, text)
    vim.ui.select = function(items, opts, cb)
        table.insert(asked.select, { items, opts })
        local index = nil ---@type integer|nil
        for i, item in ipairs(items) do
            if item == choice then
                index = i
            end
        end
        cb(index and items[index] or nil, index)
    end
    vim.ui.input = function(opts, cb)
        table.insert(asked.input, { opts })
        cb(text)
    end
end

--- Runs `body` with a project of its own on the made-up forge answering `spec` (request 7 and review thread d1 unless
--- it says), every notification kept in `notes`, none holding the token; then puts everything back.
---@param spec parley.FakeForgeSpec
local function with_forge(spec, body)
    local p = project()
    spec.requests = spec.requests or REQUESTS
    spec.threads = spec.threads or { d1(p) }
    Fake.install(spec)
    notes = {}
    asked = { select = {}, input = {} }
    local leaked = false
    local notify, select, input = vim.notify, vim.ui.select, vim.ui.input
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
        leaked = leaked or tostring(msg):find(TOKEN, 1, true) ~= nil
    end
    local ok, err = pcall(body, p)
    vim.notify, vim.ui.select, vim.ui.input = notify, select, input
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

--- Starts a submit on `p`'s thread folder from its checkout, and waits for it and the fetch after it.
local function submit(p)
    Submit.run(p.dir, { toplevel = p.root })
    wait_idle(p)
end

-- The forge calls of a submit done: the fetch first, the submit's own, then the fetch after.
local DONE_CALLS = { "user", "request", "threads", "request", "pending", "pending", "submit", "request", "threads" }

return {
    {
        "submit fetches first, lists the pending comments, and the event picked reaches submit with ids and summary",
        function()
            local pending = {
                { comment_id = 70, lines = { "", "about the whole", "change" } },
                PENDING_50,
                { comment_id = 60, lines = { "a new one" }, path = "a.lua", side = "new", first = 5, last = 6 },
                { comment_id = 80, lines = { "an orphan reply" }, thread_id = "d9" },
            }
            with_forge({ pending = pending }, function(p)
                answering("Approve", "Looks good")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                H.eq(submitted(), { event = "approve", summary = { "Looks good" }, ids = { 70, 50, 60, 80 } })
                H.eq(asked.select, {
                    {
                        { "Comment", "Approve", "Request changes", "Cancel" },
                        {
                            prompt = table.concat({
                                "4 pending comments on #7:",
                                "  a.lua line 3: first",
                                "  a.lua lines 5-6: a new one",
                                "  reply: an orphan reply",
                                "  general: about the whole",
                                "Submit your review of #7 as:",
                            }, "\n"),
                        },
                    },
                })
                H.eq(asked.input, { { { prompt = "Summary (empty for none): " } } })
                H.eq(notes, { { "parley: submitted your review of #7: 4 comments, approved", INFO } })
            end)
        end,
    },
    {
        "submit offers only the forge's events, and an empty summary sends none",
        function()
            with_forge({ pending = { PENDING_50 }, events = { "comment", "approve" } }, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                H.eq(asked.select[1][1], { "Comment", "Approve", "Cancel" })
                H.eq(submitted(), { event = "comment", ids = { 50 } })
                H.eq(notes, { { "parley: submitted your review of #7: 1 comment, commented", INFO } })
            end)
            with_forge({ pending = { PENDING_50 } }, function(p)
                answering("Request changes", "Not yet")
                submit(p)
                H.eq(submitted(), { event = "request_changes", summary = { "Not yet" }, ids = { 50 } })
                H.eq(notes, { { "parley: submitted your review of #7: 1 comment, changes requested", INFO } })
            end)
        end,
    },
    {
        "cancel, no choice or a cancelled summary sends nothing",
        function()
            for _, case in ipairs({ { "Cancel", "x" }, { nil, "x" }, { "Comment", nil } }) do
                with_forge({ pending = { PENDING_50 } }, function(p)
                    answering(case[1], case[2])
                    submit(p)
                    H.eq(call_names(), { "user", "request", "threads", "request", "pending" })
                    H.eq(notes, {})
                end)
            end
        end,
    },
    {
        "nothing pending refuses, asking nothing",
        function()
            with_forge({}, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending" })
                H.eq({ asked.select, asked.input }, { {}, {} })
                H.eq(notes, { { "parley: nothing pending to submit on #7", WARN } })
            end)
        end,
    },
    {
        "submit refuses when the pending set changed after the list",
        function()
            local reads = 0
            local spec = {
                pending = function()
                    reads = reads + 1
                    local added = { comment_id = 51, lines = { "added on the page" }, thread_id = "d1" }
                    return reads == 1 and { PENDING_50 } or { PENDING_50, added }
                end,
            }
            with_forge(spec, function(p)
                answering("Approve", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending", "pending" })
                H.eq(notes, {
                    { "parley: your pending comments changed since they were listed: submit again", WARN },
                })
            end)
            -- The same ids in another order are the same set.
            local other = { comment_id = 60, lines = { "x" } }
            reads = 0
            spec.pending = function()
                reads = reads + 1
                return reads == 1 and { PENDING_50, other } or { other, PENDING_50 }
            end
            with_forge(spec, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                H.eq(submitted().ids, { 50, 60 })
            end)
        end,
    },
    {
        "submit refuses while a pending comment of the folder is being edited",
        function()
            with_forge({ pending = { PENDING_50 } }, function(p)
                H.eq(Forge.apply(p.dir, assert(Store.read_request(p.dir)), { d1(p) }).errors, {})
                Threads.all(p.dir)
                Threads.sync_dir(p.dir)
                local t = assert(Threads.get(p.dir, d1(p).id))
                H.ok(Threads.take_back(t, t.comments[2]))
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request" })
                H.eq({ asked.select, asked.input }, { {}, {} })
                local msg = "parley: you are editing a pending comment: post or discard the edit first (:Parley post / "
                    .. ":Parley delete)"
                H.eq(notes, { { msg, WARN } })
            end)
        end,
    },
    {
        "the list warns of a draft of the folder whose post is of unknown outcome",
        function()
            with_forge({ pending = { PENDING_50 } }, function(p)
                H.eq(Forge.apply(p.dir, assert(Store.read_request(p.dir)), { d1(p) }).errors, {})
                Threads.all(p.dir)
                Threads.sync_dir(p.dir)
                local t = assert(Threads.get(p.dir, d1(p).id))
                Threads.set_reply(t, { "hello" })
                H.ok(Threads.set_posting(t, { lines = { "hello" }, at = Format.now(), number = 7, pending = true }))
                answering("Cancel", "")
                submit(p)
                local warning = "warning: the reply on line 3 of a.lua may have been posted; if it went to your "
                    .. "pending review, it is listed above"
                local list = { "1 pending comment on #7:", "  a.lua line 3: first", warning }
                table.insert(list, "Submit your review of #7 as:")
                H.eq(asked.select[1][2].prompt, table.concat(list, "\n"))
            end)
        end,
    },
    {
        "a submit refused says so, and one of unknown outcome says it may have been submitted and fetches",
        function()
            local refused = { call = "submit", err = "HTTP 403", status = 403 }
            with_forge({ pending = { PENDING_50 }, fail = refused }, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending", "pending", "submit" })
                H.eq(notes, { { "parley: could not submit your review of #7: HTTP 403", ERROR } })
            end)
            local unknown = { call = "submit", err = "HTTP 502", status = 502 }
            with_forge({ pending = { PENDING_50 }, fail = unknown }, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                local msg = "parley: your review of #7 may have been submitted: HTTP 502; the fetch after will tell"
                H.eq(notes, { { msg, WARN } })
            end)
        end,
    },
    {
        "a review published but not approved is said as a warning",
        function()
            with_forge({ pending = { PENDING_50 }, not_approved = "HTTP 403" }, function(p)
                answering("Approve", "")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                H.eq(notes, {
                    { "parley: submitted your review of #7: 1 comment, but could not approve it: HTTP 403", WARN },
                })
            end)
        end,
    },
    {
        "submit on a folder with no request fetched from the checkout's repo says to fetch first, and calls nothing",
        function()
            with_forge({ pending = { PENDING_50 } }, function(p)
                local stored = assert(Store.read_request(p.dir))
                assert(Store.write_request(p.dir, vim.tbl_extend("force", stored, { repo = "group/other" })))
                answering("Comment", "")
                submit(p)
                H.eq(Fake.calls, {})
                local msg = "parley: this thread folder's request is now for #7 in group/other on forge.example: fetch "
                    .. "the request first: :Parley fetch"
                H.eq(notes, { { msg, WARN } })
            end)
        end,
    },
}
