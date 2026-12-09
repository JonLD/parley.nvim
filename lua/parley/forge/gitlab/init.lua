-- `threads`, `pending` and `post` are adapted from atlas.nvim's lua/atlas/pulls/providers/gitlab/api/comments.lua
-- (`fetch_review_comments`, which reads discussions and draft notes together, and `add_positioned_comment`), under
-- the MIT licence in ../ATLAS-LICENSE.
local Api = require("parley.forge.gitlab.api")
local LineCode = require("parley.forge.gitlab.line_code")
local Map = require("parley.forge.gitlab.map")

---@type parley.Forge
local M = {
    title = "GitLab",
    noun = "merge request",
    label = "GL",
    words = { thread = "MR discussion", draft = "MR draft, not posted" },
    pending_general = true,
}

---@param conn parley.Conn
---@return string
local function project(conn)
    return "/projects/" .. Api.encode(conn.repo)
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@return string
local function merge_request(conn, request)
    return ("%s/merge_requests/%d"):format(project(conn), request.number)
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param thread_id string
---@return string
local function discussion(conn, request, thread_id)
    return ("%s/discussions/%s"):format(merge_request(conn, request), Api.encode(thread_id))
end

---@param lines string[]
---@return string
local function body(lines)
    return table.concat(lines, "\n")
end

--- A changed file of a merge request's diffs, or nil when it names no paths. Its diff text is nil when GitLab left it
--- out (too large, collapsed, or no `diff` field); an empty text stays "": a file only renamed, or a new or deleted
--- file with no text to show (empty, binary), which `Diff.pair` refuses.
---@param item any
---@return parley.ForgeFileDiff|nil
local function file_diff(item)
    if type(item) ~= "table" or type(item.old_path) ~= "string" or type(item.new_path) ~= "string" then
        return nil
    end
    local text = item.diff
    local left_out = item.too_large == true or item.collapsed == true or type(text) ~= "string"
    return {
        old_path = item.old_path,
        new_path = item.new_path,
        new_file = item.new_file == true,
        deleted_file = item.deleted_file == true,
        renamed_file = item.renamed_file == true,
        diff = not left_out and text or nil,
    }
end

--- An end of a draft's range as GitLab's numbers: an added line has only its new number, a removed one only its old.
---@param e parley.DraftEnd
---@return integer|nil old_line, integer|nil new_line
local function numbers(e)
    return e.kind ~= "added" and e.old_line or nil, e.kind ~= "removed" and e.new_line or nil
end

--- An end of a range in a position's `line_range`. An unmodified line is typed `old`, with both numbers, as
--- gitlab.nvim's lua/gitlab/reviewer/location.lua sends it.
---@param path string
---@param e parley.DraftEnd
---@return table
local function range_end(path, e)
    local old_line, new_line = numbers(e)
    return {
        line_code = LineCode.encode(path, old_line, new_line),
        type = e.kind == "added" and "new" or "old",
        old_line = old_line,
        new_line = new_line,
    }
end

--- The position of a new discussion on `draft`'s range at `request`'s commits: its last line's numbers, and a
--- `line_range` when the range is more than one line.
---@param request parley.ForgeRequest
---@param draft parley.ForgeDraft
---@return table
local function position(request, draft)
    local refs = request.refs or {}
    local old_line, new_line = numbers(draft.last)
    local pos = {
        position_type = "text",
        base_sha = refs.base_sha,
        start_sha = refs.start_sha,
        head_sha = refs.head_sha,
        old_path = draft.old_path,
        new_path = draft.new_path,
        old_line = old_line,
        new_line = new_line,
    }
    local first_old, first_new = numbers(draft.first)
    if first_old ~= old_line or first_new ~= new_line then
        -- The line codes hash the new path: GitLab gives a deleted file its path as new_path too.
        local path = draft.new_path
        pos.line_range = { start = range_end(path, draft.first), ["end"] = range_end(path, draft.last) }
    end
    return pos
end

---@param number integer
---@return string
function M.ref(number)
    return ("!%d"):format(number)
end

--- True for gitlab.com and any host with "gitlab" in its name.
---@param host string
---@return boolean
function M.serves(host)
    return host:lower():find("gitlab", 1, true) ~= nil
end

--- `$GITLAB_TOKEN`, for the host of `$GITLAB_URL`, or for gitlab.com when that is not set.
---@param host string
---@return string|nil
function M.env_token(host)
    local token = vim.env.GITLAB_TOKEN
    if not token or token == "" then
        return nil
    end
    local url = vim.env.GITLAB_URL
    local env_host = "gitlab.com"
    if url and url ~= "" then
        env_host = url:match("^%a[%w+.-]*://([^/?#]*)") or url:match("^[^/?#]*")
        env_host = env_host:gsub("^.*@", ""):gsub(":%d*$", "")
    end
    return host:lower() == env_host:lower() and token or nil
end

---@param conn parley.Conn
---@param cb fun(username: string|nil, err: string|nil, status: integer|nil)
function M.user(conn, cb)
    Api.get(conn, "/user", function(user, err, status)
        if err then
            return cb(nil, err, status)
        elseif type(user) ~= "table" or type(user.username) ~= "string" then
            return cb(nil, "the answer named no user")
        end
        cb(user.username)
    end)
end

---@param conn parley.Conn
---@param branch string
---@param cb parley.ForgeRequestsCb
function M.open_requests(conn, branch, cb)
    local path = ("%s/merge_requests?state=opened&source_branch=%s&per_page=100"):format(
        project(conn),
        Api.encode(branch)
    )
    Api.get(conn, path, function(list, err, status)
        if err then
            return cb(nil, err, status)
        elseif type(list) ~= "table" then
            return cb(nil, "the answer was not a list")
        end
        cb(vim.tbl_map(Map.request, list))
    end)
end

---@param conn parley.Conn
---@param number integer
---@param cb parley.ForgeRequestCb
function M.request(conn, number, cb)
    Api.get(conn, ("%s/merge_requests/%d"):format(project(conn), number), function(mr, err, status)
        if err then
            return cb(nil, err, status)
        elseif type(mr) ~= "table" then
            return cb(nil, "the answer was not an object")
        end
        cb(Map.request(mr))
    end)
end

--- The discussions shown inline with the user's draft notes among them, as `Map.threads` gives them; nothing when
--- either list fails.
---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param me string the user's username
---@param cb parley.ForgeThreadsCb
function M.threads(conn, request, me, cb)
    local mr = merge_request(conn, request)
    Api.pages(conn, mr .. "/discussions", function(discussions, err, status)
        if err then
            return cb(nil, err, status)
        end
        Api.pages(conn, mr .. "/draft_notes", function(drafts, drafts_err, drafts_status)
            if drafts_err then
                return cb(nil, drafts_err, drafts_status)
            end
            local ctx = { forge = M.name, host = conn.host, repo = conn.repo, number = request.number, me = me }
            cb(Map.threads(discussions, drafts, ctx))
        end)
    end)
end

--- Every draft note of the user's on the merge request: GitLab gives only the caller's, so `me` is not needed.
---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param _ string the user's username
---@param cb parley.ForgePendingCb
function M.pending(conn, request, _, cb)
    Api.pages(conn, merge_request(conn, request) .. "/draft_notes", function(drafts, err, status)
        if err then
            return cb(nil, err, status)
        end
        local list = {}
        for _, draft in ipairs(drafts) do
            local pending = Map.pending(draft)
            if pending then
                table.insert(list, pending)
            end
        end
        cb(list)
    end)
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param cb parley.ForgeDiffCb
function M.diff(conn, request, cb)
    Api.pages(conn, merge_request(conn, request) .. "/diffs", function(items, err, status)
        if err then
            return cb(nil, err, status)
        end
        local files = {}
        for _, item in ipairs(items) do
            local file = file_diff(item)
            if file then
                table.insert(files, file)
            end
        end
        cb(files)
    end)
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param draft parley.ForgeDraft
---@param cb parley.ForgeWriteCb
function M.post(conn, request, draft, cb)
    local path = merge_request(conn, request) .. "/discussions"
    local payload = { body = body(draft.lines), position = position(request, draft) }
    Api.request(conn, "POST", path, payload, function(added, err, status, unsent)
        if err then
            return cb(nil, err, status, unsent)
        elseif type(added) ~= "table" or type(added.id) ~= "string" then
            return cb(nil, "the answer named no discussion")
        end
        local note = type(added.notes) == "table" and added.notes[1] or nil
        local note_id = type(note) == "table" and note.id or nil
        if type(note_id) ~= "number" and type(note_id) ~= "string" then
            return cb(nil, "the answer named no comment")
        end
        cb({ thread_id = added.id, comment_id = note_id })
    end)
end

--- The callback of a call that adds a note, giving the note's id.
---@param cb parley.ForgeWriteCb
---@return fun(note: any, err: string|nil, status: integer|nil, unsent: boolean|nil)
local function added_note(cb)
    return function(note, err, status, unsent)
        if err then
            return cb(nil, err, status, unsent)
        end
        local id = type(note) == "table" and note.id
        if type(id) ~= "number" and type(id) ~= "string" then
            return cb(nil, "the answer named no comment")
        end
        cb({ comment_id = id })
    end
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param thread_id string
---@param lines string[]
---@param cb parley.ForgeWriteCb
function M.reply(conn, request, thread_id, lines, cb)
    local path = discussion(conn, request, thread_id) .. "/notes"
    Api.request(conn, "POST", path, { body = body(lines) }, added_note(cb))
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param lines string[]
---@param cb parley.ForgeWriteCb
function M.comment(conn, request, lines, cb)
    Api.request(conn, "POST", merge_request(conn, request) .. "/notes", { body = body(lines) }, added_note(cb))
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param thread_id string
---@param resolved boolean
---@param cb parley.ForgeWriteCb
function M.resolve(conn, request, thread_id, resolved, cb)
    local path = discussion(conn, request, thread_id)
    Api.request(conn, "PUT", path, { resolved = resolved }, function(_, err, status, unsent)
        if err then
            return cb(nil, err, status, unsent)
        end
        cb({})
    end)
end

return M
