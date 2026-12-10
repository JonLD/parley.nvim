local Fake = require("tests.forge_fake")
local H = require("tests.harness")
local Render = require("parley.view.render")
require("parley.view.highlights").setup()

-- A fetched review thread's ref on the made-up forge.
local FAKE_REF = { name = "fake", host = "forge.example", repo = "group/repo", number = 7, thread_id = "d1" }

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
            H.eq(Render.title(thread({ kind = "review" }), 1, 1), "review thread")
            H.eq(Render.title(thread({ kind = "review", comments = {} }), 1, 1), "review draft, not posted")
        end,
    },
    {
        "a review thread's header takes the provider's label and words",
        function()
            Fake.install()
            local ok, err = pcall(function()
                local fetched = thread({ kind = "review", forge = FAKE_REF })
                local draft = thread({ kind = "review", comments = {}, forge = { name = "fake" } })
                H.ok(vim.startswith(text(Render.header(fetched, 40, false, 7, 7)), "╭─ FK change thread "))
                H.ok(vim.startswith(text(Render.header(draft, 40, false, 7, 7)), "╭─ FK change draft, not posted "))
                H.ok(vim.startswith(text(Render.summary(fetched, 60, 7, 7)), "▸ FK change thread · 1 comment"))
                H.eq(Render.label(draft), "FK")
                H.eq(Render.label(thread()), "AI")
            end)
            Fake.uninstall()
            assert(ok, err)
        end,
    },
    {
        "a review thread naming no known forge takes the neutral words",
        function()
            local unstamped = thread({ kind = "review", comments = {} })
            local unknown = thread({ kind = "review", comments = {}, forge = { name = "nope" } })
            for _, draft in ipairs({ unstamped, unknown }) do
                local header = text(Render.header(draft, 40, false, 7, 7))
                H.ok(vim.startswith(header, "╭─ RV review draft, not posted "), header)
            end
            H.eq(Render.label(unknown), "RV")
        end,
    },
    {
        "the title shows with Claude, unread and changed by Claude",
        function()
            local marked = thread({ changed_by_claude = true, rt = { with_agent = true, unread = true } })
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
        "the title says pending, after the post's state, while a comment is pending",
        function()
            local pending = { author = "You", time = "t", lines = { "soon" }, forge_id = 9, pending = true }
            local held = thread({ kind = "review", comments = { pending } })
            H.eq(Render.title(held, 7, 7), "review thread · pending")
            held.posting = { lines = { "more" }, at = "2026-12-08T10:00:00Z" }
            H.eq(Render.title(held, 7, 7), "review thread · may have been posted · pending")
            held.rt.post_running = true
            H.eq(Render.title(held, 7, 7), "review thread · posting · pending")
            H.eq(Render.title(thread({ kind = "review" }), 7, 7), "review thread")
        end,
    },
    {
        "a general comment of unknown outcome points to submit's list when pending, else to its page",
        function()
            local draft = thread({ kind = "review", comments = {} })
            draft.posting = { lines = { "off" }, at = "2026-12-08T10:00:00Z", general = true }
            H.eq(
                Render.title(draft, 7, 7),
                "review draft, not posted · may have been posted as a general comment: check its page"
            )
            draft.posting.pending = true
            H.eq(
                Render.title(draft, 7, 7),
                "review draft, not posted · may have been added as a pending general comment: :Parley submit lists it "
                    .. "if it was"
            )
        end,
    },
    {
        "the title says editing, after the post's state, while the reply is an edit of a pending comment",
        function()
            local pending = { author = "You", time = "t", lines = { "soon" }, forge_id = 9, pending = true }
            local edit = thread({ kind = "review", comments = { pending }, editing = { comment_id = 10 } })
            H.eq(Render.title(edit, 7, 7), "review thread · editing · pending")
            edit.posting = { lines = { "more" }, at = "2026-12-08T10:00:00Z" }
            H.eq(Render.title(edit, 7, 7), "review thread · may have been posted · editing · pending")
            -- An edit whose reply was emptied still says so.
            H.eq(
                Render.title(thread({ kind = "review", editing = { comment_id = 9 } }), 7, 7),
                "review thread · editing"
            )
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
            -- A message's first line with text in it, not a blank one above it.
            H.has(
                text(Render.summary(thread({ reply = { "", "  ", "one more" } }), 70, 7, 7)),
                "· 2 comments · You (draft): one more"
            )
            local blank_first = { { author = "Claude", time = "t", lines = { "", "no early exit" } } }
            H.has(text(Render.summary(thread({ comments = blank_first }), 70, 7, 7)), "· Claude: no early exit")
            local cut = text(Render.summary(thread(), 30, 7, 7))
            H.eq(vim.fn.strdisplaywidth(cut), 30)
            H.ok(vim.endswith(cut, "…"))
        end,
    },
    {
        "another person's name never has a colour markdown gives text inside a comment",
        function()
            local api = vim.api
            local function other_colours()
                api.nvim_exec_autocmds("ColorScheme", {})
                local fgs = {}
                for i = 1, 4 do
                    fgs[i] = api.nvim_get_hl(0, { name = "ParleyLabelOther" .. i, link = false }).fg
                end
                return fgs
            end
            local sources = { "String", "Statement", "Number", "Special", "Identifier", "DiagnosticHint", "Constant" }
            for i, source in ipairs(sources) do
                api.nvim_set_hl(0, source, { fg = i })
            end
            api.nvim_set_hl(0, "Type", { fg = 8 })

            -- A colourscheme that names only the general group colours inline code through it.
            api.nvim_set_hl(0, "@markup.raw", { fg = 1 })
            api.nvim_set_hl(0, "@markup.strong", { fg = 2, bold = true })
            api.nvim_set_hl(0, "@markup.italic", { italic = true })
            api.nvim_set_hl(0, "@markup.link.label", { fg = 3 })
            api.nvim_set_hl(0, "@markup.link.url", { fg = 4 })
            api.nvim_set_hl(0, "@markup.quote", { fg = 5 })
            api.nvim_set_hl(0, "@markup.strikethrough", { fg = 6 })
            H.eq(other_colours(), { 7, 8, 7, 8 })

            -- The group of inline code itself decides once it has a colour.
            api.nvim_set_hl(0, "@markup.raw.markdown_inline", { fg = 7 })
            H.eq(other_colours(), { 1, 8, 1, 8 })
        end,
    },
    {
        "another person's name may share the colour of plain text, which markdown also gives much of a comment",
        function()
            local api = vim.api
            local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
            api.nvim_set_hl(0, "Normal", { fg = 0x333333, bg = 0x000000 })
            api.nvim_set_hl(0, "String", { fg = 0x333333 })
            api.nvim_set_hl(0, "@markup.italic.markdown_inline", { fg = 0x333333, italic = true })
            api.nvim_exec_autocmds("ColorScheme", {})
            H.eq(api.nvim_get_hl(0, { name = "ParleyLabelOther1", link = false }).fg, 0x333333)
            api.nvim_set_hl(0, "Normal", normal)
        end,
    },
}
