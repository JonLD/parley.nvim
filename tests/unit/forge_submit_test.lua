local Config = require("parley.config")
local Fake = require("tests.forge_fake")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local H = require("tests.harness")
local Store = require("parley.store")
local Submit = require("parley.forge.submit")
local Threads = require("parley.threads")
local Util = require("parley.util")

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

-- What the test's questions and summary windows were asked, each as { question, buttons } or { title }.
local asked = { choose = {}, edit = {} }

-- The window `Util.edit` opens, which `answering` replaces.
local edit = Util.edit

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

--- Answers each question with the button `choice` names less its "&", none when nil, and each summary window with the
--- lines of `text`, or as closed unwritten when nil, keeping what they were asked in `asked`; runs `meanwhile` while
--- the question is open.
---@param choice string|nil
---@param text string|nil
---@param meanwhile? fun()
local function answering(choice, text, meanwhile)
    Util.choose = function(question, buttons)
        table.insert(asked.choose, { question, buttons })
        if meanwhile then
            meanwhile()
        end
        for i, button in ipairs(buttons) do
            if button:gsub("&", "") == choice then
                return i
            end
        end
    end
    Util.edit = function(opts, cb)
        table.insert(asked.edit, { opts.title })
        cb(text and vim.split(text, "\n", { plain = true }))
    end
end

--- Puts a snacks stand-in where requiring snacks finds it, whose picker keeps what it was opened with in `asked.picker`
--- and is answered on the next turn of the loop with the action named `action`, or closed when nil. Every question and
--- summary window is answered as `answering` answers them.
---@param action string|nil
---@param text string|nil
local function picking(action, text)
    answering(nil, text)
    asked.picker = {}
    package.loaded.snacks = {
        picker = {
            pick = function(opts)
                table.insert(asked.picker, opts)
                local picker = {}
                function picker.close()
                    opts.on_close(picker)
                end
                vim.schedule(function()
                    if action then
                        opts.actions[action].action(picker)
                    else
                        picker:close()
                    end
                end)
            end,
        },
    }
end

--- Writes review thread d1 in `p`'s thread folder as a fetch would, and gives its live thread.
---@return parley.Thread
local function fetched(p)
    H.eq(Forge.apply(p.dir, assert(Store.read_request(p.dir)), { d1(p) }).errors, {})
    Threads.all(p.dir)
    Threads.sync_dir(p.dir)
    return assert(Threads.get(p.dir, d1(p).id))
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
    asked = { choose = {}, edit = {} }
    local leaked = false
    local notify, choose = vim.notify, Util.choose
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
        leaked = leaked or tostring(msg):find(TOKEN, 1, true) ~= nil
    end
    local ok, err = pcall(body, p)
    vim.notify, Util.choose, Util.edit = notify, choose, edit
    package.loaded.snacks = nil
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

--- Starts a submit on `p`'s thread folder from its checkout, answering its question Comment and its summary window for
--- real: puts `lines` in the window, unless nil, runs `close` there, and waits for the submit and the fetch after it.
--- Gives the window's title, footer and the lines it opened with.
---@param p table
---@param lines string[]|nil
---@param close string
---@return { title: string, footer: string, lines: string[] }
local function submit_in_window(p, lines, close)
    answering("Comment", nil)
    Util.edit = edit
    Submit.run(p.dir, { toplevel = p.root })
    H.ok(
        vim.wait(5000, function()
            return vim.bo.filetype == "markdown" and vim.api.nvim_win_get_config(0).relative ~= ""
        end),
        "no summary window opened"
    )
    local cfg = vim.api.nvim_win_get_config(0)
    local opened =
        { title = cfg.title[1][1], footer = cfg.footer[1][1], lines = vim.api.nvim_buf_get_lines(0, 0, -1, false) }
    if lines then
        vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    end
    vim.cmd(close)
    vim.cmd.stopinsert()
    wait_idle(p)
    return opened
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
                -- The whole list is in the question.
                H.eq(asked.choose, {
                    {
                        table.concat({
                            "4 pending comments on #7:",
                            "  a.lua line 3: first",
                            "  a.lua lines 5-6: a new one",
                            "  reply: an orphan reply",
                            "  general: about the whole",
                            "Submit your review of #7 as:",
                        }, "\n"),
                        { "C&omment", "&Approve", "&Request changes", "&Cancel" },
                    },
                })
                H.eq(asked.edit, { { "Summary of your review of #7 (empty for none)" } })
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
                H.eq(asked.choose[1][2], { "C&omment", "&Approve", "&Cancel" })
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
        "the summary is the window's lines written and closed, blank lines none; closed unsaved sends nothing",
        function()
            local written = { "Looks good", "", "- one more thing" }
            local cases = {
                { written, "wq", DONE_CALLS, written },
                { { "", "  " }, "wq", DONE_CALLS },
                { nil, "x", DONE_CALLS },
                { { "Looks good" }, "q!", { "user", "request", "threads", "request", "pending" } },
            }
            for _, case in ipairs(cases) do
                local lines, close, calls, summary = unpack(case)
                with_forge({ pending = { PENDING_50 } }, function(p)
                    local opened = submit_in_window(p, lines, close)
                    H.eq(opened, {
                        title = " Summary of your review of #7 (empty for none) ",
                        footer = " closed saved (:wq) submits what was written; closed unsaved (:q!) cancels ",
                        lines = { "" },
                    })
                    H.eq(call_names(), calls, close)
                    if close ~= "q!" then
                        H.eq(submitted(), { event = "comment", summary = summary, ids = { 50 } })
                        H.eq(notes, { { "parley: submitted your review of #7: 1 comment, commented", INFO } })
                    else
                        H.eq(notes, {})
                    end
                end)
            end
        end,
    },
    {
        "a summary not sent, or failed and not left pending, fills the next summary window until a submit goes out",
        function()
            local first, second = { "First go", "at it" }, { "Second go" }
            -- Refused as the pending comments changed, then cancelled: both keep it.
            local reads = 0
            local spec = {
                pending = function()
                    reads = reads + 1
                    local added = { comment_id = 51, lines = { "added on the page" }, thread_id = "d1" }
                    return reads == 1 and { PENDING_50 } or { PENDING_50, added }
                end,
            }
            with_forge(spec, function(p)
                H.eq(submit_in_window(p, first, "wq").lines, { "" })
                H.eq(notes, { { "parley: your pending comments changed since they were listed: submit again", WARN } })
                H.eq(submit_in_window(p, { "changed my mind" }, "q!").lines, first)
                H.eq(submit_in_window(p, nil, "wq").lines, first)
                H.eq(submitted().summary, first)
                H.eq(submit_in_window(p, nil, "q!").lines, { "" })
            end)
            -- Failed: kept; then done with another: dropped.
            with_forge(
                { pending = { PENDING_50 }, fail = { call = "submit", err = "HTTP 403", status = 403, nth = 1 } },
                function(p)
                    submit_in_window(p, first, "wq")
                    H.eq(notes[1], { "parley: could not submit your review of #7: HTTP 403", ERROR })
                    H.eq(submit_in_window(p, second, "wq").lines, first)
                    H.eq(submitted().summary, first)
                    H.eq(submit_in_window(p, nil, "q!").lines, { "" })
                end
            )
            -- Failed with the summary left pending on the forge, where the next list holds it: dropped.
            local left = { call = "submit", err = "HTTP 422", status = 422, nth = 1, result = { summary_left = true } }
            with_forge({ pending = { PENDING_50 }, fail = left }, function(p)
                submit_in_window(p, first, "wq")
                H.eq(notes[1], { "parley: could not submit your review of #7: HTTP 422", ERROR })
                H.eq(submit_in_window(p, nil, "q!").lines, { "" })
            end)
            -- Of unknown outcome: dropped.
            with_forge(
                { pending = { PENDING_50 }, fail = { call = "submit", err = "HTTP 502", status = 502, nth = 1 } },
                function(p)
                    submit_in_window(p, first, "wq")
                    H.eq(submit_in_window(p, nil, "q!").lines, { "" })
                end
            )
            -- Blank lines written drop what was kept.
            with_forge(
                { pending = { PENDING_50 }, fail = { call = "submit", err = "HTTP 403", status = 403 } },
                function(p)
                    submit_in_window(p, first, "wq")
                    H.eq(submit_in_window(p, { "" }, "wq").lines, first)
                    H.eq(submit_in_window(p, nil, "q!").lines, { "" })
                end
            )
        end,
    },
    {
        "nothing pending refuses, asking nothing",
        function()
            with_forge({}, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending" })
                H.eq({ asked.choose, asked.edit }, { {}, {} })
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
        "submit refuses while a pending comment of the folder is being edited, naming where",
        function()
            local msg = "parley: you are editing a pending comment in a.lua line 3: post or discard the edit first "
                .. "(:Parley post / :Parley delete)"
            with_forge({ pending = { PENDING_50 } }, function(p)
                local t = fetched(p)
                H.ok(Threads.take_back(t, t.comments[2]))
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request" })
                H.eq({ asked.choose, asked.edit }, { {}, {} })
                H.eq(notes, { { msg, WARN } })
            end)
            -- An edit started while the question was open.
            with_forge({ pending = { PENDING_50 } }, function(p)
                answering("Comment", "Looks good", function()
                    local t = assert(Threads.get(p.dir, d1(p).id))
                    H.ok(Threads.take_back(t, t.comments[2]))
                end)
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending" })
                H.eq({ #asked.choose, #asked.edit }, { 1, 1 })
                H.eq(notes, { { msg, WARN } })
            end)
            -- Several edits, one emptied, are each named, in path then line order.
            with_forge({ pending = { PENDING_50 } }, function(p)
                local later = H.seed(p, { path = "a.lua", kind = "review", first = 7, last = 8, reply = { "x" } })
                Config.setup({ dir = p.base, forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
                Threads.reload()
                local t = fetched(p)
                H.ok(Threads.take_back(t, t.comments[2]))
                Threads.set_reply(t, nil)
                Threads.flush()
                H.ok(Threads.set_editing(assert(Threads.get(p.dir, later.id)), { comment_id = 70 }))
                answering("Comment", "")
                submit(p)
                H.eq(notes, {
                    {
                        "parley: you are editing pending comments in a.lua line 3 and a.lua lines 7-8: post or discard "
                            .. "each edit first (:Parley post / :Parley delete)",
                        WARN,
                    },
                })
            end)
        end,
    },
    {
        "the list warns of each draft of the folder whose post is of unknown outcome",
        function()
            with_forge({ pending = { PENDING_50 } }, function(p)
                local t = fetched(p)
                Threads.set_reply(t, { "hello" })
                H.ok(Threads.set_posting(t, { lines = { "hello" }, at = Format.now(), number = 7, pending = true }))
                -- A draft that may have been posted as a general comment.
                local draft = H.seed(p, { path = "a.lua", kind = "review", first = 6, last = 7, reply = { "off" } })
                Config.setup({ dir = p.base, forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
                Threads.reload()
                Threads.all(p.dir)
                draft = assert(Threads.get(p.dir, draft.id))
                local mark = { lines = { "off" }, at = Format.now(), number = 7, general = true, pending = true }
                H.ok(Threads.set_posting(draft, mark))
                answering("Cancel", "")
                submit(p)
                local tail = "; if it went to your pending review, it is in this list"
                H.eq(
                    asked.choose[1][1],
                    table.concat({
                        "1 pending comment on #7:",
                        "  a.lua line 3: first",
                        "warning: the reply on line 3 of a.lua may have been posted" .. tail,
                        "warning: the draft on lines 6-7 of a.lua may have been posted as a general comment" .. tail,
                        "Submit your review of #7 as:",
                    }, "\n")
                )
            end)
        end,
    },
    {
        "a failed read of the pending comments fails the submit, sending nothing",
        function()
            local fail = { call = "pending", err = "HTTP 500", status = 500 }
            with_forge({ pending = { PENDING_50 }, fail = fail }, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending" })
                H.eq(asked.choose, {})
                H.eq(notes, { { "parley: could not read your pending comments on #7: HTTP 500", ERROR } })
            end)
            fail.nth = 2
            with_forge({ pending = { PENDING_50 }, fail = fail }, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending", "pending" })
                H.eq(notes, { { "parley: could not read your pending comments on #7: HTTP 500", ERROR } })
            end)
        end,
    },
    {
        "a fetch first that fails says so, and the submit goes ahead",
        function()
            local fail = { call = "threads", err = "HTTP 500", status = 500, nth = 1 }
            with_forge({ pending = { PENDING_50 }, fail = fail }, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                H.eq(submitted(), { event = "comment", ids = { 50 } })
                H.eq(notes, {
                    { "parley: could not fetch #7: HTTP 500", ERROR },
                    { "parley: submitted your review of #7: 1 comment, commented", INFO },
                })
            end)
        end,
    },
    {
        "a request that is not open is refused, nothing read or sent",
        function()
            local merged = { { number = 7, title = "First", url = "u", state = "merged" } }
            with_forge({ pending = { PENDING_50 }, requests = merged }, function(p)
                answering("Comment", "")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request" })
                H.eq(asked.choose, {})
                H.eq(notes, { { "parley: #7 is merged, so nothing was submitted", WARN } })
            end)
        end,
    },
    {
        "a failed submit that sent a summary fetches after, as the summary may be pending",
        function()
            local fail = { call = "submit", err = "the summary was not published", unsent = true }
            with_forge({ pending = { PENDING_50 }, fail = fail }, function(p)
                answering("Comment", "Looks good")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                H.eq(notes, {
                    { "parley: could not submit your review of #7: the summary was not published", ERROR },
                })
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
            -- An approval whose outcome is unknown may have been made.
            with_forge({ pending = { PENDING_50 }, not_approved = "HTTP 502", approval_unknown = true }, function(p)
                answering("Approve", "")
                submit(p)
                H.eq(notes, {
                    { "parley: submitted your review of #7: 1 comment, but may not have approved it: HTTP 502", WARN },
                })
            end)
        end,
    },
    {
        "the question says how many drafts for the request are unsent and not part of the review",
        function()
            with_forge({ pending = { PENDING_50 } }, function(p)
                H.seed(p, { path = "a.lua", kind = "review", first = 6, reply = { "a draft" }, forge = STAMP })
                -- A draft with no text, and a reply in a review thread of another request, are not counted.
                H.seed(p, { path = "a.lua", kind = "review", first = 8 })
                local other = vim.tbl_extend("force", STAMP, { number = 8, thread_id = "e1", position = { line = 9 } })
                H.seed(p, { path = "a.lua", kind = "review", first = 9, reply = { "elsewhere" }, forge = other })
                Config.setup({ dir = p.base, forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
                Threads.reload()
                local t = fetched(p)
                Threads.set_reply(t, { "a reply not posted" })
                Threads.flush()
                answering("Cancel", "")
                submit(p)
                H.eq(
                    asked.choose[1][1],
                    table.concat({
                        "1 pending comment on #7:",
                        "  a.lua line 3: first",
                        "2 unsent drafts are not part of this review (post them first to include them)",
                        "Submit your review of #7 as:",
                    }, "\n")
                )
            end)
            with_forge({ pending = { PENDING_50 } }, function(p)
                H.seed(p, { path = "a.lua", kind = "review", first = 6, reply = { "a draft" } })
                Config.setup({ dir = p.base, forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
                Threads.reload()
                Threads.all(p.dir)
                answering("Cancel", "")
                submit(p)
                H.has(asked.choose[1][1], "\n1 unsent draft is not part of this review (post it first to include it)\n")
            end)
        end,
    },
    {
        "a reply in a pending new review thread is not counted as unsent, as it cannot be posted before the submit",
        function()
            local held_comment = { comment_id = 60, lines = { "second" }, thread_id = "pending-60" }
            local spec = { pending = { PENDING_50, held_comment } }
            with_forge(spec, function(p)
                local held = {
                    id = "20261208T090000Z-p060",
                    path = "a.lua",
                    side = "new",
                    first = 5,
                    last = 5,
                    base = { commit = p.head, path = "a.lua" },
                    resolved = false,
                    comments = { { author = "You", lines = { "second" }, forge_id = 60, pending = true } },
                    forge = vim.tbl_extend(
                        "force",
                        STAMP,
                        { number = 7, thread_id = "pending-60", pending = true, position = { line = 5 } }
                    ),
                }
                table.insert(spec.threads, held)
                H.eq(Forge.apply(p.dir, assert(Store.read_request(p.dir)), spec.threads).errors, {})
                Threads.all(p.dir)
                Threads.sync_dir(p.dir)
                Threads.set_reply(assert(Threads.get(p.dir, d1(p).id)), { "a reply not posted" })
                Threads.set_reply(assert(Threads.get(p.dir, held.id)), { "a reply held" })
                Threads.flush()
                answering("Cancel", "")
                submit(p)
                H.eq(
                    asked.choose[1][1],
                    table.concat({
                        "2 pending comments on #7:",
                        "  a.lua line 3: first",
                        "  a.lua line 5: second",
                        "1 unsent draft is not part of this review (post it first to include it)",
                        "Submit your review of #7 as:",
                    }, "\n")
                )
            end)
        end,
    },
    {
        "with snacks, the picker lists the pending comments, and its key's event reaches submit with every id listed",
        function()
            local pending = {
                { comment_id = 70, lines = { "", "about the whole", "change" } },
                PENDING_50,
                { comment_id = 60, lines = { "a new one" }, path = "a.lua", side = "new", first = 5, last = 6 },
            }
            with_forge({ pending = pending, events = { "comment", "approve" } }, function(p)
                picking("parley_approve", "Looks good")
                submit(p)
                H.eq(call_names(), DONE_CALLS)
                H.eq(asked.choose, {})
                H.eq(#asked.picker, 1)
                local opts = asked.picker[1]
                H.eq(opts.title, "Submit your review of #7 (3 pending)")
                H.eq(
                    vim.tbl_map(function(item)
                        return { item.text, item.preview.text }
                    end, opts.items),
                    {
                        { "a.lua line 3: first", "first" },
                        { "a.lua lines 5-6: a new one", "a new one" },
                        { "general: about the whole", "\nabout the whole\nchange" },
                    }
                )
                H.eq(opts.actions.parley_request_changes, nil)
                H.eq(opts.win.list.keys["<C-a>"][1], "parley_approve")
                H.eq(submitted(), { event = "approve", summary = { "Looks good" }, ids = { 70, 50, 60 } })
                H.eq(notes, { { "parley: submitted your review of #7: 3 comments, approved", INFO } })
            end)
        end,
    },
    {
        'with snacks, closing the picker sends nothing, and forge.review_list = "question" asks the question',
        function()
            with_forge({ pending = { PENDING_50 } }, function(p)
                picking(nil, "x")
                submit(p)
                H.eq(call_names(), { "user", "request", "threads", "request", "pending" })
                H.eq({ #asked.picker, asked.edit }, { 1, {} })
                H.eq(notes, {})
            end)
            with_forge({ pending = { PENDING_50 } }, function(p)
                local forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false, review_list = "question" }
                Config.setup({ dir = p.base, forge = forge })
                picking("parley_approve", "")
                answering("Comment", "")
                submit(p)
                H.eq(asked.picker, {})
                H.eq(#asked.choose, 1)
                H.eq(submitted(), { event = "comment", ids = { 50 } })
            end)
        end,
    },
    {
        "the picker warns of a draft of unknown outcome, its text in the preview, and shows the unsent drafts",
        function()
            with_forge({ pending = { PENDING_50 } }, function(p)
                H.seed(p, { path = "a.lua", kind = "review", first = 8, reply = { "a draft" }, forge = STAMP })
                local draft = H.seed(p, { path = "a.lua", kind = "review", first = 6, last = 7, reply = { "off" } })
                Config.setup({ dir = p.base, forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
                Threads.reload()
                Threads.all(p.dir)
                draft = assert(Threads.get(p.dir, draft.id))
                local mark =
                    { lines = { "off", "more" }, at = Format.now(), number = 7, general = true, pending = true }
                H.ok(Threads.set_posting(draft, mark))
                picking(nil, "")
                submit(p)
                local warning = "warning: the draft on lines 6-7 of a.lua may have been posted as a general comment; "
                    .. "if it went to your pending review, it is in this list"
                local unsent = "1 unsent draft is not part of this review (post it first to include it)"
                H.eq(asked.picker[1].title, "Submit your review of #7 (1 pending, 1 warning, 1 unsent)")
                H.eq(
                    vim.tbl_map(function(item)
                        return { item.text, item.hl, item.preview.text }
                    end, asked.picker[1].items),
                    {
                        { warning, "ParleySubmitWarning", warning .. "\n\noff\nmore" },
                        { unsent, "ParleySubmitUnsent", unsent },
                        { "a.lua line 3: first", nil, "first" },
                    }
                )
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
