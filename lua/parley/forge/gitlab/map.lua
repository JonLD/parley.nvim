-- Adapted from atlas.nvim's lua/atlas/pulls/providers/gitlab/api/mapper.lua (`to_rest_position`,
-- `to_discussion_note`), under the MIT licence in ../ATLAS-LICENSE.
local Format = require("parley.format")

local M = {}

---@type table<string, "open"|"merged">
local STATES = { opened = "open", merged = "merged" }

-- Display names parley gives its own authors: a reviewer who has one is written by username.
local OWN_NAMES = { You = true, Claude = true }

---@param v any
---@return boolean
local function is_line(v)
    return type(v) == "number" and v >= 1 and v == math.floor(v)
end

--- Where a note's position puts a thread, or nil when it is not on a line of the text.
---@param position any
---@return { side: "new"|"old", path: string, commit: string, first: integer, last: integer }|nil
local function place(position)
    if type(position) ~= "table" or (position.position_type or "text") ~= "text" then
        return nil
    end
    local side = is_line(position.new_line) and "new" or is_line(position.old_line) and "old" or nil
    if not side then
        return nil
    end
    local path = side == "new" and position.new_path or position.old_path
    local commit = side == "new" and position.head_sha or position.base_sha
    if type(path) ~= "string" or type(commit) ~= "string" then
        return nil
    end
    local last = position[side .. "_line"]
    local range = position.line_range
    local start = type(range) == "table" and type(range.start) == "table" and range.start[side .. "_line"]
    local first = is_line(start) and start <= last and start or last
    return { side = side, path = path, commit = commit, first = first, last = last }
end

--- How a note's author is written in a thread: `You` for the user, else the display name, else the username.
---@param user any
---@param me string the user's username
---@return string
local function author(user, me)
    user = type(user) == "table" and user or {}
    local username = type(user.username) == "string" and user.username ~= "" and user.username or nil
    local name = type(user.name) == "string" and user.name ~= "" and user.name or nil
    if username and username == me then
        return "You"
    elseif name and OWN_NAMES[name] then
        return "@" .. (username or name)
    end
    return name or username or "unknown"
end

--- A note's body as lines, without its last line end. A carriage return, alone or before a newline, ends a line.
---@param body any
---@return string[]
local function lines(body)
    local text = type(body) == "string" and body or ""
    text = text:gsub("\r\n?", "\n"):gsub("\n$", "")
    return vim.split(text, "\n", { plain = true })
end

--- A note as a comment. A time `Format.time` cannot read is kept as the forge wrote it, and a missing one is now.
---@param note table
---@param me string
---@return parley.Comment
local function comment(note, me)
    local at = note.created_at
    local c
    if type(at) == "string" and Format.time(at) then
        c = Format.comment(author(note.author, me), lines(note.body), at)
    else
        c = Format.comment(author(note.author, me), lines(note.body))
        c.time = type(at) == "string" and at or c.time
    end
    c.forge_id = note.id
    return c
end

--- The fields of the thread a discussion is shown as, or nil when it is not shown inline: when its first note that
--- is not a system note has no position on a line of the text.
---@param discussion table
---@param ctx { host: string, project: string, number: integer, me: string }
---@return parley.ForgeThread|nil
function M.thread(discussion, ctx)
    local notes = vim.tbl_filter(function(note)
        return type(note) == "table" and note.system ~= true
    end, type(discussion.notes) == "table" and discussion.notes or {})
    local head = notes[1]
    if not head or type(discussion.id) ~= "string" then
        return nil
    end
    local at = place(head.position)
    if not at then
        return nil
    end

    local resolvable, resolved = 0, true
    for _, note in ipairs(discussion.notes) do
        if type(note) == "table" and note.resolvable == true then
            resolvable = resolvable + 1
            resolved = resolved and note.resolved == true
        end
    end

    local time = type(head.created_at) == "string" and Format.time(head.created_at) or Format.now()
    return {
        id = time:gsub("[-:]", "") .. "-" .. discussion.id:sub(1, 12),
        path = at.path,
        side = at.side,
        first = at.first,
        last = at.last,
        base = { commit = at.commit, path = at.path },
        resolved = resolvable > 0 and resolved,
        comments = vim.tbl_map(function(note)
            return comment(note, ctx.me)
        end, notes),
        forge = {
            name = "gitlab",
            host = ctx.host,
            project = ctx.project,
            number = ctx.number,
            discussion = discussion.id,
            position = head.position,
        },
    }
end

--- A merge request as a request: `opened` and `merged` are open and merged, any other state closed.
---@param mr table
---@return parley.ForgeRequest
function M.request(mr)
    local refs = type(mr.diff_refs) == "table" and mr.diff_refs or nil
    return {
        number = mr.iid,
        title = mr.title,
        url = mr.web_url,
        state = STATES[mr.state] or "closed",
        refs = refs and { base_sha = refs.base_sha, start_sha = refs.start_sha, head_sha = refs.head_sha },
    }
end

return M
