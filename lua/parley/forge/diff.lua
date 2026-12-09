-- A forge's unified diff of one file, read to pair a line of one side with its number on the other.
local M = {}

--- One hunk of a unified diff. `lines` are its lines as the diff writes them, each starting with " ", "-" or "+"
--- (an empty line is an unmodified blank line).
---@class parley.DiffHunk
---@field old_start integer
---@field old_count integer
---@field new_start integer
---@field new_count integer
---@field lines string[]

--- The hunks of a unified diff. Lines before the first hunk (file headers) are skipped, as are lines after a hunk's
--- counts are used up and `\ No newline at end of file`.
---@param text string
---@return parley.DiffHunk[]
function M.hunks(text)
    local hunks = {} ---@type parley.DiffHunk[]
    local hunk ---@type parley.DiffHunk|nil
    local old_left, new_left = 0, 0
    local lines = vim.split(text, "\n", { plain = true })
    -- The text's last line end is followed by nothing, not by a blank line.
    if lines[#lines] == "" then
        table.remove(lines)
    end
    for _, line in ipairs(lines) do
        local old_start, old_count, new_start, new_count = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
        if old_start then
            hunk = {
                old_start = tonumber(old_start),
                old_count = tonumber(old_count) or 1,
                new_start = tonumber(new_start),
                new_count = tonumber(new_count) or 1,
                lines = {},
            }
            old_left, new_left = hunk.old_count, hunk.new_count
            table.insert(hunks, hunk)
        elseif hunk and (old_left > 0 or new_left > 0) and line:sub(1, 1) ~= "\\" then
            local mark = line:sub(1, 1)
            if mark == "-" then
                old_left = old_left - 1
            elseif mark == "+" then
                new_left = new_left - 1
            else
                old_left, new_left = old_left - 1, new_left - 1
            end
            table.insert(hunk.lines, line)
        end
    end
    return hunks
end

--- The changed file whose path on `side` is `path`: by `new_path` on the new side, never a deleted file; by
--- `old_path` on the old side, never a new file.
---@param files parley.ForgeFileDiff[]
---@param side "new"|"old"
---@param path string
---@return parley.ForgeFileDiff|nil
function M.file(files, side, path)
    for _, file in ipairs(files) do
        if side == "new" and file.new_path == path and not file.deleted_file then
            return file
        elseif side == "old" and file.old_path == path and not file.new_file then
            return file
        end
    end
end

--- Line `line` of `side` of `file` with its number on the other side: an added line has only its new number, a
--- removed one only its old, and an unmodified one, inside a hunk or outside every hunk, both. Outside, the other
--- number is found from the hunks before the line, each moving the lines after it by the lines it adds less those it
--- removes. An empty diff pairs every line with the same number for a file neither new nor deleted (one only
--- renamed); for a new or deleted file it is refused, as a diff the forge left out is, since it shows nothing of the
--- file's lines.
---@param file parley.ForgeFileDiff
---@param side "new"|"old"
---@param line integer
---@return parley.DraftEnd|nil, string|nil err
function M.pair(file, side, line)
    local path = side == "new" and file.new_path or file.old_path
    if not file.diff or (file.diff == "" and (file.new_file or file.deleted_file)) then
        return nil, ("the forge left the diff of %s out"):format(path)
    end
    local this, other = side .. "_", (side == "new" and "old" or "new") .. "_"
    -- What to add to a line of this side outside the hunks seen so far for its number on the other.
    local shift = 0
    for _, hunk in ipairs(M.hunks(file.diff)) do
        local start, count = hunk[this .. "start"], hunk[this .. "count"]
        -- A hunk with no lines on this side sits after line `start`.
        if line < start or (count == 0 and line == start) then
            break
        elseif count > 0 and line < start + count then
            local at = { old = hunk.old_start, new = hunk.new_start }
            for _, text in ipairs(hunk.lines) do
                local mark = text:sub(1, 1)
                if mark == "-" then
                    if side == "old" and at.old == line then
                        return { old_line = line, kind = "removed" }
                    end
                    at.old = at.old + 1
                elseif mark == "+" then
                    if side == "new" and at.new == line then
                        return { new_line = line, kind = "added" }
                    end
                    at.new = at.new + 1
                else
                    if at[side] == line then
                        return { old_line = at.old, new_line = at.new, kind = "unmodified" }
                    end
                    at.old, at.new = at.old + 1, at.new + 1
                end
            end
            return nil, ("the diff of %s is cut short in its hunk at %s line %d"):format(path, side, start)
        end
        shift = shift + hunk[other .. "count"] - count
    end
    local paired = { kind = "unmodified" } ---@type parley.DraftEnd
    paired[this .. "line"], paired[other .. "line"] = line, line + shift
    return paired
end

return M
