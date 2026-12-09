local Format = require("parley.format")

local M = {}

---@class parley.MergeResult
---@field thread parley.Thread  the merged thread, a new table without rt
---@field kept_mine boolean     both sides changed the reply differently; mine was kept
---@field answered boolean      theirs has a comment, not in base or mine, whose author is not "You"
---@field reply_changed boolean the merged reply is theirs and differs from mine

-- Keys merged by their own rules rather than as fields.
local NOT_FIELDS = { comments = true, reply = true, rt = true }

---@param c parley.Comment
local function key(c)
    return c.author .. "\0" .. c.time .. "\0" .. table.concat(c.lines, "\n")
end

---@param comments parley.Comment[]
---@return table<string, true>
local function keys(comments)
    local ret = {}
    for _, c in ipairs(comments) do
        ret[key(c)] = true
    end
    return ret
end

-- Theirs, then mine's new ones, by time; `table.sort` is not stable, so ties fall back to that order.
local function merge_comments(base, mine, theirs)
    local in_base, in_mine, in_theirs = keys(base), keys(mine), keys(theirs)
    local list = {}
    local answered = false
    for _, c in ipairs(theirs) do
        list[#list + 1] = c
        local k = key(c)
        if not in_base[k] and not in_mine[k] and c.author ~= Format.OWN_AUTHORS.you then
            answered = true
        end
    end
    for _, c in ipairs(mine) do
        local k = key(c)
        if not in_base[k] and not in_theirs[k] then
            list[#list + 1] = c
        end
    end
    local order = {}
    for i, c in ipairs(list) do
        order[c] = i
    end
    table.sort(list, function(a, b)
        if a.time ~= b.time then
            return a.time < b.time
        end
        return order[a] < order[b]
    end)
    return vim.deepcopy(list), answered
end

-- Returns the merged reply and whether mine was kept over a different change in theirs.
local function merge_reply(base, mine, theirs)
    if vim.deep_equal(mine, base) then
        return theirs, false
    elseif vim.deep_equal(theirs, base) or vim.deep_equal(mine, theirs) then
        return mine, false
    end
    return mine, true
end

--- Merges the live thread with its file, against the thread as last read or written. None of the three is changed.
---@param base parley.Thread the thread as last read or written
---@param mine parley.Thread the live thread as it would be saved
---@param theirs parley.Thread the thread file now
---@return parley.MergeResult
function M.merge(base, mine, theirs)
    local thread = {}
    for _, side in ipairs({ base, mine, theirs }) do
        for k in pairs(side) do
            if not NOT_FIELDS[k] then
                local v = mine[k]
                if vim.deep_equal(v, base[k]) then
                    v = theirs[k]
                end
                thread[k] = vim.deepcopy(v)
            end
        end
    end

    local comments, answered = merge_comments(base.comments, mine.comments, theirs.comments)
    thread.comments = comments

    local reply, kept_mine = merge_reply(base.reply, mine.reply, theirs.reply)
    thread.reply = vim.deepcopy(reply)
    local reply_changed = not vim.deep_equal(reply, mine.reply)
    -- Claude's newer text comes in marked, even when mine cleared the mark it had before.
    if reply_changed and theirs.changed_by_claude then
        thread.changed_by_claude = true
    end

    return {
        thread = thread,
        kept_mine = kept_mine,
        answered = answered,
        reply_changed = reply_changed,
    }
end

return M
