-- Posting a draft to its forge: as a new review thread on its checked lines, as a reply in its review thread, or as a
-- general comment on the request; or posting every draft of a thread folder, after listing them and asking. The only
-- caller of a forge's `post`, `reply` and `comment`. A draft is marked before anything is sent, through a write flow
-- on its thread folder, and the folder is fetched after.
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
---@field label? string what the messages call the draft, "the draft" when nil
---@field sent? true a write call was made, so it may have reached the forge
---@field outcome? "done"|"failed"|"unknown" how the write call's answer was read

--- Lines `first..last`, as "line 6" or "lines 3-4".
---@param first integer
---@param last integer
---@return string
local function span(first, last)
    return first == last and ("line %d"):format(first) or ("lines %d-%d"):format(first, last)
end
M.span = span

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
--- the local repo, then paired with the diff. Refuses, nil and why, a draft saved as outdated (before anything else), a
--- range that is outdated, unsure, changed or of another size there, naming the lines, and a commit not in the repo;
--- with `off_diff` true when the request does not change its file.
---@param dir string
---@param thread parley.Thread
---@param request parley.ForgeRequest
---@param files parley.ForgeFileDiff[]
---@return parley.ForgeDraft|nil, string|nil err, boolean|nil off_diff
function M.locate(dir, thread, request, files)
    local forge = forge_of(thread)
    local ref = forge and forge.ref(request.number) or ("request %d"):format(request.number)
    local side, path = thread.side, thread.path
    local lines = span(thread.first, thread.last)
    -- A save moves a draft whose lines went to where they were and bases it on the text saved, so carrying it from
    -- that base finds nothing changed: only the word it was saved with tells. Checked first, so such a draft is
    -- never offered as a general comment on lines it is known not to be on.
    if thread.outdated then
        local msg = "the draft on %s of %s is marked '%s': its lines are not the ones it was written on"
        return nil, msg:format(lines, path, thread.outdated)
    end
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
    elseif placed.last - placed.first ~= thread.last - thread.first then
        -- Lines only added between the range's ends leave every line of it unchanged, but the range grows.
        local how = placed.last - placed.first > thread.last - thread.first and "added" or "removed"
        local msg = "lines were %s inside %s of %s in the %s of %s: the checkout differs from %s there"
        return nil, msg:format(how, lines, path, which, ref, forge and forge.title or "the forge")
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

--- Whether `thread`, the live draft or nil, holds the mark `job` wrote. Only the job that wrote a mark may act on it:
--- once it is discarded, and maybe written again by a later post, it is not this job's.
---@param thread parley.Thread|nil
---@param job parley.PostJob
---@return boolean
local function holds(thread, job)
    return thread ~= nil and vim.deep_equal(thread.posting, job.posting)
end

--- Removes the mark of `thread`, a draft that was not posted, saying so when it cannot be written.
---@param thread parley.Thread
local function unmark(thread)
    local ok, err = Threads.set_posting(thread, nil)
    if not ok then
        Util.error(("could not remove the mark of a draft that was not posted: %s"):format(err))
    end
end

--- Whether `job`'s write call may have reached the forge: it was made, and its answer was not read as failed.
---@param job parley.PostJob|parley.ResolveJob
---@return boolean
local function reached(job)
    return job.sent == true and job.outcome ~= "failed"
end

--- After a write flow on thread folder `dir`: fetches the folder when any of `jobs` may have reached the forge, so it
--- shows what the forge holds.
---@param dir string
---@param jobs (parley.PostJob|parley.ResolveJob)[]
function M.fetch_after(dir, jobs)
    if vim.iter(jobs):any(reached) then
        Fetch.dir(dir, { after_write = true })
    end
end

--- The live draft, still holding the job's mark; else the flow is refused, nothing sent, as the draft was deleted or
--- its mark discarded while the flow waited for the forge.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@return parley.Thread
local function marked(flow, job)
    local thread = Threads.get(job.dir, job.id)
    if not holds(thread, job) then
        flow:refuse("the draft was deleted or changed before it was sent, so nothing was posted")
    end
    return assert(thread)
end

--- Writes the job's new mark in the draft's file, or fails the flow, as nothing is sent unmarked. The job holds the
--- new mark only once it is written.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param posting parley.Posting
local function mark(flow, job, posting)
    marked(flow, job)
    local ok, err = Threads.set_posting(job.thread, posting)
    if not ok then
        -- A labelled job is one of post all's, which may have posted others before it.
        local result = job.label and "it was not posted" or "nothing was posted"
        flow:fail(("could not mark %s before posting it, so %s: %s"):format(job.label or "the draft", result, err))
    end
    job.posting = posting
end

--- Calls the forge's write call `name` and reads its answer: done, the draft becomes what was posted; failed, the flow
--- fails and the draft is kept; unknown, the flow ends saying so, the mark kept. The mark's `at` is rewritten just
--- before the call, so the minute a fetch gives the forge to show the post runs from its send, not from the key press
--- or post all's yes, after which a post may wait behind another write.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param ref string
---@param where string|nil the lines a new review thread is posted on, as its message names them
---@param name "post"|"reply"|"comment"
---@return parley.PostJob, parley.FlowNote[]
local function write(flow, job, ref, where, name, ...)
    mark(flow, job, vim.tbl_extend("force", job.posting, { at = Format.now() }))
    job.sent = true
    local result, err, status, unsent = flow:call(name, ...)
    job.outcome = M.outcome(err, status, unsent)
    local what = job.label or "the draft"
    if job.outcome == "failed" then
        flow:fail(("could not post to %s, so %s is kept: %s"):format(ref, what, err), status)
    elseif job.outcome == "unknown" then
        local msg = job.general and "%s may have been posted to %s as a general comment: %s; check its page"
            or "%s may have been posted to %s: %s; the next fetch will tell"
        local notes = { { msg:format(what, ref, err), vim.log.levels.WARN } } ---@type parley.FlowNote[]
        -- The minute a fetch gives the forge to show the post runs from now, as a write call can end a minute or more
        -- after it was made.
        local thread = Threads.get(job.dir, job.id)
        if holds(thread, job) then
            ---@cast thread parley.Thread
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
        Threads.posted(job.thread, comment, job.posting)
        msg = ("posted your reply to %s"):format(ref)
    elseif name == "post" then
        Threads.posted(job.thread, comment, job.posting, { number = job.number, thread_id = result.thread_id })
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

--- Connects to `target` and asks for request `number` as it is now, or fails saying it could not, to do `purpose`.
---@async
---@param flow parley.ForgeFlow
---@param target parley.ForgeTarget
---@param number integer
---@param purpose string what the request is asked for, as "post to it"
---@return parley.ForgeRequest, string ref
function M.request(flow, target, number, purpose)
    flow:connect(target)
    local ref = target.forge.ref(number)
    local request, err, status = flow:call("request", number)
    if type(request) ~= "table" then
        flow:fail(("could not fetch %s to %s: %s"):format(ref, purpose, err or "no answer"), status)
    end
    return request, ref
end

--- Connects to `target` and asks for request `number` as it is now; fails or refuses unless it is open.
---@async
---@param flow parley.ForgeFlow
---@param target parley.ForgeTarget
---@param number integer
---@return parley.ForgeRequest, string ref
local function open_request(flow, target, number)
    local request, ref = M.request(flow, target, number, "post to it")
    if request.state ~= "open" then
        flow:refuse(("%s is %s, so nothing was posted"):format(ref, request.state))
    end
    return request, ref
end

--- The files `request` changes, as the forge gives them, or the flow fails. A commit fetched since one was found
--- missing is looked for again after.
---@async
---@param flow parley.ForgeFlow
---@param request parley.ForgeRequest
---@param ref string
---@return parley.ForgeFileDiff[]
local function diff_of(flow, request, ref)
    local files, err, status = flow:call("diff", request)
    if type(files) ~= "table" then
        flow:fail(("could not read the diff of %s: %s"):format(ref, err or "no answer"), status)
    end
    Store.forget_commits()
    return files
end

--- Posts the job's draft `thread` as a new review thread at `draft`, where `M.locate` found it, first writing in its
--- mark the paths it is sent at.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param ref string
---@param request parley.ForgeRequest
---@param thread parley.Thread
---@param draft parley.ForgeDraft
---@return parley.PostJob, parley.FlowNote[]
local function post_new(flow, job, ref, request, thread, draft)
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

--- The post's body: asks for the request as it is now, then posts the reply, or checks a new review thread's lines
--- against the request's diff and posts it there, or as a general comment when the request does not change its file.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@return parley.PostJob, parley.FlowNote[]
local function run(flow, job)
    local request, ref = open_request(flow, job.target, job.number)
    if job.thread_id then
        return write(flow, job, ref, nil, "reply", request, job.thread_id, job.lines)
    end
    local missing = missing_refs(request, job.target.forge, ref)
    if missing then
        flow:fail(missing)
    end
    local files = diff_of(flow, request, ref)
    local thread = marked(flow, job)
    local draft, why, off_diff = M.locate(job.dir, thread, request, files)
    if off_diff then
        return general(flow, job, ref, request, thread, assert(why))
    elseif not draft then
        flow:refuse(assert(why))
    end
    ---@cast draft parley.ForgeDraft
    return post_new(flow, job, ref, request, thread, draft)
end

--- Ends `job` once its flow has: a draft nothing was sent for, or whose post failed, loses its mark, and its post no
--- longer runs. A draft whose mark was discarded and then marked again by a later post is that post's: its mark and
--- running post are left alone.
---@param job parley.PostJob
local function close(job)
    local thread = Threads.get(job.dir, job.id)
    if not (thread and (thread.posting == nil or holds(thread, job))) then
        return
    end
    ---@cast thread parley.Thread
    if thread.posting and not reached(job) then
        unmark(thread)
    end
    Threads.set_post_running(job.thread, false)
end

--- After the post's flow: the job is ended, and the folder fetched when its post was done or may have been.
---@param job parley.PostJob
local function finished(job)
    close(job)
    M.fetch_after(job.dir, { job })
end

--- Why `thread`, stamped with a forge, is not for `target`'s forge, host and repo, or nil. The message calls the thread
--- `what`, "draft" when nil, and says to `verb` it, "post" when nil, from a checkout of its own repo.
---@param thread parley.Thread
---@param target parley.ForgeTarget
---@param what? string
---@param verb? string
---@return string|nil
function M.foreign(thread, target, what, verb)
    local stamp = thread.forge
    if stamp and (stamp.name ~= target.forge.name or stamp.host ~= target.host or stamp.repo ~= target.repo) then
        local msg = "this %s is for %s on %s, and this checkout's is %s on %s: %s it from a checkout of %s"
        return msg:format(what or "draft", stamp.repo, stamp.host, target.repo, target.host, verb or "post", stamp.repo)
    end
end

--- What to say when thread folder `dir` holds no request fetched from `target`.
---@param dir string
---@param target parley.ForgeTarget
---@return string
local function unfetched(dir, target)
    local msg = "fetch the request first: :Parley fetch"
    if Store.read_request(dir) then
        msg = ("%s: %s"):format(select(2, Flow.stored(dir, target)), msg)
    end
    return msg
end

--- A post of `thread`, the live draft, to request `number` on `target`, with the mark it starts with: its text as it
--- is now.
---@param thread parley.Thread
---@param target parley.ForgeTarget
---@param number integer
---@return parley.PostJob
local function new_job(thread, target, number)
    local thread_id = Format.is_fetched(thread) and thread.forge.thread_id or nil
    local lines = text(thread)
    ---@type parley.PostJob
    return {
        thread = thread,
        dir = thread.rt.dir,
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
end

--- Marks the job's draft as being posted, in its file and in memory, stamping it with the forge when it is not. Nil;
--- or, with the draft left unmarked, what happened and why: "unmarked" when the mark could not be written, "changed"
--- when writing it took in a change Claude made.
---@param job parley.PostJob
---@return "unmarked"|"changed"|nil failed, string|nil why
local function begin(job)
    local thread = job.thread
    local stamp = thread.forge
    if not stamp then
        thread.forge = { name = job.target.forge.name, host = job.target.host, repo = job.target.repo }
    end
    Threads.set_post_running(thread, true)
    local ok, err = Threads.set_posting(thread, job.posting)
    if not ok then
        thread.forge = stamp
        Threads.set_post_running(thread, false)
        local msg = "could not mark %s before posting it, so nothing was posted: %s"
        return "unmarked", msg:format(job.label or "the draft", err)
    end
    -- Writing the mark takes in a change made to the file since Neovim last read it, as Claude's text from the tool.
    local now = Threads.get(job.dir, job.id)
    if now and (now.changed_by_claude or not vim.deep_equal(text(now), job.lines)) then
        unmark(now)
        Threads.set_post_running(now, false)
        return "changed", M.CHANGED
    end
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
    local other = M.foreign(thread, target)
    if other then
        return Util.warn(other)
    elseif type(stored) ~= "table" then
        return Util.warn(unfetched(dir, target))
    end
    local job = new_job(thread, target, Format.is_fetched(thread) and thread.forge.number or stored.number)
    local failed, why_not = begin(job)
    if failed == "unmarked" then
        return Util.error(assert(why_not))
    elseif failed then
        return Util.warn(assert(why_not))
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

--- One post all: the thread folder and its request, the drafts said yes to, the posts started for them in order, and
--- those left out after the yes.
---@class parley.PostAll
---@field dir string
---@field target parley.ForgeTarget
---@field number integer the request posted to
---@field ref string the request, as messages name it
---@field count? integer the drafts listed, once the user said yes to them
---@field jobs parley.PostJob[]
---@field left parley.LeftOut[]

--- A draft post all leaves out, and why.
---@class parley.LeftOut
---@field thread parley.Thread
---@field why string

--- A draft post all lists, with the text it is listed with.
---@class parley.Listed
---@field thread parley.Thread
---@field lines string[]

--- A line of post all's lists: where `thread` is, then `what`.
---@param thread parley.Thread
---@param what string
---@return string
local function entry(thread, what)
    return ("  %s %s: %s"):format(thread.path, span(thread.first, thread.last), what)
end

--- Whether thread `a` comes before `b` in path then line order.
---@param a parley.Thread
---@param b parley.Thread
---@return boolean
local function before(a, b)
    if a.path ~= b.path then
        return a.path < b.path
    elseif a.first ~= b.first then
        return a.first < b.first
    elseif a.last ~= b.last then
        return a.last < b.last
    end
    return a.id < b.id
end

--- Each review thread of folder `dir` with unsent text, in path then line order.
---@param dir string
---@return parley.Thread[]
local function drafts(dir)
    local list = vim.tbl_filter(function(thread)
        return thread.kind == "review" and Format.has_reply(thread)
    end, Threads.all(dir))
    table.sort(list, before)
    return list
end

--- Why post all leaves `thread` out without asking the forge, or nil.
---@param thread parley.Thread
---@param state parley.PostAll
---@return string|nil
local function left_out(thread, state)
    local ok, why = M.can(thread)
    if not ok then
        return why
    elseif thread.changed_by_claude then
        return M.CHANGED
    end
    local other = M.foreign(thread, state.target)
    if other then
        return other
    elseif Format.is_fetched(thread) and thread.forge.number ~= state.number then
        return ("its review thread is not on %s"):format(state.ref)
    end
end

--- The drafts of the folder post all may post, and those it leaves out without asking the forge, with why.
---@param state parley.PostAll
---@return parley.Thread[] candidates, parley.LeftOut[] left
local function gather(state)
    local candidates, left = {}, {}
    for _, thread in ipairs(drafts(state.dir)) do
        local why = left_out(thread, state)
        if why then
            table.insert(left, { thread = thread, why = why })
        else
            table.insert(candidates, thread)
        end
    end
    return candidates, left
end

--- The list post all shows: each draft to post with its first line, then each left out with why.
---@param ref string
---@param listed parley.Listed[]
---@param left parley.LeftOut[]
---@return string
local function list_text(ref, listed, left)
    local lines = {}
    if #listed == 0 then
        lines[1] = ("nothing to post to %s%s"):format(ref, #left > 0 and "; left out:" or "")
    else
        lines[1] = ("%d %s to post to %s:"):format(#listed, #listed == 1 and "draft" or "drafts", ref)
        for _, item in ipairs(listed) do
            local first = vim.iter(item.lines):find(function(line)
                return line:find("%S") ~= nil
            end)
            table.insert(lines, entry(item.thread, vim.trim(first)))
        end
        if #left > 0 then
            table.insert(lines, "left out:")
        end
    end
    for _, item in ipairs(left) do
        table.insert(lines, entry(item.thread, item.why))
    end
    return table.concat(lines, "\n")
end

--- Post all's body: asks for the request, and for its diff when a new review thread is to be posted; lists the drafts
--- to post and those left out, and asks; on yes, marks each listed draft, then posts them in order, each mark's time
--- rewritten just before its send, leaving out one Claude changed, deleted or unmarked, or failing the line check by
--- then. A failure or an unknown outcome stops it.
---@async
---@param flow parley.ForgeFlow
---@param state parley.PostAll
---@return nil, parley.FlowNote[]|nil
local function run_all(flow, state)
    local request, ref = open_request(flow, state.target, state.number)
    local candidates, left = gather(state)
    local files, missing ---@type parley.ForgeFileDiff[]|nil, string|nil
    local new = vim.iter(candidates):any(function(thread)
        return not Format.is_fetched(thread)
    end)
    if new then
        missing = missing_refs(request, state.target.forge, ref)
        if not missing then
            files = diff_of(flow, request, ref)
            -- The drafts as they are once the diff came.
            candidates, left = gather(state)
        end
    end
    local listed = {} ---@type parley.Listed[]
    for _, thread in ipairs(candidates) do
        local why = nil ---@type string|nil
        if not Format.is_fetched(thread) then
            why = missing or select(2, M.locate(state.dir, thread, request, assert(files)))
        end
        if why then
            table.insert(left, { thread = thread, why = why })
        else
            table.insert(listed, { thread = thread, lines = text(thread) })
        end
    end
    table.sort(left, function(a, b)
        return before(a.thread, b.thread)
    end)
    if #listed == 0 then
        flow:refuse(list_text(ref, listed, left))
    end
    local prompt = #listed == 1 and ("Post the draft listed to %s?"):format(ref)
        or ("Post the %d drafts listed to %s?"):format(#listed, ref)
    -- The list is in the question, which waits for the answer, so it stays in view until then.
    if not Util.ask(("%s\n%s"):format(list_text(ref, listed, left), prompt)) then
        flow:stop("not posted")
    end
    state.count = #listed
    for _, item in ipairs(listed) do
        local thread = Threads.get(state.dir, item.thread.id)
        local why = not thread and "it was deleted after it was listed" or left_out(thread, state)
        if not why and not vim.deep_equal(text(thread), item.lines) then
            why = "its text changed after it was listed"
        end
        if not why then
            ---@cast thread parley.Thread
            local job = new_job(thread, state.target, state.number)
            local noun = job.thread_id and "reply" or "draft"
            job.label = ("the %s on %s of %s"):format(noun, span(thread.first, thread.last), thread.path)
            local failed, msg = begin(job)
            if failed == "unmarked" then
                flow:fail(assert(msg))
            elseif failed then
                why = msg
            else
                table.insert(state.jobs, job)
            end
        end
        if why then
            table.insert(state.left, { thread = thread or item.thread, why = why })
        end
    end
    for _, job in ipairs(state.jobs) do
        local thread = Threads.get(job.dir, job.id)
        local why, draft = nil, nil ---@type string|nil, parley.ForgeDraft|nil
        if not holds(thread, job) then
            why = "it was deleted or its mark removed before it was sent"
        elseif thread.changed_by_claude then
            why = M.CHANGED
        elseif not job.thread_id then
            draft, why = M.locate(state.dir, thread, request, assert(files))
        end
        if why then
            table.insert(state.left, { thread = thread or job.thread, why = why })
        else
            ---@cast thread parley.Thread
            local notes ---@type parley.FlowNote[]
            if job.thread_id then
                notes = select(2, write(flow, job, ref, nil, "reply", request, job.thread_id, job.lines))
            else
                notes = select(2, post_new(flow, job, ref, request, thread, assert(draft)))
            end
            -- What a done post says is said once, after the run, for all of them.
            if job.outcome == "unknown" then
                return nil, notes
            end
        end
    end
end

--- After post all's flow: each job is ended, what it posted and what it did not is said once, and one fetch follows
--- when any post was done or may have been.
---@param state parley.PostAll
local function finished_all(state)
    local posted, stopped = 0, 0
    for _, job in ipairs(state.jobs) do
        close(job)
        if job.outcome == "done" then
            posted = posted + 1
        elseif job.sent then
            stopped = stopped + 1
        end
    end
    local count = state.count
    if count then
        local noun = count == 1 and "draft" or "drafts"
        local msg = posted == count and ("posted %d %s to %s"):format(posted, noun, state.ref)
            or ("posted %d of the %d %s to %s"):format(posted, count, noun, state.ref)
        local waiting = count - posted - stopped - #state.left
        if waiting > 0 then
            msg = msg
                .. (
                    waiting == 1 and ": post all stopped, and the 1 draft not reached stays a draft"
                    or (": post all stopped, and the %d drafts not reached stay drafts"):format(waiting)
                )
        end
        if #state.left > 0 then
            local lines = { msg .. "; left out:" }
            for _, item in ipairs(state.left) do
                table.insert(lines, entry(item.thread, item.why))
            end
            msg = table.concat(lines, "\n")
        end
        Util.notify(msg, posted == count and vim.log.levels.INFO or vim.log.levels.WARN)
    end
    M.fetch_after(state.dir, state.jobs)
end

--- Posts every review thread of thread folder `dir` with unsent text, open in a buffer or not, in path then line
--- order, each as `M.one` would but in one write flow, so with one request and one diff, and with no general comment.
--- Lists the drafts to post and those left out with why (changed by Claude; being posted or may have been; stamped for
--- another forge, host or repo; a reply in a review thread of another request; a new review thread when the forge gave
--- no commit ids; on a file the request does not change; failing the line check), and asks first. A failure or an
--- unknown outcome stops it, the drafts not reached left as they were; one fetch follows. The target is as `M.one`'s.
---@param dir string
---@param opts? { toplevel?: string }
function M.all(dir, opts)
    opts = opts or {}
    require("parley.view.thread_buf").push_all()
    Threads.flush()
    if #drafts(dir) == 0 then
        return Util.notify("no review draft in this thread folder has text to post")
    end
    local target, stored = Flow.target(dir, opts.toplevel)
    if not target then
        return Util.warn(stored --[[@as string]])
    elseif type(stored) ~= "table" then
        return Util.warn(unfetched(dir, target))
    end
    ---@type parley.PostAll
    local state = {
        dir = dir,
        target = target,
        number = stored.number,
        ref = target.forge.ref(stored.number),
        jobs = {},
        left = {},
    }
    local candidates, left = gather(state)
    if #candidates == 0 then
        return Util.warn(list_text(state.ref, {}, left))
    end
    Flow.start(dir, {
        kind = "write",
        run = function(flow)
            return run_all(flow, state)
        end,
        done = function()
            finished_all(state)
        end,
    })
end

return M
