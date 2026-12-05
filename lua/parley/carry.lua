local M = {}

-- How a thread is outdated: the words its header and the tool show.
M.REMOVED = "lines removed"
M.UNSURE = "position unsure"
M.NO_COMMIT = "commit not in this repo"
-- Shown for a thread that is not an AI thread when a line of its range was rewritten or removed. Saved only for a
-- fetched thread, whose lines are the reviewer's.
M.CHANGED = "outdated"

---@class parley.Placed
---@field first integer
---@field last integer
---@field outdated string|false Carry.REMOVED, Carry.UNSURE, Carry.NO_COMMIT or false
---@field changed boolean a line of the range was rewritten or removed between the base and the text now
---@field shown boolean false when there is nowhere to show the thread (Carry.NO_COMMIT)

local function line_count(text)
    if text == "" then
        return 0
    end
    local _, newlines = text:gsub("\n", "")
    return text:sub(-1) == "\n" and newlines or newlines + 1
end

local function is_above(hunk, line)
    local sa, ca = hunk[1], hunk[2]
    if ca == 0 then
        return sa < line
    end
    return sa + ca - 1 < line
end

local function holds(hunk, line)
    local sa, ca = hunk[1], hunk[2]
    return ca > 0 and line >= sa and line <= sa + ca - 1
end

-- Maps old line `line` into the new text. Returns nil and the hunk when the line was removed.
local function map(hunks, line, as_last)
    local shift = 0
    for _, hunk in ipairs(hunks) do
        local sa, ca, sb, cb = hunk[1], hunk[2], hunk[3], hunk[4]
        if holds(hunk, line) then
            if cb == 0 then
                return nil, hunk
            end
            if as_last and line == sa + ca - 1 then
                return sb + cb - 1
            end
            return sb + math.min(line - sa, cb - 1)
        elseif is_above(hunk, line) then
            shift = shift + cb - ca
        end
    end
    return line + shift
end

--- The buffer's text as a file holds it: its lines joined by "\n" with a final "\n", or "" when it is empty.
---@param buf integer
---@return string
function M.text_of(buf)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    if #lines == 1 and lines[1] == "" then
        return ""
    end
    return table.concat(lines, "\n") .. "\n"
end

---@param old string   the text `first` and `last` refer to
---@param new string   the text now
---@param first integer
---@param last integer
---@return { first: integer, last: integer, outdated: boolean, changed: boolean }
function M.carry(old, new, first, last)
    local hunks = vim.diff(old, new, { result_type = "indices", ctxlen = 0 })
    local top = math.max(1, line_count(new))
    local function clamp(line)
        return math.min(math.max(line, 1), top)
    end

    -- A hunk that replaces or removes old lines, among them a line of the range.
    local changed = false
    for _, hunk in ipairs(hunks) do
        local sa, ca = hunk[1], hunk[2]
        changed = changed or (ca > 0 and sa <= last and sa + ca - 1 >= first)
    end

    local new_first, new_last, removed_in
    for line = first, last do
        local mapped, hunk = map(hunks, line, false)
        if mapped then
            new_first = mapped
            break
        end
        removed_in = removed_in or hunk
    end
    if not new_first then
        local sb = removed_in and removed_in[3] or first
        return { first = clamp(sb), last = clamp(sb), outdated = true, changed = changed }
    end
    for line = last, first, -1 do
        local mapped = map(hunks, line, true)
        if mapped then
            new_last = mapped
            break
        end
    end
    return { first = clamp(new_first), last = clamp(new_last), outdated = false, changed = changed }
end

--- Where a thread on lines `first..last` of its base is in `now`. Without the base's text, the thread stays on the
--- lines it names, unsure of them; one whose commit is missing is not shown at all, as those lines may be of another
--- version of the file.
---@param base parley.Base
---@param base_text string|nil the text `base` names, nil when it is missing
---@param now string the text now
---@param first integer
---@param last integer
---@return parley.Placed
function M.place(base, base_text, now, first, last)
    if base_text then
        local carried = M.carry(base_text, now, first, last)
        return {
            first = carried.first,
            last = carried.last,
            outdated = carried.outdated and M.REMOVED or false,
            changed = carried.changed,
            shown = true,
        }
    elseif base.commit then
        return { first = first, last = last, outdated = M.NO_COMMIT, changed = false, shown = false }
    end
    return { first = first, last = last, outdated = M.UNSURE, changed = false, shown = true }
end

--- How a thread of `kind` placed as `placed` is outdated: as placing found, else `M.CHANGED` for a thread that is not
--- an AI thread when a line of its range changed and it is not outdated already by `saved`, the word its file has.
---@param kind "ai"|"review"
---@param placed parley.Placed
---@param saved? string|false
---@return string|false
function M.outdated(kind, placed, saved)
    if placed.outdated then
        return placed.outdated
    elseif placed.changed and kind ~= "ai" and not saved then
        return M.CHANGED
    end
    return false
end

return M
