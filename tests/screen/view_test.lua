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
        "without nvim__ns_set threads still draw, and that is reported once",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = H.child()
            child:lua([[
                _G.notes = {}
                vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
                vim.api.nvim__ns_set = nil
            ]])
            child:lua([[require("parley").setup({ dir = ... })]], p.base)
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:settle()
            child:cmd("split")
            child:settle()
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
            local notes = child:lua([[return _G.notes]])
            H.eq(#notes, 1)
            H.has(notes[1][1], "nvim__ns_set")
            H.eq(notes[1][2], vim.log.levels.ERROR)
        end,
    },
    {
        "a refresh that fails reports each distinct error once",
        function()
            local child = open({ { first = 5, comments = TWO } })
            local count = child:lua([[
                _G.notes = {}
                vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
                local Layout = require("parley.view.layout")
                local View = require("parley.view")
                Layout.update = function() error("boom") end
                View.refresh(true)
                View.refresh(true)
                vim.cmd("doautocmd VimResized")
                vim.wait(50)
                local first = #_G.notes
                Layout.update = function() error("bang") end
                View.refresh(true)
                View.refresh(true)
                vim.wait(50)
                return { first, #_G.notes }
            ]])
            H.eq(count, { 1, 2 })
        end,
    },
    {
        "a thread about lines 5-7 sits under line 7",
        function()
            local child = open({ { first = 5, last = 7, comments = TWO } })
            local s = child:screen()
            -- The gutter mark comes first; line numbers may stand between it and the text.
            H.ok(s[5]:match("^┌[%s%d]*line 5$"), s[5])
            H.ok(s[6]:match("^│[%s%d]*line 6$"), s[6])
            H.ok(s[7]:match("^AI[%s%d]*line 7$"), s[7])
            H.has(s[8], "  ╭─ AI you and Claude · lines 5-7 ─")
            H.has(s[9], "  │ Claude  first")
            H.has(s[10], "  │ You  second")
            H.has(s[11], "  ╰──")
            H.has(s[12], "  line 8")
            H.eq(vim.fn.strdisplaywidth(s[8]), 80)
        end,
    },
    {
        "a box is closed on its right, on every row",
        function()
            local long = ("word "):rep(30):sub(1, -2)
            local child = open({ { first = 7, comments = { { "Claude", long } } } })
            child:cmd("setlocal textwidth=40")
            child:settle()
            local s = child:screen()
            local header, footer = child:row("╭─ AI"), child:row("╰──")
            H.ok(vim.endswith(s[header], "─╮"), s[header])
            H.ok(vim.endswith(s[footer], "─╯"), s[footer])
            local width = vim.fn.strdisplaywidth(s[header])
            for r = header + 1, footer - 1 do
                H.ok(vim.endswith(s[r], "│"), s[r])
                H.eq(vim.fn.strdisplaywidth(s[r]), width)
            end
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
        "undoing a line added above a thread on the last line moves it back without an error",
        function()
            local child = open({ { first = 40, comments = TWO } })
            child:keys("40GO<Esc>")
            child:settle()
            child:keys("u")
            child:settle()
            local messages = child:lua([[return vim.fn.execute("messages")]])
            H.ok(not messages:find("parley:"), messages)
            H.eq(child:lua([[return select(2, require("parley.threads").by_line(0))]]), { 40 })
            child:keys("zt")
            child:settle()
            H.ok(child:row("Claude  first"), table.concat(child:screen(), "\n"))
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
                { first = 7, kind = "review", comments = {}, reply = { "Could this return early?" } },
            })
            local s = child:screen()
            H.has(s[8], "╭─ AI you and Claude ─")
            H.has(s[11], "├─ RV review draft, not posted ─")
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
        "a box's right side has its kind's line colour, and follows a user's change to it",
        function()
            local child = open({ { first = 7, comments = TWO } })
            local function attrs()
                local s = child:screen()
                local header, body = child:row("╭─ AI"), child:row("│ Claude  first")
                local col = vim.fn.strdisplaywidth(s[header])
                return child:lua(
                    [[
                        local header, body, col = ...
                        return { vim.fn.screenattr(header, col - 1), vim.fn.screenattr(body, col) }
                    ]],
                    header,
                    body,
                    col
                )
            end
            local before = attrs()
            H.eq(before[2], before[1])
            child:cmd("highlight ParleyAiLine guifg=#ff0000 guibg=#000000")
            child:settle()
            local after = attrs()
            H.eq(after[2], after[1])
            H.ok(after[1] ~= before[1], "the override did not change the colour")
        end,
    },
    {
        "a box is no wider than the code buffer's 'textwidth', and follows it when it changes",
        function()
            local long = ("word "):rep(30):sub(1, -2)
            local child = open({ { first = 7, comments = { { "Claude", long } } } })
            local textoff = child:lua([[return vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].textoff]])
            local function widths()
                local s = child:screen()
                local header, footer = child:row("╭─ AI"), child:row("╰──")
                local widest = 0
                for r = header, footer do
                    widest = math.max(widest, vim.fn.strdisplaywidth(s[r]))
                end
                return { vim.fn.strdisplaywidth(s[header]), widest }
            end
            H.eq(widths(), { 80, 80 })
            child:cmd("setlocal textwidth=40")
            child:settle()
            H.eq(widths(), { textoff + 40, textoff + 40 })
            child:cmd("setlocal textwidth=0")
            child:settle()
            H.eq(widths(), { 80, 80 })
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
                local CodeWin = require("parley.view.code_win")
                local out = {}
                for _, v in pairs(CodeWin.all()) do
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
        "the floats follow a status column that widens as it is drawn",
        function()
            local child = open({ { first = 5, comments = TWO } })
            child:lua([[
                function _G.parley_stc()
                    return _G.wide and "%l      " or "%l "
                end
                vim.wo.statuscolumn = "%!v:lua.parley_stc()"
            ]])
            child:settle()
            child:lua([[_G.wide = true]])
            child:cmd("redraw!")
            child:settle(200)
            local s = child:screen()
            local header, body = child:row("╭─ AI"), child:row("│ Claude  first")
            H.ok(header and body, "no thread on screen")
            H.eq(vim.fn.strdisplaywidth(s[body]:match("^(.-)│")), vim.fn.strdisplaywidth(s[header]:match("^(.-)╭")))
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
