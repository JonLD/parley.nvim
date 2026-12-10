-- The list a submit shows of the review it publishes, in a snacks picker when snacks is there: the notices first (the
-- drafts that may have been posted, and the drafts not posted), then one item per pending comment, each with its whole
-- text in the preview, and a key for each event the forge can set. The only module of parley that requires snacks, and
-- only when the list is shown or asked for: parley runs without it, and submit then asks with a `confirm()` question.
-- As sidekick keeps a picker's calls in a module of their own (`lua/sidekick/cli/picker/snacks.lua`), chosen by an
-- option and by what can be loaded (`M.get` in `lua/sidekick/cli/picker/init.lua`). Each item carries its preview
-- text, as snacks' `vim.lua` sources do (`lua/snacks/picker/source/vim.lua`), shown by `Snacks.picker.preview.preview`;
-- a picker over a forge's items with its confirm replaced is snacks' `gh` pickers (`lua/snacks/picker/source/gh.lua`),
-- and it is answered once, closing it being no answer, as `Snacks.picker.select` is (`lua/snacks/picker/select.lua`).
local Config = require("parley.config")
local Highlights = require("parley.view.highlights")
local Util = require("parley.util")

local M = {}

--- A line of the list, with the text its preview shows.
---@class parley.ReviewEntry
---@field label string the line, as the list shows it
---@field lines string[] the comment's text, or the draft's

--- What a submit lists: every pending comment on the request, the drafts whose post is of unknown outcome, and how
--- many drafts are not part of the review.
---@class parley.ReviewListing
---@field ref string the request, as its forge names it
---@field comments parley.ReviewEntry[] the pending comments, in the list's order
---@field warnings parley.ReviewEntry[] a warning for each draft whose post may have been made
---@field unsent? { count: integer, label: string } the drafts not posted, which the review does not include

--- An event the list offers: the forge's name for it and what the user reads.
---@class parley.ReviewEvent
---@field event string
---@field label string

---@class parley.ReviewItem
---@field text string
---@field hl? string
---@field preview { text: string, ft?: string, loc: false }

---@class parley.ReviewPicker
---@field title string
---@field items parley.ReviewItem[]
---@field keys { key: string, event: string, label: string }[]

-- The key that sets each event, in the order shown. <CR> is also the picker's confirm.
local KEYS = {
    { event = "comment", key = "<CR>" },
    { event = "approve", key = "<C-a>" },
    { event = "request_changes", key = "<C-r>" },
}

-- snacks' keys turned off in the picker: none of them answers, and the input, which filters, is hidden.
local OFF = { "<Tab>", "<S-Tab>", "<2-LeftMouse>", "<c-s>", "<c-v>", "<c-t>", "<S-CR>", "<c-q>", "/" }

-- What a key says in a picker resumed after it answered.
local ENDED = "this review list has ended: run :Parley submit again"

--- Whether snacks.nvim and its picker can be required; under lazy.nvim, requiring snacks loads it.
---@return boolean
function M.has_snacks()
    local ok, snacks = pcall(require, "snacks")
    if not ok or type(snacks) ~= "table" then
        return false
    end
    local found, picker = pcall(function()
        return snacks.picker
    end)
    return found and type(picker) == "table" and type(picker.pick) == "function"
end

--- The list submit shows: "picker" when `forge.review_list` is "auto" or "picker" and snacks can be required, else
--- "question".
---@return "picker"|"question"
function M.which()
    if Config.forge.review_list ~= "question" and M.has_snacks() then
        return "picker"
    end
    return "question"
end

--- `n` and `noun`, with an "s" when `n` is not 1.
---@param n integer
---@param noun string
---@return string
local function count(n, noun)
    return ("%d %s%s"):format(n, noun, n == 1 and "" or "s")
end

--- The picker's title, items and event keys for `listing`, offering `events`: first a warning item per draft whose post
--- is of unknown outcome, its preview the warning and the draft's text, and the drafts not posted, when there are any;
--- then an item per pending comment, its whole text in the preview. The title counts each kind not empty.
---@param listing parley.ReviewListing
---@param events parley.ReviewEvent[]
---@return parley.ReviewPicker
function M.picker(listing, events)
    local items = {} ---@type parley.ReviewItem[]
    for _, entry in ipairs(listing.warnings) do
        local text = table.concat(vim.list_extend({ entry.label, "" }, entry.lines), "\n")
        table.insert(
            items,
            { text = entry.label, hl = Highlights.SUBMIT_WARNING, preview = { text = text, loc = false } }
        )
    end
    local unsent = listing.unsent
    if unsent then
        local preview = { text = unsent.label, loc = false }
        table.insert(items, { text = unsent.label, hl = Highlights.SUBMIT_UNSENT, preview = preview })
    end
    for _, entry in ipairs(listing.comments) do
        table.insert(items, {
            text = entry.label,
            preview = { text = table.concat(entry.lines, "\n"), ft = "markdown", loc = false },
        })
    end
    local keys = {}
    for _, key in ipairs(KEYS) do
        for _, event in ipairs(events) do
            if event.event == key.event then
                table.insert(keys, { key = key.key, event = event.event, label = event.label })
            end
        end
    end
    local counts = { ("%d pending"):format(#listing.comments) }
    if #listing.warnings > 0 then
        table.insert(counts, count(#listing.warnings, "warning"))
    end
    if unsent then
        table.insert(counts, ("%d unsent"):format(unsent.count))
    end
    return {
        title = ("Submit your review of %s (%s)"):format(listing.ref, table.concat(counts, ", ")),
        items = items,
        keys = keys,
    }
end

--- Whether a window or box of a picker's layout has a bottom border, where a footer can go.
---@param border any
---@return boolean
local function has_bottom(border)
    if type(border) == "string" then
        return not vim.list_contains({ "", "none", "top", "left", "right", "hpad", "vpad" }, border)
    end
    return border == true or type(border) == "table"
end

--- The box or window of `layout`'s tree to show the keys at the foot of: the one with the picker's title, else the
--- first with a bottom border, never the input; nil when none has a bottom border.
---@param layout table
---@return table|nil
local function foot_of(layout)
    local titled, bordered
    local function walk(node)
        if node.win ~= "input" and has_bottom(node.border) then
            if not titled and type(node.title) == "string" and node.title:find("{title}", 1, true) then
                titled = node
            end
            bordered = bordered or node
        end
        for _, child in ipairs(node) do
            walk(child)
        end
    end
    walk(layout)
    return titled or bordered
end

--- Shows `listing` in a snacks picker offering `events`, and calls `done` once, on the next turn of the loop: with the
--- event of the key pressed, or nil when the picker closed without one. The input is hidden, as every item is
--- submitted, and the keys are at the foot of the picker, where its layout has room, and in its help.
---@param listing parley.ReviewListing
---@param events parley.ReviewEvent[]
---@param done fun(event: string|nil)
function M.pick(listing, events, done)
    local spec = M.picker(listing, events)
    local answered = false
    ---@param picker snacks.Picker|nil
    ---@param event string|nil
    local function answer(picker, event)
        if answered then
            -- A picker resumed after the list answered.
            if picker then
                Util.warn(ENDED)
                picker:close()
            end
            return
        end
        answered = true
        if picker then
            picker:close()
        end
        vim.schedule(function()
            done(event)
        end)
    end
    local actions, input_keys, list_keys = {}, {}, {}
    for _, key in ipairs(OFF) do
        input_keys[key], list_keys[key] = false, false
    end
    list_keys.i = false
    -- Without Comment, <CR> sets nothing.
    actions.confirm = function() end
    for _, key in ipairs(spec.keys) do
        local name = "parley_" .. key.event
        actions[name] = {
            desc = key.label,
            action = function(picker)
                answer(picker, key.event)
            end,
        }
        if key.key == "<CR>" then
            actions.confirm = actions[name]
        end
        input_keys[key.key] = { name, mode = { "n", "i" }, desc = key.label }
        list_keys[key.key] = { name, mode = { "n" }, desc = key.label }
    end
    local footer = table.concat(
        vim.tbl_map(function(key)
            return ("%s %s"):format(key.key, key.label)
        end, spec.keys),
        "  "
    )
    require("snacks").picker.pick({
        source = "parley_review",
        title = spec.title,
        items = spec.items,
        format = function(item)
            return { { item.text, item.hl } }
        end,
        preview = "preview",
        focus = "list",
        auto_confirm = false,
        actions = actions,
        layout = {
            config = function(layout)
                layout.hidden = { "input" }
                local foot = foot_of(layout.layout)
                if foot then
                    foot.footer, foot.footer_pos = (" %s "):format(footer), "center"
                end
                return layout
            end,
        },
        win = {
            input = { keys = input_keys },
            list = { keys = list_keys },
            preview = { keys = { i = false } },
        },
        on_close = function()
            answer(nil, nil)
        end,
    })
end

return M
