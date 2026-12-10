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
                .. "it is listed above",
            lines = { "off", "the diff" },
        },
    },
    unsent = "1 unsent draft is not part of this review (post it first to include it)",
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
        "the picker holds an item per pending comment, its whole text in the preview, then the warnings and the unsent",
        function()
            local spec = ReviewList.picker(LISTING, EVENTS)
            H.eq(spec.title, "Submit your review of #7 (2 pending)")
            H.eq(spec.items, {
                {
                    text = "a.lua line 3: first",
                    preview = { text = "first\n\nand more", ft = "markdown", loc = false },
                },
                {
                    text = "general: about the whole",
                    preview = { text = "\nabout the whole\nchange", ft = "markdown", loc = false },
                },
                {
                    text = LISTING.warnings[1].label,
                    hl = "DiagnosticWarn",
                    preview = { text = LISTING.warnings[1].label .. "\n\noff\nthe diff", loc = false },
                },
                {
                    text = LISTING.unsent,
                    hl = "DiagnosticInfo",
                    preview = { text = LISTING.unsent, loc = false },
                },
            })
            H.eq(spec.keys, {
                { key = "<CR>", event = "comment", label = "Comment" },
                { key = "<C-a>", event = "approve", label = "Approve" },
                { key = "<C-r>", event = "request_changes", label = "Request changes" },
            })
            -- Only the forge's events have a key.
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
        end,
    },
    {
        "the picker's keys set the forge's events, each answering once, and are shown at its foot",
        function()
            with_snacks(fake_snacks(), {}, function(_, snacks)
                local opts, picker, answers = open(snacks)
                H.eq(opts.title, "Submit your review of #7 (2 pending)")
                H.eq(opts.focus, "list")
                H.eq(opts.preview, "preview")
                for _, win in ipairs({ "input", "list" }) do
                    local keys = opts.win[win].keys
                    H.eq(keys["<CR>"][1], "parley_comment", win)
                    H.eq(keys["<C-a>"][1], "parley_approve", win)
                    H.eq(keys["<C-r>"][1], "parley_request_changes", win)
                    H.eq({ keys["<Tab>"], keys["<S-Tab>"] }, { false, false }, win)
                    H.eq(opts.win[win].footer_keys, { "<CR>", "<C-a>", "<C-r>" }, win)
                end
                H.eq(opts.actions.parley_approve.desc, "Approve")
                H.eq(opts.format(opts.items[3]), { { opts.items[3].text, "DiagnosticWarn" } })
                opts.actions.parley_approve.action(picker)
                -- Closing after the answer, and a second key, change nothing.
                opts.actions.parley_comment.action(picker)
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
            end)
        end,
    },
    {
        "closing the picker without a key answers none",
        function()
            with_snacks(fake_snacks(), {}, function(_, snacks)
                local opts, picker, answers = open(snacks)
                opts.on_close(picker)
                opts.actions.parley_approve.action(picker)
                vim.wait(50)
                H.eq(answers, { "none" })
            end)
        end,
    },
}
