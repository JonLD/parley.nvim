local H = require("tests.harness")
local format = require("parley.format")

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
            H.eq(format.parse(format.serialise(t, { "local x = 1" })), t)
        end,
    },
    {
        "first line is the thread marker and the quote is fenced",
        function()
            local text = format.serialise(thread(), { "local x = 1" })
            H.ok(vim.startswith(text, "<!-- thread {"))
            H.has(text, "\n```\nlocal x = 1\n```\n")
            H.ok(vim.endswith(text, "thing\n") and not vim.endswith(text, "\n\n"))
        end,
    },
    {
        "no reply and empty reply are different",
        function()
            H.eq(format.parse(format.serialise(thread({ reply = false }))).reply, nil)
            H.eq(format.parse(format.serialise(thread({ reply = { "" } }))).reply, { "" })
        end,
    },
    {
        "text that looks like a marker survives",
        function()
            local lines = { '<!-- comment {"author":"x"} -->', "<!-- reply -->", "\\<!-- thread {} -->" }
            local t = thread({ reply = lines })
            t.comments[1].lines = lines
            H.eq(format.parse(format.serialise(t, lines)), t)
        end,
    },
    {
        "unknown keys are kept",
        function()
            local t = thread({ gitlab = { discussion = "d1" } })
            t.comments[1].note_id = 42
            H.eq(format.parse(format.serialise(t)), t)
        end,
    },
    {
        "CRLF input reads the same as LF",
        function()
            local text = format.serialise(thread(), { "q" })
            H.eq(format.parse((text:gsub("\n", "\r\n"))), thread())
        end,
    },
    {
        "defaults for a hand-written minimal file",
        function()
            local t =
                format.parse('<!-- thread {"id":"a","kind":"ai","path":"p","side":"new","first":1,"last":1} -->\n')
            H.eq({ t.resolved, t.outdated, t.comments, t.reply }, { false, false, {}, nil })
        end,
    },
    {
        "bad files give an error and no thread",
        function()
            for _, text in ipairs({ "", "hello\n", "<!-- thread {not json} -->\n", '<!-- thread {"id":"a"} -->\n' }) do
                local t, err = format.parse(text)
                H.eq(t, nil)
                H.ok(type(err) == "string" and err ~= "")
            end
        end,
    },
}
