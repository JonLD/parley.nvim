local Config = require("parley.config")
local H = require("tests.harness")
local ReviewList = require("parley.forge.review_list")

local EVENTS = {
    { event = "comment", label = "Comment" },
    { event = "approve", label = "Approve" },
    { event = "request_changes", label = "Request changes" },
}

---@type parley.ReviewListing
local LISTING = {
    ref = "#7",
    comments = {
        { label = "a.lua line 3: first", lines = { "first", "", "and more" } },
        { label = "general: about the whole", lines = { "", "about the whole", "change" } },
    },
    warnings = {
        {
            label = "warning: the draft on line 6 of a.lua may have been posted; if it went to your pending review, "
                .. "it is in this list",
            lines = { "off", "the diff" },
        },
    },
    unsent = { count = 2, label = "2 unsent drafts are not part of this review (post them first to include them)" },
}

--- A snacks stand-in whose picker keeps the options it was opened with in `opened` and closes as snacks' does,
--- calling `on_close`.
local function fake_snacks()
    local fake = { opened = {}, closed = 0 }
    fake.picker = {
        pick = function(opts)
            local picker = {}
            function picker.close()
                fake.closed = fake.closed + 1
                opts.on_close(picker)
            end
            table.insert(fake.opened, { opts = opts, picker = picker })
        end,
    }
    return fake
end

--- Runs `body` with `snacks` as what requiring snacks gives (nil: it cannot be required), with `opts` set up, every
--- notification kept in the list given to `body`; then puts everything back.
local function with_snacks(snacks, opts, body)
    local notes = {}
    local notify, preload = vim.notify, package.preload.snacks
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
    end
    package.loaded.snacks = snacks
    package.preload.snacks = not snacks and function()
        error("no snacks")
    end or nil
    local ok, err = pcall(function()
        Config.setup(opts)
        body(notes, snacks)
    end)
    vim.notify, package.loaded.snacks, package.preload.snacks = notify, nil, preload
    Config.setup()
    assert(ok, err)
end

--- Opens `LISTING` in `snacks`'s picker offering `events`, and gives the picker's options, the picker, and the list of
--- answers given so far.
local function open(snacks, events)
    local answers = {}
    ReviewList.pick(LISTING, events or EVENTS, function(event)
        table.insert(answers, event == nil and "none" or event)
    end)
    local opened = snacks.opened[#snacks.opened]
    return opened.opts, opened.picker, answers
end

return {
    {
        '"auto" lists in the picker when snacks can be required, else in the question',
        function()
            with_snacks(nil, {}, function(notes)
                H.eq(Config.forge.review_list, "auto")
                H.eq(ReviewList.which(), "question")
                H.eq(notes, {})
            end)
            with_snacks(fake_snacks(), {}, function()
                H.eq(ReviewList.which(), "picker")
            end)
            with_snacks(fake_snacks(), { forge = { review_list = "question" } }, function()
                H.eq(ReviewList.which(), "question")
            end)
            -- A snacks without a picker lists in the question.
            with_snacks({}, {}, function()
                H.eq(ReviewList.has_snacks(), false)
                H.eq(ReviewList.which(), "question")
            end)
        end,
    },
    {
        '"picker" without snacks warns at setup and lists in the question; with snacks it says nothing',
        function()
            with_snacks(nil, { forge = { review_list = "picker" } }, function(notes)
                H.eq(notes, {
                    {
                        'parley: opts.forge.review_list is "picker", but snacks.nvim cannot be loaded: :Parley submit '
                            .. "asks with a question instead",
                        vim.log.levels.WARN,
                    },
                })
                H.eq(Config.issues, {})
                H.eq(Config.forge.review_list, "picker")
                H.eq(ReviewList.which(), "question")
            end)
            with_snacks(fake_snacks(), { forge = { review_list = "picker" } }, function(notes)
                H.eq(notes, {})
                H.eq(ReviewList.which(), "picker")
            end)
        end,
    },
    {
        "the picker holds the notices first, then an item per pending comment with its whole text, and counts them all",
        function()
            local spec = ReviewList.picker(LISTING, EVENTS)
            H.eq(spec.title, "Submit your review of #7 (2 pending, 1 warning, 2 unsent)")
            H.eq(spec.items, {
                {
                    text = LISTING.warnings[1].label,
                    hl = "ParleySubmitWarning",
                    preview = { text = LISTING.warnings[1].label .. "\n\noff\nthe diff", loc = false },
                },
                {
                    text = LISTING.unsent.label,
                    hl = "ParleySubmitUnsent",
                    preview = { text = LISTING.unsent.label, loc = false },
                },
                {
                    text = "a.lua line 3: first",
                    preview = { text = "first\n\nand more", ft = "markdown", loc = false },
                },
                {
                    text = "general: about the whole",
                    preview = { text = "\nabout the whole\nchange", ft = "markdown", loc = false },
                },
            })
            H.eq(spec.keys, {
                { key = "<CR>", event = "comment", label = "Comment" },
                { key = "<C-a>", event = "approve", label = "Approve" },
                { key = "<C-r>", event = "request_changes", label = "Request changes" },
            })
            -- Only the forge's events have a key, and a count of none is not shown.
            local two = ReviewList.picker({ ref = "!3", comments = { LISTING.comments[1] }, warnings = {} }, {
                EVENTS[1],
                EVENTS[2],
            })
            H.eq(two.title, "Submit your review of !3 (1 pending)")
            H.eq(#two.items, 1)
            H.eq(two.keys, {
                { key = "<CR>", event = "comment", label = "Comment" },
                { key = "<C-a>", event = "approve", label = "Approve" },
            })
            -- The notices' groups link to the diagnostic groups by default.
            require("parley.view.highlights").setup()
            local links = { ParleySubmitWarning = "DiagnosticWarn", ParleySubmitUnsent = "DiagnosticInfo" }
            for group, link in pairs(links) do
                H.eq(vim.api.nvim_get_hl(0, { name = group }).link, link, group)
            end
            local warnings = { LISTING.warnings[1], LISTING.warnings[1] }
            local three = ReviewList.picker({ ref = "!3", comments = LISTING.comments, warnings = warnings }, EVENTS)
            H.eq(three.title, "Submit your review of !3 (2 pending, 2 warnings)")
        end,
    },
    {
        "the picker's keys set the forge's events, each answering once; the keys that do not answer are off",
        function()
            with_snacks(fake_snacks(), {}, function(_, snacks)
                local opts, picker, answers = open(snacks)
                H.eq(opts.title, "Submit your review of #7 (2 pending, 1 warning, 2 unsent)")
                H.eq(opts.focus, "list")
                H.eq(opts.preview, "preview")
                H.eq(opts.auto_confirm, false)
                for _, win in ipairs({ "input", "list" }) do
                    local keys = opts.win[win].keys
                    H.eq(keys["<CR>"][1], "parley_comment", win)
                    H.eq(keys["<C-a>"][1], "parley_approve", win)
                    H.eq(keys["<C-r>"][1], "parley_request_changes", win)
                    for _, key in ipairs({ "<Tab>", "<S-Tab>", "<2-LeftMouse>", "<c-s>", "<c-v>", "<c-t>" }) do
                        H.eq(keys[key], false, win .. " " .. key)
                    end
                    H.eq({ keys["<S-CR>"], keys["<c-q>"], keys["/"] }, { false, false, false }, win)
                end
                H.eq({ opts.win.list.keys.i, opts.win.preview.keys.i }, { false, false })
                H.eq(opts.actions.parley_approve.desc, "Approve")
                H.eq(opts.format(opts.items[1]), { { opts.items[1].text, "ParleySubmitWarning" } })
                opts.actions.parley_approve.action(picker)
                -- Closing after the answer changes nothing.
                opts.on_close(picker)
                H.eq(answers, {})
                vim.wait(50)
                H.eq(answers, { "approve" })
                H.eq(snacks.closed, 1)
                -- <CR> is the picker's confirm, which sets Comment.
                opts, picker, answers = open(snacks)
                opts.actions.confirm.action(picker)
                vim.wait(50)
                H.eq(answers, { "comment" })
                -- Without Request changes, <C-r> sets nothing.
                opts = open(snacks, { EVENTS[1], EVENTS[2] })
                H.eq(opts.win.list.keys["<C-r>"], nil)
                H.eq(opts.actions.parley_request_changes, nil)
                -- Without Comment, <CR> sets nothing.
                opts, picker, answers = open(snacks, { EVENTS[2] })
                H.eq(type(opts.actions.confirm), "function")
                opts.actions.confirm(picker)
                vim.wait(50)
                H.eq(answers, {})
            end)
        end,
    },
    {
        "the picker hides its input and shows the keys at the foot of its titled box, else of one with a border",
        function()
            with_snacks(fake_snacks(), {}, function(_, snacks)
                local opts = open(snacks)
                local footer = " <CR> Comment  <C-a> Approve  <C-r> Request changes "
                local titled = {
                    box = "vertical",
                    border = true,
                    title = "{title} {live} {flags}",
                    { win = "input", height = 1, border = "bottom" },
                    { win = "list", border = "none" },
                }
                local preview = { win = "preview", title = "{preview}", border = true }
                local layout =
                    opts.layout.config({ hidden = { "preview" }, layout = { box = "horizontal", titled, preview } })
                H.eq(layout.hidden, { "input" })
                H.eq({ titled.footer, titled.footer_pos, preview.footer }, { footer, "center", nil })
                -- The title on the input, which is hidden: the first other with a bottom border.
                local list = { win = "list", border = "top" }
                local input = { win = "input", border = true, title = "{title}" }
                preview = { win = "preview", border = "rounded" }
                opts.layout.config({ layout = { box = "vertical", border = "none", list, input, preview } })
                H.eq({ list.footer, input.footer, preview.footer }, { nil, nil, footer })
                -- None with a bottom border: the keys are in the picker's help only.
                local bare = { box = "vertical", border = "top", { win = "list", border = "none" } }
                opts.layout.config({ layout = bare })
                H.eq(bare.footer, nil)
            end)
        end,
    },
    {
        "closing the picker without a key answers none, and a key in it resumed after it answered says it has ended",
        function()
            with_snacks(fake_snacks(), {}, function(notes, snacks)
                local opts, picker, answers = open(snacks)
                opts.on_close(picker)
                vim.wait(50)
                H.eq(answers, { "none" })
                H.eq(notes, {})
                -- The resumed picker runs the same actions.
                opts.actions.parley_approve.action(picker)
                vim.wait(50)
                H.eq(answers, { "none" })
                H.eq(notes, { { "parley: this review list has ended: run :Parley submit again", vim.log.levels.WARN } })
                H.eq(snacks.closed, 1)
            end)
        end,
    },
}
