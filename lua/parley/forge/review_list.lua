-- The list a submit shows of the review it publishes, in a snacks picker when snacks is there: one item per pending
-- comment, with its whole text in the preview, then the warnings and the unsent drafts, and a key for each event the
-- forge can set. The only module of parley that requires snacks, and only when the list is shown or asked for: parley
-- runs without it, and submit then asks with a `confirm()` question. As sidekick keeps a picker's calls in a module of
-- their own (`lua/sidekick/cli/picker/snacks.lua`), chosen by an option and by what can be loaded (`M.get` in
-- `lua/sidekick/cli/picker/init.lua`); the items are built as snacks' `gh` pickers build theirs
-- (`lua/snacks/picker/source/gh.lua`), each with its preview text, and answered once as `Snacks.picker.select` is
-- (`lua/snacks/picker/select.lua`).
local Config = require("parley.config")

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
---@field unsent? string the drafts not posted, which the review does not include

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

-- The key that sets each event. <CR> is also the picker's confirm, which a double click runs.
local KEYS = {
    { event = "comment", key = "<CR>" },
    { event = "approve", key = "<C-a>" },
    { event = "request_changes", key = "<C-r>" },
}

--- Whether snacks.nvim can be required; under lazy.nvim, requiring it loads it.
---@return boolean
function M.has_snacks()
    local ok, snacks = pcall(require, "snacks")
    return ok and type(snacks) == "table"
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

--- The picker's title, items and event keys for `listing`, offering `events`: an item per pending comment, its whole
--- text in the preview; then a warning item per draft whose post is of unknown outcome, its preview the warning and the
--- draft's text; then the drafts not posted, when there are any.
---@param listing parley.ReviewListing
---@param events parley.ReviewEvent[]
---@return parley.ReviewPicker
function M.picker(listing, events)
    local items = {} ---@type parley.ReviewItem[]
    for _, entry in ipairs(listing.comments) do
        table.insert(items, {
            text = entry.label,
            preview = { text = table.concat(entry.lines, "\n"), ft = "markdown", loc = false },
        })
    end
    for _, entry in ipairs(listing.warnings) do
        local text = table.concat(vim.list_extend({ entry.label, "" }, entry.lines), "\n")
        table.insert(items, { text = entry.label, hl = "DiagnosticWarn", preview = { text = text, loc = false } })
    end
    if listing.unsent then
        table.insert(
            items,
            { text = listing.unsent, hl = "DiagnosticInfo", preview = { text = listing.unsent, loc = false } }
        )
    end
    local keys = {}
    for _, key in ipairs(KEYS) do
        for _, event in ipairs(events) do
            if event.event == key.event then
                table.insert(keys, { key = key.key, event = event.event, label = event.label })
            end
        end
    end
    return {
        title = ("Submit your review of %s (%d pending)"):format(listing.ref, #listing.comments),
        items = items,
        keys = keys,
    }
end

--- Shows `listing` in a snacks picker offering `events`, and calls `done` once, on the next turn of the loop: with the
--- event of the key pressed, or nil when the picker closed without one.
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
    -- Choosing items chooses nothing: the whole list is submitted.
    for _, key in ipairs({ "<Tab>", "<S-Tab>" }) do
        input_keys[key], list_keys[key] = false, false
    end
    local confirm = function() end
    for _, key in ipairs(spec.keys) do
        local name = "parley_" .. key.event
        actions[name] = {
            desc = key.label,
            action = function(picker)
                answer(picker, key.event)
            end,
        }
        if key.key == "<CR>" then
            confirm = actions[name]
        end
        input_keys[key.key] = { name, mode = { "n", "i" }, desc = key.label }
        list_keys[key.key] = { name, mode = { "n" }, desc = key.label }
    end
    actions.confirm = confirm
    local footer = vim.tbl_map(function(key)
        return key.key
    end, spec.keys)
    require("snacks").picker.pick({
        source = "parley_review",
        title = spec.title,
        items = spec.items,
        format = function(item)
            return { { item.text, item.hl } }
        end,
        preview = "preview",
        focus = "list",
        actions = actions,
        win = {
            input = { keys = input_keys, footer_keys = footer },
            list = { keys = list_keys, footer_keys = footer },
        },
        on_close = function()
            answer(nil, nil)
        end,
    })
end

return M
