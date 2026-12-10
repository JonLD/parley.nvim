local Forge = require("parley.forge")
local Format = require("parley.format")
local Highlights = require("parley.view.highlights")

local M = {}

local fn = vim.fn

local SEP = " · "
--- What parts the words of a title.
M.SEP = SEP

--- The name the unsent reply is shown under.
M.DRAFT = "You (draft)"

local function pad(chunks, width, fill, hl)
    local used = 0
    for _, chunk in ipairs(chunks) do
        used = used + fn.strdisplaywidth(chunk[1])
    end
    if used < width then
        table.insert(chunks, { fill:rep(width - used), hl })
    end
    return chunks
end

-- The longest start of `text` that fits in `width` display cells.
local function fit(text, width)
    local out, used = {}, 0
    for i = 0, fn.strchars(text) - 1 do
        local ch = fn.strcharpart(text, i, 1)
        local w = fn.strdisplaywidth(ch)
        if used + w > width then
            break
        end
        out[#out + 1] = ch
        used = used + w
    end
    return table.concat(out)
end

---@param thread parley.Thread
---@param outdated? string|false as the buffer drawn shows it; `thread.outdated` when nil
---@return string
function M.title(thread, first, last, outdated)
    if outdated == nil then
        outdated = thread.outdated
    end
    local text = thread.title
    if not text then
        if thread.kind == "ai" then
            text = "you and Claude"
        else
            local display = Forge.display(thread)
            text = #thread.comments > 0 and display.thread or display.draft
        end
    end
    if thread.severity then
        text = ("[%s] %s"):format(thread.severity, text)
    end
    if first and last and first < last then
        text = text .. SEP .. ("lines %d-%d"):format(first, last)
    end
    if thread.resolved then
        text = text .. SEP .. "resolved"
    end
    if outdated then
        text = text .. SEP .. outdated
    end
    if Format.ready_to_resolve(thread) then
        text = text .. SEP .. "ready to resolve"
    end
    local rt = thread.rt
    if rt.with_agent then
        text = text .. SEP .. "with Claude"
    end
    if rt.unread then
        text = text .. SEP .. "unread"
    end
    if thread.changed_by_claude then
        text = text .. SEP .. "changed by Claude"
    end
    local post = Format.post_state(thread)
    if post == "running" then
        text = text .. SEP .. "posting"
    elseif post == "general" and thread.posting.pending then
        text = text .. SEP .. "may have been added as a pending general comment: :Parley submit lists it if it was"
    elseif post == "general" then
        text = text .. SEP .. "may have been posted as a general comment: check its page"
    elseif post == "unknown" then
        text = text .. SEP .. "may have been posted"
    end
    -- The reply is an edit of a pending comment, which shows even when the reply was emptied.
    if thread.editing then
        text = text .. SEP .. "editing"
    end
    if Format.has_pending(thread) then
        text = text .. SEP .. "pending"
    end
    return text
end

--- A comment's name as drawn before its first line: its author in the author's colour, then for a pending comment
--- the word pending in its own.
---@param comment parley.Comment
---@return [string, string][]
function M.author(comment)
    local hl = Highlights.label(Highlights.author_key(comment.author))
    local chunks = { { comment.author, hl } }
    if comment.pending == true then
        table.insert(chunks, { SEP .. "pending", Highlights.PENDING })
    end
    table.insert(chunks, { "  ", hl })
    return chunks
end

--- The label before a thread's header and beside its last line: the kind's, or for a review thread its forge's.
---@param thread parley.Thread
---@return string
function M.label(thread)
    if thread.kind == "review" then
        return Forge.display(thread).label
    end
    return Highlights.kind(thread.kind).label --[[@as string]]
end

--- `joined`: the thread sits directly under another open one, so its header is the divider between them.
function M.header(thread, width, joined, first, last, outdated)
    local k = Highlights.kind(thread.kind)
    local lead = (joined and "├─ " or "╭─ ") .. M.label(thread) .. " "
    -- Room for the title, keeping a space, one "─" and the corner after it.
    local room = math.max(width - fn.strdisplaywidth(lead) - 3, 0)
    local title = M.title(thread, first, last, outdated)
    if fn.strdisplaywidth(title) > room then
        title = fit(title, math.max(room - 1, 0)) .. "…"
    end
    local chunks = pad({ { lead, k.hl }, { title .. " ", k.line_hl } }, width - 1, "─", k.line_hl)
    table.insert(chunks, { joined and "┤" or "╮", k.line_hl })
    return chunks
end

function M.footer(thread, width)
    local k = Highlights.kind(thread.kind)
    local chunks = pad({ { "╰", k.line_hl } }, width - 1, "─", k.line_hl)
    table.insert(chunks, { "╯", k.line_hl })
    return chunks
end

--- One line standing for a folded thread: its title, how many comments, and the latest of them.
function M.summary(thread, width, first, last, outdated)
    local k = Highlights.kind(thread.kind)
    local count, latest = #thread.comments, nil
    if thread.reply then
        count = count + 1
        latest = M.DRAFT .. ": " .. Format.first_line(thread.reply)
    elseif count > 0 then
        local comment = thread.comments[count]
        latest = comment.author .. ": " .. Format.first_line(comment.lines)
    end
    local lead = "▸ " .. M.label(thread) .. " "
    local name = M.title(thread, first, last, outdated)
    local text = name .. SEP .. ("%d %s"):format(count, count == 1 and "comment" or "comments")
    if latest then
        text = text .. SEP .. latest
    end
    local room = math.max(width - fn.strdisplaywidth(lead), 0)
    if fn.strdisplaywidth(text) > room then
        text = fit(text, math.max(room - 1, 0)) .. "…"
    end
    -- The title keeps the colour of the kind; the rest is dimmer.
    local split = fn.strchars(name)
    return pad({
        { lead, k.hl },
        { fn.strcharpart(text, 0, split), k.line_hl },
        { fn.strcharpart(text, split), "ParleyMeta" },
    }, width, " ", "ParleyMeta")
end

return M
