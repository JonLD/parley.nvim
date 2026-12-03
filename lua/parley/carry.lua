local M = {}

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
---@return { first: integer, last: integer, outdated: boolean }
function M.carry(old, new, first, last)
    local hunks = vim.diff(old, new, { result_type = "indices", ctxlen = 0 })
    local top = math.max(1, line_count(new))
    local function clamp(line)
        return math.min(math.max(line, 1), top)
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
        return { first = clamp(sb), last = clamp(sb), outdated = true }
    end
    for line = last, first, -1 do
        local mapped = map(hunks, line, true)
        if mapped then
            new_last = mapped
            break
        end
    end
    return { first = clamp(new_first), last = clamp(new_last), outdated = false }
end

return M
