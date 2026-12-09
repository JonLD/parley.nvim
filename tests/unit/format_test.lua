local Format = require("parley.format")
local H = require("tests.harness")

local function thread(extra)
    return vim.tbl_extend("force", {
        id = "20261202T164700Z-3fa2",
        kind = "ai",
        path = "lua/a.lua",
        side = "new",
        first = 5,
        last = 7,
        base = { snapshot = "abc" },
        resolved = false,
        outdated = false,
        comments = {
            { author = "Claude", time = "2026-12-02T16:47:00Z", lines = { "first", "", "second para" } },
            { author = "You", time = "2026-12-02T16:48:00Z", lines = { "agreed" } },
        },
        reply = { "one more", "thing" },
    }, extra or {})
end

return {
    {
        "round trip",
        function()
            local t = thread()
            H.eq(Format.parse(Format.serialise(t, { "local x = 1" })), t)
        end,
    },
    {
        "a base that is a commit and path round-trips",
        function()
            local t = thread({ base = { commit = "abc", path = "a.lua" } })
            H.eq(Format.parse(Format.serialise(t, { "local x = 1" })), t)
        end,
    },
    {
        "a comment ready to resolve keeps its mark, written after its time",
        function()
            local t = thread()
            t.comments[2] = { author = "Claude", time = "2026-12-02T16:48:00Z", lines = { "done" } }
            t.comments[2].ready_to_resolve = true
            local text = Format.serialise(t, { "local x = 1" })
            H.has(text, '<!-- comment {"author":"Claude","time":"2026-12-02T16:48:00Z","ready_to_resolve":true} -->')
            H.eq(Format.parse(text), t)
        end,
    },
    {
        "a thread is ready to resolve while its last comment carries the mark and it is not resolved",
        function()
            local t = thread()
            H.eq(Format.ready_to_resolve(t), false)
            t.comments[1].ready_to_resolve = true
            H.eq(Format.ready_to_resolve(t), false)
            t.comments[2].ready_to_resolve = true
            H.eq(Format.ready_to_resolve(t), true)
            t.resolved = true
            H.eq(Format.ready_to_resolve(t), false)
            t.resolved = false
            H.eq(Format.ready_to_resolve(t), true, "unresolving shows the mark again")
            t.kind = "review"
            H.eq(Format.ready_to_resolve(t), false, "only AI threads are ready to resolve")
            H.eq(Format.ready_to_resolve(thread({ comments = {} })), false)
        end,
    },
    {
        "first line is the thread marker and the quote is fenced",
        function()
            local text = Format.serialise(thread(), { "local x = 1" })
            H.ok(vim.startswith(text, "<!-- thread {"))
            H.has(text, "\n```\nlocal x = 1\n```\n")
            H.ok(vim.endswith(text, "thing\n") and not vim.endswith(text, "\n\n"))
        end,
    },
    {
        "no reply and empty reply are different",
        function()
            H.eq(Format.parse(Format.serialise(thread({ reply = false }))).reply, nil)
            H.eq(Format.parse(Format.serialise(thread({ reply = { "" } }))).reply, { "" })
        end,
    },
    {
        "text that looks like a marker survives",
        function()
            local lines = { '<!-- comment {"author":"x"} -->', "<!-- reply -->", "\\<!-- thread {} -->" }
            local t = thread({ reply = lines })
            t.comments[1].lines = lines
            H.eq(Format.parse(Format.serialise(t, lines)), t)
        end,
    },
    {
        "unknown keys are kept",
        function()
            local t = thread({ other_tool = { thread_id = "d1" } })
            t.comments[1].note_id = 42
            H.eq(Format.parse(Format.serialise(t)), t)
        end,
    },
    {
        "JSON null in an unknown key survives a round trip",
        function()
            local text = '<!-- thread {"id":"a","kind":"ai","path":"p","side":"new","first":1,"last":1,'
                .. '"base":{"snapshot":"s"},"title":null,"outdated":null,'
                .. '"position":{"old_line":null,"new_line":4},"x":null} -->\n'
                .. '\n<!-- comment {"author":"Claude","time":"t","note":null} -->\nhi\n'
            local t = assert(Format.parse(text))
            H.eq({ t.title, t.outdated }, { nil, false })
            local out = Format.serialise(t)
            H.has(out, '"old_line":null')
            H.has(out, '"x":null')
            H.has(out, '"note":null')
            H.ok(not out:find('"title"', 1, true), out)
        end,
    },
    {
        "CRLF input reads the same as LF",
        function()
            local text = Format.serialise(thread(), { "q" })
            H.eq(Format.parse((text:gsub("\n", "\r\n"))), thread())
        end,
    },
    {
        "defaults for a hand-written minimal file",
        function()
            local t = Format.parse(
                '<!-- thread {"id":"a","kind":"ai","path":"p","side":"new","first":1,"last":1,"base":{"snapshot":"s"}} -->\n'
            )
            H.eq({ t.resolved, t.outdated, t.comments, t.reply }, { false, false, {}, nil })
        end,
    },
    {
        "bad files give an error and no thread",
        function()
            for _, text in ipairs({ "", "hello\n", "<!-- thread {not json} -->\n", '<!-- thread {"id":"a"} -->\n' }) do
                local t, err = Format.parse(text)
                H.eq(t, nil)
                H.ok(type(err) == "string" and err ~= "")
            end
        end,
    },
    {
        "values parley cannot use give an error naming the field",
        function()
            local function marker(fields)
                local base = { id = "a", kind = "ai", path = "p", side = "new", first = 1, last = 2 }
                base.base = { snapshot = "abc" }
                return "<!-- thread " .. vim.json.encode(vim.tbl_extend("force", base, fields)) .. " -->\n"
            end
            local function comment(fields)
                local base = { author = "Claude", time = "2026-12-02T16:47:00Z" }
                local json = vim.json.encode(vim.tbl_extend("force", base, fields))
                return marker({}) .. "\n<!-- comment " .. json .. " -->\nhi\n"
            end
            local cases = {
                { marker({ kind = "note" }), "kind" },
                { marker({ side = "both" }), "side" },
                { marker({ first = 1.5 }), "first" },
                { marker({ last = 2.5 }), "last" },
                { marker({ first = 0 }), "first" },
                { marker({ first = 3, last = 2 }), "last" },
                { marker({ base = vim.NIL }), "base" },
                { marker({ base = "abc" }), "base" },
                { marker({ base = { snapshot = 5 } }), "base" },
                { marker({ resolved = "yes" }), "resolved" },
                { marker({ outdated = true }), "outdated" },
                { marker({ title = 5 }), "title" },
                { marker({ severity = {} }), "severity" },
                { comment({ author = vim.NIL }), "author" },
                { comment({ author = 5 }), "author" },
                { comment({ time = false }), "time" },
                { comment({ ready_to_resolve = "yes" }), "ready_to_resolve" },
                { marker({ forge = "gitlab" }), "forge" },
                { comment({ forge_id = true }), "forge_id" },
            }
            for _, case in ipairs(cases) do
                local t, err = Format.parse(case[1])
                H.eq(t, nil, case[1])
                H.has(err, case[2])
            end
            H.ok(Format.parse(marker({ first = 2, last = 2, outdated = "lines removed", title = "t" })))
        end,
    },
    {
        "a commit base without a path is refused, saying what a base must be",
        function()
            local text = Format.serialise(thread({ base = { commit = "abc" } }))
            H.eq(
                { Format.parse(text) },
                { nil, "thread marker: base must be an object with a string snapshot, or a string commit and path" }
            )
        end,
    },
    {
        'a thread file of kind "gl" reads as a review thread and is written back as "review"',
        function()
            local text = Format.serialise(thread({ kind = "review" })):gsub('"kind":"review"', '"kind":"gl"', 1)
            H.has(text, '"kind":"gl"')
            local t = assert(Format.parse(text))
            H.eq(t.kind, "review")
            local out = Format.serialise(t)
            H.has(out, '"kind":"review"')
            H.ok(not out:find('"gl"', 1, true), out)
        end,
    },
    {
        "a kind other than ai or review is refused, saying which kinds there are",
        function()
            local text = Format.serialise(thread()):gsub('"kind":"ai"', '"kind":"mr"', 1)
            H.eq({ Format.parse(text) }, { nil, 'thread marker: kind must be "ai" or "review"' })
        end,
    },
    {
        "a time with a zone or fractions reads as UTC seconds",
        function()
            H.eq(Format.time("2026-12-02T16:47:00.123Z"), "2026-12-02T16:47:00Z")
            H.eq(Format.time("2026-12-02T18:47:00.000+02:00"), "2026-12-02T16:47:00Z")
            H.eq(Format.time("2026-12-31T23:30:00-01:00"), "2027-01-01T00:30:00Z")
            H.eq(Format.time("2026-12-02T16:47:00Z"), "2026-12-02T16:47:00Z")
            H.eq(Format.time("2024-03-01T00:30:00+01:00"), "2024-02-29T23:30:00Z", "a leap day")
            H.eq(Format.time("yesterday"), nil)
            H.eq(Format.time("2026-12-02T16:47:00"), nil, "no zone")
            H.eq(Format.time("2026-02-30T16:47:00Z"), nil, "no such day")
            H.eq(Format.time("2026-12-02T24:00:00Z"), nil, "no such hour")
            H.ok(Format.now():match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
            H.eq(Format.seconds("1970-01-02T00:01:00Z"), 86460)
            H.eq(Format.seconds("2026-12-02T18:47:00.5+02:00") - Format.seconds("2026-12-02T16:46:00Z"), 60)
            H.eq(Format.seconds("2026-02-30T16:47:00Z"), nil)
        end,
    },
    {
        "a comment holds its author, time and lines; its time normalised, now when not given",
        function()
            H.eq(
                Format.comment("Rev", { "hi" }, "2026-12-02T18:47:00.000+02:00"),
                { author = "Rev", time = "2026-12-02T16:47:00Z", lines = { "hi" } }
            )
            local c = Format.comment("You", { "x" })
            local keys = vim.tbl_keys(c)
            table.sort(keys)
            H.eq(keys, { "author", "lines", "time" })
            H.ok(c.time:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
            H.ok(not pcall(Format.comment, "You", { "x" }, "yesterday"))
        end,
    },
    {
        "a new thread takes the defaults of a file, and refuses fields the marker would",
        function()
            local t = Format.new({
                id = "x",
                kind = "ai",
                path = "a.lua",
                side = "new",
                first = 1,
                last = 1,
                base = { commit = "c", path = "a.lua" },
            })
            H.eq({ t.resolved, t.outdated, t.comments, t.rt }, { false, false, {}, nil })
            H.ok(not pcall(Format.new, { id = "x", kind = "ai" }))
            local given = Format.new(thread({ resolved = true, title = "t" }))
            H.eq({ given.resolved, given.title, #given.comments }, { true, "t", 2 })
        end,
    },
    {
        "a thread's forge and a comment's forge id round-trip, written after severity and ready_to_resolve",
        function()
            local t = thread({
                severity = "minor",
                forge = {
                    name = "fake",
                    host = "h",
                    repo = "g/p",
                    number = 7,
                    thread_id = "d",
                    position = { new_line = 3 },
                },
            })
            t.comments[2].forge_id = 42
            t.comments[2].ready_to_resolve = true
            local text = Format.serialise(t, { "local x = 1" })
            H.has(text, '"severity":"minor","forge":{')
            H.has(text, '"ready_to_resolve":true,"forge_id":42}')
            H.eq(Format.parse(text), t)
        end,
    },
    {
        "a thread with posting and changed_by_claude round-trips",
        function()
            local t = thread({
                kind = "review",
                forge = { name = "fake", host = "h", repo = "g/p", number = 7, thread_id = "d", position = {} },
                posting = { lines = { "ok", "" }, at = "2026-12-08T10:00:00Z", paths = { "b.lua", "a.lua" } },
                changed_by_claude = true,
            })
            local text = Format.serialise(t, { "local x = 1" })
            H.has(
                text,
                '"thread_id":"d"},"posting":{"at":"2026-12-08T10:00:00Z","lines":["ok",""],"paths":["b.lua","a.lua"]},'
                    .. '"changed_by_claude":true} -->'
            )
            H.eq(Format.parse(text), t)
            local general = thread({ posting = { lines = { "hi" }, at = "2026-12-08T10:00:00Z", general = true } })
            H.eq(Format.parse(Format.serialise(general)), general)
        end,
    },
    {
        "posting must hold lines and at",
        function()
            local function marker(json)
                return '<!-- thread {"id":"a","kind":"review","path":"p","side":"new","first":1,"last":1,'
                    .. '"base":{"snapshot":"s"},'
                    .. json
                    .. "} -->\n"
            end
            local cases = {
                '"posting":{"at":"x"}',
                '"posting":{"lines":["a"]}',
                '"posting":{"lines":"a","at":"x"}',
                '"posting":{"lines":[1],"at":"x"}',
                '"posting":{"lines":["a"],"at":5}',
                '"posting":{"lines":["a"],"at":"x","paths":"a.lua"}',
                '"posting":{"lines":["a"],"at":"x","paths":[2]}',
                '"posting":{"lines":[],"at":"x"}',
                '"posting":{"lines":["a"],"at":"x","general":false}',
                '"posting":{"lines":["a"],"at":"x","general":"yes"}',
                '"posting":{"lines":["a"],"at":"x","number":"7"}',
                '"posting":{"lines":["a"],"at":"x","number":7.5}',
                '"posting":"yes"',
            }
            for _, json in ipairs(cases) do
                local t, err = Format.parse(marker(json))
                H.eq(t, nil, json)
                H.ok(vim.startswith(err, "thread marker: posting must be "), err)
            end
            local t, err = Format.parse(marker('"changed_by_claude":false'))
            H.eq(t, nil)
            H.ok(vim.startswith(err, "thread marker: changed_by_claude must be "), err)
            H.ok(Format.parse(marker('"posting":{"lines":["a"],"at":"x","paths":["a.lua","b.lua"]}')))
            H.eq(Format.parse(marker('"posting":{"lines":["a"],"at":"x","number":7}')).posting.number, 7)
            H.ok(Format.parse(marker('"posting":{"lines":[""],"at":"x","general":true}')))
            H.eq(Format.parse(marker('"posting":null,"changed_by_claude":null')).posting, nil)
        end,
    },
    {
        "a pending comment and a reply editing one round-trip, written after forge_id and after posting",
        function()
            local t = thread({
                kind = "review",
                forge = { name = "fake", host = "h", repo = "g/p", number = 7, thread_id = "d" },
                posting = { lines = { "ok" }, at = "2026-12-08T10:00:00Z", pending = true, comment_id = 9 },
                editing = { comment_id = 9 },
                changed_by_claude = true,
            })
            t.comments[2].forge_id = 9
            t.comments[2].pending = true
            local text = Format.serialise(t, { "local x = 1" })
            H.has(text, '"forge_id":9,"pending":true}')
            H.has(text, '"posting":{"at":"2026-12-08T10:00:00Z","comment_id":9,"lines":["ok"],"pending":true},')
            H.has(text, '"editing":{"comment_id":9},"changed_by_claude":true} -->')
            H.eq(Format.parse(text), t)
            local by_name = thread({ editing = { comment_id = "n1" } })
            by_name.comments[1].pending = true
            H.eq(Format.parse(Format.serialise(by_name)), by_name)
        end,
    },
    {
        "a file without pending comments or editing reads as before, and pending false is not written",
        function()
            local t = assert(Format.parse(Format.serialise(thread())))
            H.eq({ t.editing, t.comments[1].pending, t.comments[2].pending }, { nil, nil, nil })
            local unmarked = thread()
            unmarked.comments[1].pending = false
            local text = Format.serialise(unmarked)
            H.ok(not text:find("pending", 1, true), text)
            unmarked.comments[1].pending = nil
            H.eq(Format.parse(text), unmarked)
        end,
    },
    {
        "a pending that is not true and an editing without a comment id are refused",
        function()
            local function marker(json)
                return '<!-- thread {"id":"a","kind":"review","path":"p","side":"new","first":1,"last":1,'
                    .. '"base":{"snapshot":"s"},'
                    .. json
                    .. "} -->\n"
            end
            local function comment(json)
                return marker('"x":1') .. '\n<!-- comment {"author":"You","time":"t",' .. json .. "} -->\nhi\n"
            end
            for _, json in ipairs({ '"pending":false', '"pending":"yes"', '"pending":1' }) do
                local t, err = Format.parse(comment(json))
                H.eq(t, nil, json)
                H.ok(vim.startswith(err, "line 3: comment marker: pending must be "), err)
            end
            for _, json in ipairs({ '"editing":{}', '"editing":"9"', '"editing":{"comment_id":true}' }) do
                local t, err = Format.parse(marker(json))
                H.eq(t, nil, json)
                H.ok(vim.startswith(err, "thread marker: editing must be "), err)
            end
            for _, json in ipairs({
                '"posting":{"lines":["a"],"at":"x","pending":false}',
                '"posting":{"lines":["a"],"at":"x","comment_id":true}',
            }) do
                local t, err = Format.parse(marker(json))
                H.eq(t, nil, json)
                H.ok(vim.startswith(err, "thread marker: posting must be "), err)
            end
            H.eq(Format.parse(marker('"editing":null')).editing, nil)
            H.eq(Format.parse(marker('"editing":{"comment_id":"n1"}')).editing, { comment_id = "n1" })
            H.ok(Format.parse(comment('"pending":true')))
            H.ok(Format.parse(comment('"pending":null')))
            local fields = { id = "x", kind = "review", path = "a", side = "new", first = 1, last = 1 }
            fields.base, fields.editing = { snapshot = "s" }, {}
            H.ok(not pcall(Format.new, fields))
        end,
    },
    {
        "a thread has a pending comment when any of its comments is pending",
        function()
            local t = thread()
            H.eq(Format.has_pending(t), false)
            t.comments[2].pending = true
            H.eq(Format.has_pending(t), true)
            H.eq(Format.has_pending(thread({ comments = {} })), false)
        end,
    },
    {
        "changed_by_claude false is not written",
        function()
            local t = thread({ changed_by_claude = false })
            local text = Format.serialise(t)
            H.ok(not text:find("changed_by_claude", 1, true), text)
            t.changed_by_claude = nil
            H.eq(Format.parse(text), t)
        end,
    },
    {
        "a null forge or forge id reads as absent",
        function()
            local text = '<!-- thread {"id":"a","kind":"ai","path":"p","side":"new","first":1,"last":1,'
                .. '"base":{"snapshot":"s"},"forge":null} -->\n'
                .. '\n<!-- comment {"author":"Claude","time":"t","forge_id":null} -->\nhi\n'
            local t = assert(Format.parse(text))
            H.eq({ t.forge, t.comments[1].forge_id }, { nil, nil })
            H.ok(not Format.serialise(t):find("forge", 1, true))
        end,
    },
    {
        "a fetched review thread is a thread with a forge ref whose thread_id is a string",
        function()
            H.eq(Format.is_fetched(thread({ forge = { name = "fake", thread_id = "d1" } })), true)
            H.eq(Format.is_fetched(thread({ forge = { name = "fake", thread_id = 7 } })), false)
            H.eq(Format.is_fetched(thread({ forge = { name = "fake" } })), false)
            H.eq(Format.is_fetched(thread({ forge = "d1" })), false)
            H.eq(Format.is_fetched(thread()), false)
        end,
    },
    {
        "a reply is one with text that is not blank",
        function()
            H.eq(Format.has_reply(thread({ reply = { "", "x" } })), true)
            H.eq(Format.has_reply(thread({ reply = { "", " \t" } })), false)
            H.eq(Format.has_reply(thread({ reply = {} })), false)
            local none = thread()
            none.reply = nil
            H.eq(Format.has_reply(none), false)
        end,
    },
    {
        "a thread id is letters, digits and dashes only",
        function()
            H.eq(Format.is_id("20261202T164700Z-3fa2"), true)
            for _, bad in ipairs({ "", "../x", "a/b", "a b", "a.md", 7 }) do
                H.eq(Format.is_id(bad), false, tostring(bad))
            end
            H.eq(Format.POSITION, { "path", "side", "first", "last", "base" })
        end,
    },
    {
        "span and line_list name lines in words",
        function()
            H.eq({ Format.span(6, 6), Format.span(3, 4) }, { "line 6", "lines 3-4" })
            H.eq(Format.line_list({ 6 }), "line 6")
            H.eq(Format.line_list({ 3, 4, 7 }), "lines 3-4, 7")
            H.eq(Format.line_list({ 2, 5, 6, 7 }), "lines 2, 5-7")
        end,
    },
    {
        "a post's state: running here, else general or unknown from its mark, none without a mark",
        function()
            local t = thread({ kind = "review", rt = { dir = "x" } })
            H.eq(Format.post_state(t), nil)
            t.rt.post_running = true
            H.eq(Format.post_state(t), nil, "a post running with no mark has no state")
            t.posting = { lines = { "hello" }, at = "2026-12-08T10:00:00Z", general = true }
            H.eq(Format.post_state(t), "running")
            t.rt.post_running = nil
            H.eq(Format.post_state(t), "general")
            t.posting.general = nil
            H.eq(Format.post_state(t), "unknown")
        end,
    },
}
