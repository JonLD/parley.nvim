-- Adapted from atlas.nvim's lua/atlas/pulls/providers/gitlab/api/mapper.lua (`to_rest_position`,
-- `to_discussion_note`, `to_draft_comment`) and lua/atlas/pulls/providers/gitlab/api/comments.lua
-- (`fetch_review_comments`, draft notes joined to their discussions), under the MIT licence in ../ATLAS-LICENSE.
local Format = require("parley.format")

local M = {}

---@type table<string, "open"|"merged">
local STATES = { opened = "open", merged = "merged" }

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

--- How a note's author is written in a thread: `You` for the user, else the display name, else the username. A
--- display name parley gives its own authors is written as `@` and the username.
---@param user any
---@param me string the user's username
---@return string
local function author(user, me)
    user = type(user) == "table" and user or {}
    local username = type(user.username) == "string" and user.username ~= "" and user.username or nil
    local name = type(user.name) == "string" and user.name ~= "" and user.name or nil
    if username and username == me then
        return "You"
    elseif name and Format.is_own(name) then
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

--- A note as a comment, its time as GitLab wrote it, or none when that is not a string.
---@param note table
---@param me string
---@return parley.ForgeComment
local function comment(note, me)
    local at = note.created_at
    return {
        author = author(note.author, me),
        lines = lines(note.body),
        time = type(at) == "string" and at or nil,
        forge_id = note.id,
    }
end

--- The fields of the thread a discussion is shown as, or nil when it is not shown inline: when its first note that
--- is not a system note has no position on a line of the text.
---@param discussion table
---@param ctx { forge: string, host: string, repo: string, number: integer, me: string } `forge` is the forge's name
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
            name = ctx.forge,
            host = ctx.host,
            repo = ctx.repo,
            number = ctx.number,
            thread_id = discussion.id,
            position = head.position,
        },
    }
end

--- The thread id a draft note on no discussion is given until it is published. A discussion's id is hex digits, so a
--- stand-in never equals one.
---@param id integer|string the draft note's id
---@return string
function M.stand_in(id)
    return "pending-" .. tostring(id)
end

--- A draft note's id, or nil when it has none.
---@param draft any
---@return integer|string|nil
local function draft_id(draft)
    local id = type(draft) == "table" and draft.id or nil
    return (type(id) == "number" or type(id) == "string") and id or nil
end

--- The discussion a draft note replies in, or nil when it replies in none.
---@param draft table
---@return string|nil
local function discussion_of(draft)
    local id = draft.discussion_id
    return type(id) == "string" and id ~= "" and id or nil
end

--- A draft note as the user's pending comment. GitLab gives a draft note no time, so it has none.
---@param draft table
---@return parley.ForgeComment
local function draft_comment(draft)
    return { author = "You", lines = lines(draft.note), forge_id = draft.id, pending = true }
end

--- The fields of the pending new review thread a draft note on no discussion is shown as, its thread id a stand-in;
--- nil when the draft note is not on a line of the text.
---@param draft table
---@param ctx { forge: string, host: string, repo: string, number: integer, me: string }
---@return parley.ForgeThread|nil
local function draft_thread(draft, ctx)
    local at = place(draft.position)
    if not at then
        return nil
    end
    local thread_id = M.stand_in(draft.id)
    return {
        id = Format.now():gsub("[-:]", "") .. "-" .. thread_id,
        path = at.path,
        side = at.side,
        first = at.first,
        last = at.last,
        base = { commit = at.commit, path = at.path },
        resolved = false,
        comments = { draft_comment(draft) },
        forge = {
            name = ctx.forge,
            host = ctx.host,
            repo = ctx.repo,
            number = ctx.number,
            thread_id = thread_id,
            pending = true,
            position = draft.position,
        },
    }
end

--- The threads shown inline for `discussions` and the user's `drafts`, in order: each discussion that is shown, with
--- its draft notes appended as pending comments, then a pending new review thread for each draft note on a line and
--- on no discussion. A draft note in a discussion not shown, and one on no line and no discussion, is left out.
---@param discussions any[]
---@param drafts any[]
---@param ctx { forge: string, host: string, repo: string, number: integer, me: string } `forge` is the forge's name
---@return parley.ForgeThread[]
function M.threads(discussions, drafts, ctx)
    local threads, by_discussion = {}, {} ---@type parley.ForgeThread[], table<string, parley.ForgeThread>
    for _, discussion in ipairs(discussions) do
        local thread = type(discussion) == "table" and M.thread(discussion, ctx) or nil
        if thread then
            table.insert(threads, thread)
            by_discussion[thread.forge.thread_id] = thread
        end
    end
    for _, draft in ipairs(drafts) do
        if draft_id(draft) then
            local discussion = discussion_of(draft)
            if discussion then
                local thread = by_discussion[discussion]
                if thread then
                    table.insert(thread.comments, draft_comment(draft))
                end
            else
                local thread = draft_thread(draft, ctx)
                if thread then
                    table.insert(threads, thread)
                end
            end
        end
    end
    return threads
end

--- A draft note as the user's pending comment on a request, or nil when it has no id: in its discussion, on its
--- lines, or with neither, a general comment. A draft note on a line and on no discussion is in its stand-in thread.
---@param draft any
---@return parley.ForgePending|nil
function M.pending(draft)
    local id = draft_id(draft)
    if not id then
        return nil
    end
    local pending = { comment_id = id, lines = lines(draft.note), thread_id = discussion_of(draft) }
    local at = place(draft.position)
    if at then
        pending.path, pending.side, pending.first, pending.last = at.path, at.side, at.first, at.last
        pending.thread_id = pending.thread_id or M.stand_in(id)
    end
    return pending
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
