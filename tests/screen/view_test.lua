local H = require("tests.harness")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end
local TWO = { { "Claude", "first" }, { "You", "second" } }
local function open(specs, opts)
    local p = H.project({ ["a.lua"] = numbered(40) })
    for _, spec in ipairs(specs) do
        H.seed(p, vim.tbl_extend("force", { path = "a.lua" }, spec))
    end
    local child = H.child(opts)
    child:parley(p)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:lua([[
        require("parley.view").setup()
        require("parley.threads").attach(0)
        require("parley.view").refresh(true)
    ]])
    child:settle()
    return child, p
end

return {
    {
        "a thread about lines 5-7 sits under line 7",
        function()
            local child = open({ { first = 5, last = 7, comments = TWO } })
            local s = child:screen()
            H.ok(vim.startswith(s[5], "┌ line 5"))
            H.ok(vim.startswith(s[6], "│ line 6"))
            H.ok(vim.startswith(s[7], "AIline 7"))
            H.has(s[8], "  ╭─ AI you and Claude · lines 5-7 ─")
            H.has(s[9], "  │ Claude  first")
            H.has(s[10], "  │ You  second")
            H.has(s[11], "  ╰──")
            H.has(s[12], "  line 8")
            H.eq(vim.fn.strdisplaywidth(s[8]), 80)
        end,
    },
    {
        "the code buffer's text is untouched",
        function()
            local child, p = open({ { first = 5, comments = TWO } })
            H.eq(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), numbered(40))
            child:cmd("write")
            H.eq(H.read(p.root .. "/a.lua"), numbered(40))
        end,
    },
    {
        "a resolved thread is one summary line",
        function()
            local child = open({ { first = 7, comments = TWO, resolved = true } })
            local s = child:screen()
            H.has(s[8], "▸ AI you and Claude · resolved · 2 comments · You: second")
            H.has(s[9], "line 8")
        end,
    },
    {
        "two threads on one line share a box",
        function()
            local child = open({
                { first = 7, comments = TWO },
                { first = 7, kind = "gl", comments = {}, reply = { "Could this return early?" } },
            })
            local s = child:screen()
            H.has(s[8], "╭─ AI you and Claude ─")
            H.has(s[11], "├─ GL MR draft, not posted ─")
            H.has(s[12], "│ You (draft)  Could this return early?")
            H.has(s[13], "╰──")
            H.has(s[14], "line 8")
        end,
    },
    {
        "a long comment wraps and the box grows with it",
        function()
            local long = ("word "):rep(30):sub(1, -2)
            local child = open({ { first = 7, comments = { { "Claude", long } } } })
            local s = child:screen()
            local footer = child:row("╰──")
            H.ok(footer > 10, "the comment should take more than one row")
            H.has(s[footer + 1], "line 8")
        end,
    },
    {
        "one buffer in two windows of different widths",
        function()
            local long = ("word "):rep(14):sub(1, -2)
            local child = open({ { first = 3, comments = { { "Claude", long } } } })
            child:cmd("vsplit | vertical resize 30")
            child:settle()
            local rows = child:lua([[
                local L = require("parley.view.layout")
                local out = {}
                for _, v in pairs(L.views) do
                    for _, p in pairs(v.pos) do out[#out + 1] = p.rows end
                end
                table.sort(out)
                return out
            ]])
            H.eq(#rows, 2)
            H.ok(rows[1] < rows[2], "the narrow window needs more rows")
        end,
    },
    {
        "a thread added to the model appears without being asked",
        function()
            local child = open({})
            child:lua([[require("parley.threads").create(0, "ai", 4, 4)]])
            child:settle()
            H.has(child:screen()[5], "╭─ AI you and Claude ─")
        end,
    },
}
