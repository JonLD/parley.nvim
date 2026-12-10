-- `threads`, `pending`, `post`, `reply` and `comment` are adapted from atlas.nvim's
-- lua/atlas/pulls/providers/gitlab/api/comments.lua (`fetch_review_comments`, which reads discussions and draft notes
-- together; `add_positioned_comment`, which posts to `draft_notes` or `discussions`; and `add_comment`), and
-- `edit_pending` and `delete_pending` from the same file's `edit_comment` and `delete_comment` (their draft note
-- branches), under the MIT licence in ../ATLAS-LICENSE.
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
    -- GitLab's bulk publish documents no field that sets a review's outcome, so Request changes is left to its page.
    events = { "comment", "approve" },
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

--- The merge request's draft notes, or the one `id` names.
---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param id? integer|string
---@return string
local function draft_notes(conn, request, id)
    local path = merge_request(conn, request) .. "/draft_notes"
    return id and ("%s/%s"):format(path, Api.encode(tostring(id))) or path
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
        Api.pages(conn, draft_notes(conn, request), function(drafts, drafts_err, drafts_status)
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
    Api.pages(conn, draft_notes(conn, request), function(drafts, err, status)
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

--- The id of the note or draft note an answer gives, or nil when it names none.
---@param note any
---@return integer|string|nil
local function note_id(note)
    local id = type(note) == "table" and note.id or nil
    return (type(id) == "number" or type(id) == "string") and id or nil
end

--- The callback of a call that adds a note or draft note, giving its id, and for a draft note on no discussion the
--- stand-in for the review thread it starts.
---@param cb parley.ForgeWriteCb
---@param stand_in? boolean
---@return fun(note: any, err: string|nil, status: integer|nil, unsent: boolean|nil)
local function added_note(cb, stand_in)
    return function(note, err, status, unsent)
        if err then
            return cb(nil, err, status, unsent)
        end
        local id = note_id(note)
        if not id then
            return cb(nil, "the answer named no comment")
        end
        cb({ comment_id = id, thread_id = stand_in and Map.stand_in(id) or nil })
    end
end

--- The callback of a call whose answer only says it was done.
---@param cb parley.ForgeWriteCb
---@return fun(json: any, err: string|nil, status: integer|nil, unsent: boolean|nil)
local function done(cb)
    return function(_, err, status, unsent)
        if err then
            return cb(nil, err, status, unsent)
        end
        cb({})
    end
end

--- Adds a draft note holding `payload` and its `lines`.
---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param lines string[]
---@param payload table
---@param cb fun(note: any, err: string|nil, status: integer|nil, unsent: boolean|nil)
local function add_draft_note(conn, request, lines, payload, cb)
    payload.note = body(lines)
    Api.request(conn, "POST", draft_notes(conn, request), payload, cb)
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param draft parley.ForgeDraft
---@param opts parley.ForgeWriteOpts
---@param cb parley.ForgeWriteCb
function M.post(conn, request, draft, opts, cb)
    if opts.pending then
        local payload = { position = position(request, draft) }
        return add_draft_note(conn, request, draft.lines, payload, added_note(cb, true))
    end
    local path = merge_request(conn, request) .. "/discussions"
    local payload = { body = body(draft.lines), position = position(request, draft) }
    Api.request(conn, "POST", path, payload, function(added, err, status, unsent)
        if err then
            return cb(nil, err, status, unsent)
        elseif type(added) ~= "table" or type(added.id) ~= "string" then
            return cb(nil, "the answer named no discussion")
        end
        local note = type(added.notes) == "table" and added.notes[1] or nil
        local id = note_id(note)
        if not id then
            return cb(nil, "the answer named no comment")
        end
        cb({ thread_id = added.id, comment_id = id })
    end)
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param thread_id string
---@param lines string[]
---@param opts parley.ForgeWriteOpts
---@param cb parley.ForgeWriteCb
function M.reply(conn, request, thread_id, lines, opts, cb)
    if opts.pending then
        return add_draft_note(conn, request, lines, { in_reply_to_discussion_id = thread_id }, added_note(cb))
    end
    local path = discussion(conn, request, thread_id) .. "/notes"
    Api.request(conn, "POST", path, { body = body(lines) }, added_note(cb))
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param lines string[]
---@param opts parley.ForgeWriteOpts
---@param cb parley.ForgeWriteCb
function M.comment(conn, request, lines, opts, cb)
    if opts.pending then
        return add_draft_note(conn, request, lines, {}, added_note(cb))
    end
    Api.request(conn, "POST", merge_request(conn, request) .. "/notes", { body = body(lines) }, added_note(cb))
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param thread_id string
---@param resolved boolean
---@param cb parley.ForgeWriteCb
function M.resolve(conn, request, thread_id, resolved, cb)
    Api.request(conn, "PUT", discussion(conn, request, thread_id), { resolved = resolved }, done(cb))
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param comment_id integer|string the draft note's id
---@param lines string[]
---@param cb parley.ForgeWriteCb
function M.edit_pending(conn, request, comment_id, lines, cb)
    Api.request(conn, "PUT", draft_notes(conn, request, comment_id), { note = body(lines) }, done(cb))
end

---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param comment_id integer|string the draft note's id
---@param cb parley.ForgeWriteCb
function M.delete_pending(conn, request, comment_id, cb)
    Api.request(conn, "DELETE", draft_notes(conn, request, comment_id), nil, done(cb))
end

--- Publishes the draft notes `review.ids` names in one batch, with the summary added first as a general draft note
--- of its own, then approves for an approve. `bulk_publish`'s `note` and `reviewer_state` are never sent: GitLab
--- documents neither, and one that ignored them would answer as done while setting nothing. A GitLab before 19.7
--- ignores `ids` and publishes every draft note of the user's.
---@param conn parley.Conn
---@param request parley.ForgeRequest
---@param review parley.ForgeReview
---@param cb parley.ForgeWriteCb
function M.submit(conn, request, review, cb)
    if not vim.list_contains(M.events, review.event) then
        return vim.schedule(function()
            local what = review.event:gsub("_", " ")
            cb(nil, ("GitLab cannot %s through its API: do it on the merge request's page"):format(what), nil, true)
        end)
    end
    local ids = vim.list_extend({}, review.ids)

    local function approve()
        Api.request(conn, "POST", merge_request(conn, request) .. "/approve", nil, function(_, err, status, unsent)
            if not err then
                return cb({})
            end
            -- Not refused and maybe sent, as a 5xx or no answer: the approval may have been made.
            local refused = unsent or (status and status >= 400 and status <= 499)
            cb({ approved = false, why = err, unknown = not refused or nil })
        end)
    end

    ---@param summary_added boolean
    local function publish(summary_added)
        local path = draft_notes(conn, request) .. "/bulk_publish"
        Api.request(conn, "POST", path, { ids = ids }, function(_, err, status, unsent)
            if err then
                -- Only a publish refused or never sent certainly left the summary pending: after any other failure
                -- it may have been published with the rest.
                local refused = unsent or (status and status >= 400 and status <= 499)
                local left = summary_added and refused and "; your summary was added as a pending comment" or ""
                return cb(nil, err .. left, status, unsent)
            elseif review.event == "approve" then
                return approve()
            end
            cb({})
        end)
    end

    if not review.summary or #review.summary == 0 then
        return publish(false)
    end
    add_draft_note(conn, request, review.summary, {}, function(note, err, status, unsent)
        local refused = err and (unsent or (status and status >= 400 and status <= 499))
        if refused then
            return cb(nil, err, status, unsent)
        end
        -- An add of unknown outcome, or one whose answer names no draft note, may have left the summary pending; the
        -- publish was never sent, so the submit is given as one that never reached the forge: failed.
        local id = not err and note_id(note)
        if not id then
            local why = err or "the answer named no pending comment for the summary"
            local msg = "%s, so nothing was published; your summary may have been added as a pending comment"
            return cb(nil, msg:format(why), status, true)
        end
        table.insert(ids, id)
        publish(true)
    end)
end

return M
