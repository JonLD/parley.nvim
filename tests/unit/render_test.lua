local H = require("tests.harness")
local render = require("parley.view.render")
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
            H.eq(render.title(thread(), 7, 7), "you and Claude")
            H.eq(render.title(thread(), 5, 7), "you and Claude · lines 5-7")
            H.eq(
                render.title(thread({ resolved = true, outdated = "lines removed" }), 5, 7),
                "you and Claude · lines 5-7 · resolved · lines removed"
            )
            H.eq(render.title(thread({ title = "Empty list", severity = "issue" }), 1, 1), "[issue] Empty list")
            H.eq(render.title(thread({ kind = "gl" }), 1, 1), "MR discussion")
            H.eq(render.title(thread({ kind = "gl", comments = {} }), 1, 1), "MR draft, not posted")
        end,
    },
    {
        "header, joined header and footer fill the width",
        function()
            H.eq(text(render.header(thread(), 30, false, 7, 7)), "╭─ AI you and Claude " .. ("─"):rep(9))
            H.ok(vim.startswith(text(render.header(thread(), 30, true, 7, 7)), "├─ AI "))
            H.eq(text(render.footer(thread(), 5)), "╰────")
        end,
    },
    {
        "summary counts the reply and cuts to the width",
        function()
            H.eq(
                text(render.summary(thread(), 60, 7, 7)),
                "▸ AI you and Claude · 1 comment · Claude: no early exit" .. (" "):rep(5)
            )
            H.has(
                text(render.summary(thread({ reply = { "one more" } }), 70, 7, 7)),
                "· 2 comments · You (draft): one more"
            )
            local cut = text(render.summary(thread(), 30, 7, 7))
            H.eq(vim.fn.strdisplaywidth(cut), 30)
            H.ok(vim.endswith(cut, "…"))
        end,
    },
}
