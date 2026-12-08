-- Posting a draft to its forge: as a new review thread on its checked lines, as a reply in its review thread, or as a
-- general comment on the request. The only caller of a forge's `post`, `reply` and `comment`. The draft is marked
-- before anything is sent, through a write flow on its thread folder, and its folder is fetched after.
local Carry = require("parley.carry")
local Diff = require("parley.forge.diff")
local Fetch = require("parley.forge.fetch")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Util = require("parley.util")

local M = {}

--- What the post key says of a draft Claude changed since the cursor was last in it.
M.CHANGED = "Claude changed this draft: read it, then post again"

-- The commit ids a new review thread is posted at, from a request's `refs`.
local REFS = { "base_sha", "start_sha", "head_sha" }

--- One post running: the draft, where it goes, the text and mark it was started with, and how far it got.
---@class parley.PostJob
---@field thread parley.Thread the draft, as it was when the post started
---@field dir string
---@field id string
---@field target parley.ForgeTarget
---@field number integer the request posted to
---@field thread_id? string the review thread a reply goes to
---@field lines string[] the text to post, as it was when the post started
---@field posting parley.Posting the mark in the draft's file
---@field general? true posted as a general comment
---@field sent? true a write call was made, so it may have reached the forge
---@field outcome? "done"|"failed"|"unknown" how the write call's answer was read

---@param first integer
---@param last integer
---@return string
local function span(first, last)
    return first == last and ("line %d"):format(first) or ("lines %d-%d"):format(first, last)
end

--- `lines`, ascending, as "line 6" or "lines 3-4, 7".
---@param lines integer[]
---@return string
local function line_list(lines)
    local parts, i = {}, 1
    while i <= #lines do
        local j = i
        while j < #lines and lines[j + 1] == lines[j] + 1 do
            j = j + 1
        end
        table.insert(parts, i == j and tostring(lines[i]) or ("%d-%d"):format(lines[i], lines[j]))
        i = j + 1
    end
    return (#lines == 1 and "line " or "lines ") .. table.concat(parts, ", ")
end

--- The lines of `first..last` of `old` that are rewritten or removed in `new`, as `Carry.carry` finds a range changed.
---@return integer[]
local function changed_lines(old, new, first, last)
    local out = {}
    for _, hunk in ipairs(vim.diff(old, new, { result_type = "indices", ctxlen = 0 })) do
        local start, count = hunk[1], hunk[2]
        for line = math.max(start, first), math.min(start + count - 1, last) do
            table.insert(out, line)
        end
    end
    return out
end

--- The thread's unsent reply less its trailing blank lines.
---@param thread parley.Thread
---@return string[]
local function text(thread)
    local lines = vim.deepcopy(thread.reply or {})
    while #lines > 0 and not lines[#lines]:find("%S") do
        table.remove(lines)
    end
    return lines
end

--- The forge the thread is stamped with, when parley knows it.
---@param thread parley.Thread
---@return parley.Forge|nil
local function forge_of(thread)
    return type(thread.forge) == "table" and type(thread.forge.name) == "string" and Forge.get(thread.forge.name) or nil
end

--- Why `request` cannot take a new review thread for want of a commit id, or nil.
---@param request parley.ForgeRequest
---@param forge parley.Forge|nil
---@param ref string
---@return string|nil
local function missing_refs(request, forge, ref)
    local refs = type(request.refs) == "table" and request.refs or {}
    for _, name in ipairs(REFS) do
        if type(refs[name]) ~= "string" or refs[name] == "" then
            local msg = "%s gave no commit ids for %s, so no review thread can be placed on its lines"
            return msg:format(forge and forge.title or "the forge", ref)
        end
    end
end

--- Whether `thread` can be posted, and why not: it is a review thread with unsent text and no post started. A draft
--- Claude changed is not refused here; `M.one` refuses it.
---@param thread parley.Thread
---@return boolean, string|nil why
function M.can(thread)
    if thread.kind ~= "review" then
        return false, "this is an AI thread: only a review thread is posted"
    elseif thread.posting and thread.rt.posting then
        return false, "this draft is being posted"
    elseif thread.posting and thread.posting.general then
        local forge = forge_of(thread)
        local noun = forge and forge.noun or "request"
        return false, ("this draft may have been posted as a general comment: check the %s's page"):format(noun)
    elseif thread.posting then
        return false, "this draft may have been posted: the next fetch will tell"
    elseif not Format.has_reply(thread) then
        return false, "this review thread has no unsent text to post"
    end
    return true
end

--- How a write call's answer is read: done with no error; failed, nothing posted, when the request never reached the
--- forge or the forge refused it (a 4xx); else, a 5xx (a proxy may answer one after the forge acted), no status or no
--- answer in time, the outcome is unknown.
---@param err string|nil
---@param status integer|nil
---@param unsent boolean|nil
---@return "done"|"failed"|"unknown"
function M.outcome(err, status, unsent)
    if not err then
        return "done"
    elseif unsent or (status and status >= 400 and status <= 499) then
        return "failed"
    end
    return "unknown"
end

--- Where on the forge `thread`, a draft not posted yet, goes in `request`, whose changed files are `files`: its lines
--- carried from its own base to the file at the request's head commit (new side) or base commit (old side), read from
--- the local repo, then paired with the diff. Refuses, nil and why, a draft saved as outdated, a range that is
--- outdated, unsure or changed there, naming the lines, and a commit not in the repo; with `off_diff` true when the
--- request does not change its file.
---@param dir string
---@param thread parley.Thread
---@param request parley.ForgeRequest
---@param files parley.ForgeFileDiff[]
---@return parley.ForgeDraft|nil, string|nil err, boolean|nil off_diff
function M.locate(dir, thread, request, files)
    local forge = forge_of(thread)
    local ref = forge and forge.ref(request.number) or ("request %d"):format(request.number)
    local side, path = thread.side, thread.path
    local file = Diff.file(files, side, path)
    if not file then
        return nil, ("%s is not among the files %s changes"):format(path, ref), true
    end
    local missing = missing_refs(request, forge, ref)
    if missing then
        return nil, missing
    end
    local commit = side == "new" and request.refs.head_sha or request.refs.base_sha
    local which = side == "new" and "head" or "base"
    local theirs = Store.base_text(dir, { commit = commit, path = side == "new" and file.new_path or file.old_path })
    if not theirs then
        local msg = "the %s commit %s of %s is not in this repo (git fetch may bring it)"
        return nil, msg:format(which, commit:sub(1, 12), ref)
    end
    local lines = span(thread.first, thread.last)
    -- A save moves a draft whose lines went to where they were and bases it on the text saved, so carrying it from
    -- that base finds nothing changed: only the word it was saved with tells.
    if thread.outdated then
        local msg = "the draft on %s of %s is marked '%s': its lines are not the ones it was written on"
        return nil, msg:format(lines, path, thread.outdated)
    end
    local mine = Store.base_text(dir, thread.base)
    local placed = Carry.place(thread.base, mine, theirs, thread.first, thread.last)
    if placed.outdated == Carry.NO_COMMIT then
        local msg = "the commit the draft on %s of %s was written on is not in this repo (git fetch may bring it)"
        return nil, msg:format(lines, path)
    elseif placed.outdated == Carry.UNSURE then
        local msg = "the text the draft on %s of %s was written on is gone, so it cannot be checked against %s"
        return nil, msg:format(lines, path, ("the %s of %s"):format(which, ref))
    elseif placed.outdated then
        local verb = thread.first == thread.last and "is" or "are"
        return nil, ("%s of %s %s not in the %s of %s"):format(lines, path, verb, which, ref)
    elseif placed.changed then
        local differ = changed_lines(assert(mine), theirs, thread.first, thread.last)
        local verb = #differ == 1 and "differs" or "differ"
        local msg = "%s of %s %s from the %s of %s: the checkout differs from %s there"
        return nil, msg:format(line_list(differ), path, verb, which, ref, forge and forge.title or "the forge")
    end
    local first, first_err = Diff.pair(file, side, placed.first)
    if not first then
        return nil, first_err
    end
    local last, last_err = Diff.pair(file, side, placed.last)
    if not last then
        return nil, last_err
    end
    return {
        old_path = file.old_path,
        new_path = file.new_path,
        side = side,
        first = first,
        last = last,
        lines = thread.posting and vim.deepcopy(thread.posting.lines) or text(thread),
    }
end

--- The live draft, still holding the job's mark; else the flow is refused, nothing sent, as the draft was deleted or
--- its mark discarded while the flow waited for the forge.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@return parley.Thread
local function marked(flow, job)
    local thread = Threads.get(job.dir, job.id)
    if not (thread and vim.deep_equal(thread.posting, job.posting)) then
        flow:refuse("the draft was deleted or changed before it was sent, so nothing was posted")
    end
    return assert(thread)
end

--- Writes the job's new mark in the draft's file, or fails the flow, as nothing is sent unmarked.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param posting parley.Posting
local function mark(flow, job, posting)
    marked(flow, job)
    job.posting = posting
    local ok, err = Threads.set_posting(job.thread, posting)
    if not ok then
        flow:fail(("could not mark the draft before posting it, so nothing was posted: %s"):format(err))
    end
end

--- Calls the forge's write call `name` and reads its answer: done, the draft becomes what was posted; failed, the flow
--- fails and the draft is kept; unknown, the flow ends saying so, the mark kept.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param ref string
---@param where string|nil the lines a new review thread is posted on, as its message names them
---@param name "post"|"reply"|"comment"
---@return parley.PostJob, parley.FlowNote[]
local function write(flow, job, ref, where, name, ...)
    marked(flow, job)
    job.sent = true
    local result, err, status, unsent = flow:call(name, ...)
    job.outcome = M.outcome(err, status, unsent)
    if job.outcome == "failed" then
        flow:fail(("could not post to %s, so the draft is kept: %s"):format(ref, err), status)
    elseif job.outcome == "unknown" then
        local msg = job.general and "the draft may have been posted to %s as a general comment: %s; check its page"
            or "the draft may have been posted to %s: %s; the next fetch will tell"
        local notes = { { msg:format(ref, err), vim.log.levels.WARN } } ---@type parley.FlowNote[]
        -- The minute a fetch gives the forge to show the post runs from now, as a write call can end a minute or more
        -- after it was made.
        local thread = Threads.get(job.dir, job.id)
        if thread and vim.deep_equal(thread.posting, job.posting) then
            local posting = vim.tbl_extend("force", job.posting, { at = Format.now() })
            local ok, mark_err = Threads.set_posting(thread, posting)
            if ok then
                job.posting = posting
            else
                local why = "could not write the time the draft's post became unknown, so a fetch within a minute may "
                    .. "count it as not posted: %s"
                table.insert(notes, { why:format(mark_err), vim.log.levels.ERROR })
            end
        end
        return job, notes
    end
    result = type(result) == "table" and result or {}
    local comment = Format.comment("You", job.lines)
    comment.forge_id = result.comment_id
    local msg
    if name == "reply" then
        Threads.posted(job.thread, comment)
        msg = ("posted your reply to %s"):format(ref)
    elseif name == "post" then
        Threads.posted(job.thread, comment, { number = job.number, thread_id = result.thread_id })
        msg = ("posted a review thread on %s to %s"):format(where, ref)
    else
        -- The forge does not bring a general comment back on a line, so the draft has nothing left to show.
        Threads.delete(job.thread)
        msg = ("posted the draft as a general comment on %s: it is on its page, and its file is removed"):format(ref)
    end
    return job, { { msg, vim.log.levels.INFO } }
end

--- Asks whether to post a draft whose file the request does not change as a general comment instead, and does.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param ref string
---@param request parley.ForgeRequest
---@param thread parley.Thread
---@param why string
---@return parley.PostJob, parley.FlowNote[]
local function general(flow, job, ref, request, thread, why)
    local items = { "Post it as a general comment", "Keep it as a draft" }
    local index = flow:select(items, { prompt = ("%s: post the draft as a general comment instead?"):format(why) })
    if index ~= 1 then
        flow:stop("not posted")
    end
    local lines = { ("On `%s` %s:"):format(thread.path, span(thread.first, thread.last)), "" }
    vim.list_extend(lines, job.lines)
    job.lines, job.general = lines, true
    mark(flow, job, { lines = vim.deepcopy(lines), at = job.posting.at, general = true, number = job.number })
    return write(flow, job, ref, nil, "comment", request, lines)
end

--- The post's body: asks for the request as it is now, then posts the reply, or checks a new review thread's lines
--- against the request's diff and posts it there, or as a general comment when the request does not change its file.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@return parley.PostJob, parley.FlowNote[]
local function run(flow, job)
    flow:connect(job.target)
    local ref = job.target.forge.ref(job.number)
    local request, err, status = flow:call("request", job.number)
    if type(request) ~= "table" then
        flow:fail(("could not fetch %s to post to it: %s"):format(ref, err or "no answer"), status)
    elseif request.state ~= "open" then
        flow:refuse(("%s is %s, so nothing was posted"):format(ref, request.state))
    end
    if job.thread_id then
        return write(flow, job, ref, nil, "reply", request, job.thread_id, job.lines)
    end
    local missing = missing_refs(request, job.target.forge, ref)
    if missing then
        flow:fail(missing)
    end
    local files
    files, err, status = flow:call("diff", request)
    if type(files) ~= "table" then
        flow:fail(("could not read the diff of %s: %s"):format(ref, err or "no answer"), status)
    end
    local thread = marked(flow, job)
    -- A commit fetched since one was found missing is looked for again.
    Store.forget_commits()
    local draft, why, off_diff = M.locate(job.dir, thread, request, files)
    if off_diff then
        return general(flow, job, ref, request, thread, assert(why))
    elseif not draft then
        flow:refuse(assert(why))
    end
    ---@cast draft parley.ForgeDraft
    draft.lines = job.lines
    local paths = { draft.new_path }
    if draft.old_path ~= draft.new_path then
        table.insert(paths, draft.old_path)
    end
    if not vim.deep_equal(paths, job.posting.paths) then
        mark(flow, job, vim.tbl_extend("force", job.posting, { paths = paths }))
    end
    local where = ("%s of %s"):format(span(thread.first, thread.last), thread.path)
    return write(flow, job, ref, where, "post", request, draft)
end

--- After the post's flow: a draft nothing was sent for, or that failed, loses its mark; one whose post was done or
--- may have been is fetched, so the folder shows what the forge holds.
---@param job parley.PostJob
local function finished(job)
    if not job.sent or job.outcome == "failed" then
        local thread = Threads.get(job.dir, job.id)
        if thread and thread.posting then
            local ok, err = Threads.set_posting(thread, nil)
            if not ok then
                Util.error(("could not remove the mark of a draft that was not posted: %s"):format(err))
            end
        end
        Threads.set_post_running(job.thread, false)
        return
    end
    Threads.set_post_running(job.thread, false)
    Fetch.dir(job.dir, { after_write = true })
end

--- Posts `thread`, a review thread with unsent text: a fetched one's reply in its review thread, else as a new review
--- thread on its lines, or, when the request does not change its file and the user says so, as a general comment. The
--- target is the forge of the checkout at `opts.toplevel`, else of the thread folder's request; the folder's request
--- must have been fetched. What is typed is taken first. The draft's file is marked with the text to post before
--- anything is sent, and stamped with the forge when it is not; a draft the mark cannot be written for is not posted.
--- A draft Claude changed is refused, also when writing the mark brings in Claude's change; one deleted, or whose mark
--- is discarded, before its write call is not sent. Says what it did.
---@param thread parley.Thread
---@param opts? { toplevel?: string }
function M.one(thread, opts)
    opts = opts or {}
    require("parley.view.thread_buf").push_all()
    Threads.flush()
    thread = Threads.get(thread.rt.dir, thread.id) or thread
    local ok, why = M.can(thread)
    if not ok then
        return Util.warn(assert(why))
    elseif thread.changed_by_claude then
        return Util.warn(M.CHANGED)
    end
    local dir = thread.rt.dir
    local target, stored = Flow.target(dir, opts.toplevel)
    if not target then
        return Util.warn(stored --[[@as string]])
    end
    local stamp = thread.forge
    if stamp and (stamp.name ~= target.forge.name or stamp.host ~= target.host or stamp.repo ~= target.repo) then
        local msg = "this draft is for %s on %s, and this checkout's is %s on %s: post it from a checkout of %s"
        return Util.warn(msg:format(stamp.repo, stamp.host, target.repo, target.host, stamp.repo))
    end
    if type(stored) ~= "table" then
        local msg = "fetch the request first: :Parley fetch"
        if Store.read_request(dir) then
            msg = ("%s: %s"):format(select(2, Flow.stored(dir, target)), msg)
        end
        return Util.warn(msg)
    end
    local thread_id = Format.is_fetched(thread) and thread.forge.thread_id or nil
    local lines = text(thread)
    local number = thread_id and thread.forge.number or stored.number
    ---@type parley.PostJob
    local job = {
        thread = thread,
        dir = dir,
        id = thread.id,
        target = target,
        number = number,
        thread_id = thread_id,
        lines = lines,
        posting = {
            lines = vim.deepcopy(lines),
            at = Format.now(),
            paths = not thread_id and { thread.path } or nil,
            number = number,
        },
    }
    if not stamp then
        thread.forge = { name = target.forge.name, host = target.host, repo = target.repo }
    end
    Threads.set_post_running(thread, true)
    local marked, err = Threads.set_posting(thread, job.posting)
    if not marked then
        thread.forge = stamp
        Threads.set_post_running(thread, false)
        return Util.error(("could not mark the draft before posting it, so nothing was posted: %s"):format(err))
    end
    -- Writing the mark takes in a change made to the file since Neovim last read it, as Claude's text from the tool.
    local now = Threads.get(dir, job.id)
    if now and (now.changed_by_claude or not vim.deep_equal(text(now), lines)) then
        local ok_unmark, unmark_err = Threads.set_posting(now, nil)
        Threads.set_post_running(now, false)
        if not ok_unmark then
            Util.error(("could not remove the mark of a draft that was not posted: %s"):format(unmark_err))
        end
        return Util.warn(M.CHANGED)
    end
    Flow.start(dir, {
        kind = "write",
        run = function(flow)
            return run(flow, job)
        end,
        done = function()
            finished(job)
        end,
    })
end

return M
