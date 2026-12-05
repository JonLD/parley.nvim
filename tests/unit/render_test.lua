local H = require("tests.harness")
local Render = require("parley.view.render")
require("parley.view.highlights").setup()

local function text(chunks)
    local out = {}
    for _, c in ipairs(chunks) do
        out[#out + 1] = c[1]
    end
    return table.concat(out)
end
local function thread(extra)
    return vim.tbl_extend("force", {
        id = "x",
        kind = "ai",
        resolved = false,
        outdated = false,
        rt = {},
        comments = { { author = "Claude", time = "t", lines = { "no early exit", "more" } } },
    }, extra or {})
end

return {
    {
        "titles",
        function()
            H.eq(Render.title(thread(), 7, 7), "you and Claude")
            H.eq(Render.title(thread(), 5, 7), "you and Claude · lines 5-7")
            H.eq(
                Render.title(thread({ resolved = true, outdated = "lines removed" }), 5, 7),
                "you and Claude · lines 5-7 · resolved · lines removed"
            )
            H.eq(Render.title(thread({ title = "Empty list", severity = "issue" }), 1, 1), "[issue] Empty list")
            H.eq(Render.title(thread({ kind = "review" }), 1, 1), "MR discussion")
            H.eq(Render.title(thread({ kind = "review", comments = {} }), 1, 1), "MR draft, not posted")
        end,
    },
    {
        "the title shows with Claude, unread and changed by Claude",
        function()
            local marked = thread({ rt = { with_agent = true, unread = true, changed = true } })
            H.eq(Render.title(marked, 7, 7), "you and Claude · with Claude · unread · changed by Claude")
            H.eq(
                Render.title(thread({ outdated = "lines removed", rt = { unread = true } }), 7, 7),
                "you and Claude · lines removed · unread"
            )
        end,
    },
    {
        "the title says ready to resolve while Claude's last comment carries the mark",
        function()
            local done = { author = "Claude", time = "t", lines = { "fixed" }, ready_to_resolve = true }
            local ready = thread({ comments = { done }, rt = { unread = true } })
            H.eq(Render.title(ready, 7, 7), "you and Claude · ready to resolve · unread")
            local answered = { author = "You", time = "t", lines = { "not quite" } }
            H.eq(Render.title(thread({ comments = { done, answered } }), 7, 7), "you and Claude")
        end,
    },
    {
        "header, joined header and footer fill the width and close the box on the right",
        function()
            H.eq(text(Render.header(thread(), 30, false, 7, 7)), "╭─ AI you and Claude " .. ("─"):rep(8) .. "╮")
            local joined = text(Render.header(thread(), 30, true, 7, 7))
            H.ok(vim.startswith(joined, "├─ AI ") and vim.endswith(joined, "─┤"), joined)
            H.eq(text(Render.footer(thread(), 5)), "╰───╯")
        end,
    },
    {
        "a title too long for the header is cut, so the corner stays",
        function()
            local header = text(Render.header(thread({ title = ("long "):rep(10) }), 30, false, 7, 7))
            H.eq(vim.fn.strdisplaywidth(header), 30)
            H.ok(vim.endswith(header, "… ─╮"), header)
        end,
    },
    {
        "summary counts the reply and cuts to the width",
        function()
            H.eq(
                text(Render.summary(thread(), 60, 7, 7)),
                "▸ AI you and Claude · 1 comment · Claude: no early exit" .. (" "):rep(5)
            )
            H.has(
                text(Render.summary(thread({ reply = { "one more" } }), 70, 7, 7)),
                "· 2 comments · You (draft): one more"
            )
            local cut = text(Render.summary(thread(), 30, 7, 7))
            H.eq(vim.fn.strdisplaywidth(cut), 30)
            H.ok(vim.endswith(cut, "…"))
        end,
    },
}
