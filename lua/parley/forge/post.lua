-- Posting a draft to its forge: as a new review thread on its checked lines, as a reply in its review thread, or as a
-- general comment on the request, each to the user's pending review or as a comment for everyone; a reply that is an
-- edit of a pending comment as that comment's new text; or posting every draft of a thread folder, after listing them
-- and, as comments, asking. The only caller of a forge's `post`, `reply`, `comment` and `edit_pending`. A draft is
-- marked before anything is sent, through a write flow on its thread folder, and the folder is fetched after.
local Apply = require("parley.forge.apply")
local Carry = require("parley.carry")
local Config = require("parley.config")
local Diff = require("parley.forge.diff")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Util = require("parley.util")
local Write = require("parley.forge.write")

local M = {}

--- What the post key says of a draft Claude changed since the cursor was last in it.
M.CHANGED = "Claude changed this draft: read it, then post again"

-- The commit ids a new review thread is posted at, from a request's `refs`.
local REFS = { "base_sha", "start_sha", "head_sha" }

--- One post running: the draft, where it goes, the text and mark it was started with, and how far it got.
---@class parley.PostJob: parley.WriteJob
---@field thread parley.Thread the draft, as it was when the post started
---@field id string
---@field target parley.ForgeTarget
---@field number integer the request posted to
---@field thread_id? string the review thread a reply goes to
---@field comment_id? integer|string the pending comment the reply is the new text of
---@field lines string[] the text to post, as it was when the post started
---@field posting parley.Posting the mark in the draft's file
---@field mode "pending"|"comment" the mode the post was made in, which an edit's `pending` does not tell
---@field pending? true posted to the user's pending review
---@field general? true posted as a general comment
---@field label? string what the messages call the draft, "the draft" when nil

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

--- Whether `thread` can be posted, and why not: it is a review thread with unsent text and no post started, and, unless
--- the text is an edit of its pending comment, not a pending new review thread. A draft Claude changed is not refused
--- here; `M.one` refuses it.
---@param thread parley.Thread
---@return boolean, string|nil why
function M.can(thread)
    local post = Format.post_state(thread)
    if thread.kind ~= "review" then
        return false, "this is an AI thread: only a review thread is posted"
    elseif post == "running" then
        return false, "this draft is being posted"
    elseif post == "general" and thread.posting.pending then
        return false, "this draft may have been added as a pending general comment: :Parley submit lists it if it was"
    elseif post == "general" then
        local forge = forge_of(thread)
        local noun = forge and forge.noun or "request"
        return false, ("this draft may have been posted as a general comment: check the %s's page"):format(noun)
    elseif post == "unknown" then
        return false, "this draft may have been posted: the next fetch will tell"
    elseif not Format.has_reply(thread) then
        return false, "this review thread has no unsent text to post"
    end
    local pending = not thread.editing and Write.still_pending(thread)
    if pending then
        return false, pending
    end
    return true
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
    local lines = Format.span(thread.first, thread.last)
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
        return nil, msg:format(Format.line_list(differ), path, verb, which, ref, forge and forge.title or "the forge")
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

--- The options of the job's write call: whether it goes to the pending review.
---@param job parley.PostJob
---@return parley.ForgeWriteOpts
local function write_opts(job)
    return job.pending and { pending = true } or {}
end

--- What to say when the forge no longer holds the pending comment the job's reply is the new text of (submitted, or
--- deleted on its page). While the draft still holds the job's mark, the reply is made an edit of none, so posting it
--- again adds a new comment, pending or not as the job's mode says; when the comment was a pending new review thread's,
--- the thread, which no longer holds it, is made a draft not yet posted, the word a fetch marked it gone with cleared,
--- so posting it again adds a new review thread on its lines. What posting again does is said only once that is done.
---@param job parley.PostJob
---@return string
local function gone(job)
    local title = job.target.forge.title
    local thread = Threads.get(job.dir, job.id)
    local new_thread = thread ~= nil and thread.forge ~= nil and thread.forge.pending == true
    local what = new_thread and "pending review thread" or "pending comment"
    local msg = ("your %s is no longer on %s (submitted or deleted)"):format(what, title)
    if not (holds(thread, job) and thread.editing and thread.editing.comment_id == job.comment_id) then
        return job.label and ("%s: %s"):format(job.label, msg) or msg
    end
    ---@cast thread parley.Thread
    local ok, err ---@type boolean, string|nil
    if new_thread then
        local ref = thread.forge
        local stamp = { name = ref.name, host = ref.host, repo = ref.repo }
        ok, err = Threads.make_draft(thread, stamp, Apply.gone_mark(ref.name))
    else
        ok, err = Threads.set_editing(thread, nil)
    end
    if not ok then
        msg = ("%s, and the draft could not be changed to post it again: %s"):format(msg, err)
    else
        local again = new_thread and "it is a draft again; post again to " or "post again to "
        if job.mode == "pending" then
            again = again
                .. (new_thread and "add it as a new pending review thread" or "add it as a new pending comment")
        else
            again = again .. (new_thread and "post it as a new review thread" or "post it as a new comment")
        end
        msg = ("%s: %s"):format(msg, again)
    end
    return job.label and ("%s: %s"):format(job.label, msg) or msg
end

--- What to say of the job's write whose outcome is unknown, `err` being why, the draft called `what`.
---@param job parley.PostJob
---@param what string
---@param ref string
---@param err string
---@return string
local function unknown(job, what, ref, err)
    if job.comment_id then
        local msg = "%s may have been saved to your pending comment on %s: %s; the next fetch will tell"
        return msg:format(what, ref, err)
    end
    local where = job.pending and ("may have been added to your pending review on %s"):format(ref)
        or ("may have been posted to %s"):format(ref)
    if job.general and job.pending then
        return ("%s %s as a general comment: %s; :Parley submit lists it if it was"):format(what, where, err)
    elseif job.general then
        return ("%s %s as a general comment: %s; check its page"):format(what, where, err)
    end
    return ("%s %s: %s; the next fetch will tell"):format(what, where, err)
end

--- Calls the forge's write call `name` and reads its answer: done, the draft becomes what was posted; failed, the flow
--- fails and the draft is kept, an edit of a pending comment the forge no longer holds made an edit of none, or, when
--- the comment was a pending new review thread's, the thread made a draft again (`gone`); unknown,
--- the flow ends saying so, the mark kept. The mark's `at` is rewritten just before the call, so the minute a fetch
--- gives the forge to show the post runs from its send, not from the key press or post all's yes, after which a post
--- may wait behind another write.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param ref string
---@param where string|nil the lines a new review thread is posted on, as its message names them
---@param name "post"|"reply"|"comment"|"edit_pending"
---@return parley.PostJob, parley.FlowNote[]
local function write(flow, job, ref, where, name, ...)
    mark(flow, job, vim.tbl_extend("force", job.posting, { at = Format.now() }))
    job.sent = true
    local result, err, status, unsent = flow:call(name, ...)
    job.outcome = Write.outcome(err, status, unsent)
    local what = job.label or "the draft"
    if job.outcome == "failed" then
        if name == "edit_pending" and status == 404 then
            flow:fail(gone(job), status)
        end
        flow:fail(("could not post to %s, so %s is kept: %s"):format(ref, what, err), status)
    elseif job.outcome == "unknown" then
        local notes = { { unknown(job, what, ref, err), vim.log.levels.WARN } } ---@type parley.FlowNote[]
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
    comment.forge_id = name == "edit_pending" and job.comment_id or result.comment_id
    comment.pending = job.pending
    local msg
    if name == "edit_pending" then
        Threads.posted(job.thread, comment, job.posting)
        msg = ("updated your pending comment on %s"):format(ref)
    elseif name == "reply" then
        Threads.posted(job.thread, comment, job.posting)
        msg = (job.pending and "added your pending reply to %s" or "posted your reply to %s"):format(ref)
    elseif name == "post" then
        -- A pending new review thread's id may be a stand-in until the review is submitted, so nothing is written to
        -- it but an edit of its comment; the fetch after takes what the forge says of it.
        local stamp = { number = job.number, thread_id = result.thread_id, pending = job.pending }
        Threads.posted(job.thread, comment, job.posting, stamp)
        msg = job.pending and "added a pending review thread on %s to %s: submit with :Parley submit"
            or "posted a review thread on %s to %s"
        msg = msg:format(where, ref)
    else
        -- The forge does not bring a general comment back on a line, so the draft has nothing left to show.
        Threads.delete(job.thread)
        msg = "posted the draft as a general comment on %s: it is on its page, and its file is removed"
        if job.pending then
            msg = "added the draft as a pending general comment on %s: submit with :Parley submit; its file is removed"
        end
        msg = msg:format(ref)
    end
    return job, { { msg, vim.log.levels.INFO } }
end

--- Asks whether to post a draft whose file the request does not change as a general comment instead, and does: to the
--- pending review when the job's is and the forge can hold a general comment pending, else as a comment for everyone,
--- which the question says of a pending job's.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param ref string
---@param request parley.ForgeRequest
---@param thread parley.Thread
---@param why string
---@return parley.PostJob, parley.FlowNote[]
local function general(flow, job, ref, request, thread, why)
    local forge = job.target.forge
    local pending = job.pending and forge.pending_general and true or nil
    local items = { "Post it as a general comment", "Keep it as a draft" }
    local prompt = ("%s: post the draft as a general comment instead?"):format(why)
    if pending then
        items[1] = "Add it as a pending general comment"
        prompt = ("%s: add the draft to your pending review as a general comment instead?"):format(why)
    elseif job.pending then
        local msg = "%s: post the draft as a general comment instead? %s cannot hold one pending, so it is posted at "
            .. "once, for everyone"
        prompt = msg:format(why, forge.title)
    end
    local index = flow:select(items, { prompt = prompt })
    if index ~= 1 then
        flow:stop("not posted")
    end
    local lines = { ("On `%s` %s:"):format(thread.path, Format.span(thread.first, thread.last)), "" }
    vim.list_extend(lines, job.lines)
    job.lines, job.general, job.pending = lines, true, pending
    local posting = { lines = vim.deepcopy(lines), at = job.posting.at, general = true, number = job.number }
    posting.pending = pending
    mark(flow, job, posting)
    return write(flow, job, ref, nil, "comment", request, lines, write_opts(job))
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
    local where = ("%s of %s"):format(Format.span(thread.first, thread.last), thread.path)
    return write(flow, job, ref, where, "post", request, draft, write_opts(job))
end

--- Posts the job's reply in its review thread, or, when it is the new text of a pending comment, saves it to that
--- comment.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@param ref string
---@param request parley.ForgeRequest
---@return parley.PostJob, parley.FlowNote[]
local function reply(flow, job, ref, request)
    if job.comment_id ~= nil then
        return write(flow, job, ref, nil, "edit_pending", request, job.comment_id, job.lines)
    end
    return write(flow, job, ref, nil, "reply", request, job.thread_id, job.lines, write_opts(job))
end

--- The post's body: asks for the request as it is now, then posts the reply, or checks a new review thread's lines
--- against the request's diff and posts it there, or as a general comment when the request does not change its file.
---@async
---@param flow parley.ForgeFlow
---@param job parley.PostJob
---@return parley.PostJob, parley.FlowNote[]
local function run(flow, job)
    local request, ref = Write.open_request(flow, job.target, job.number, "posted", "post to it")
    if job.thread_id then
        return reply(flow, job, ref, request)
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
    if thread.posting and not Write.reached(job) then
        unmark(thread)
    end
    Threads.set_post_running(job.thread, false)
end

--- After the post's flow: the job is ended, and the folder fetched when its post was done or may have been.
---@param job parley.PostJob
local function finished(job)
    close(job)
    Write.fetch_after(job.dir, { job })
end

--- A post of `thread`, the live draft, to request `number` on `target`, in `mode`, with the mark it starts with: its
--- text as it is now. A reply that is an edit of a pending comment goes to that comment, in either mode, as an edit
--- reaches no one.
---@param thread parley.Thread
---@param target parley.ForgeTarget
---@param number integer
---@param mode "pending"|"comment"
---@return parley.PostJob
local function new_job(thread, target, number, mode)
    local thread_id = Format.is_fetched(thread) and thread.forge.thread_id or nil
    local comment_id = thread_id and thread.editing and thread.editing.comment_id or nil
    local pending = (mode == "pending" or comment_id ~= nil) and true or nil
    local lines = text(thread)
    ---@type parley.PostJob
    return {
        thread = thread,
        dir = thread.rt.dir,
        id = thread.id,
        target = target,
        number = number,
        thread_id = thread_id,
        comment_id = comment_id,
        lines = lines,
        mode = mode,
        pending = pending,
        posting = {
            lines = vim.deepcopy(lines),
            at = Format.now(),
            paths = not thread_id and { thread.path } or nil,
            number = number,
            pending = pending,
            comment_id = comment_id,
        },
    }
end

--- The mode a post is in, `opts.mode` or else `forge.post`'s; nil and why when it is neither "pending" nor
--- "comment", so a mode mistyped posts nothing.
---@param opts { mode?: string }
---@return "pending"|"comment"|nil, string|nil why
local function mode_of(opts)
    local mode = opts.mode or Config.forge.post
    if mode ~= "pending" and mode ~= "comment" then
        return nil, ('a post goes "pending" or as a "comment", not %s'):format(vim.inspect(mode))
    end
    return mode
end

--- Marks the job's draft as being posted, in its file and in memory, stamping it with the forge when it is not. Nil;
--- or, with the draft left unmarked, what happened and why: "unmarked" when the mark could not be written, "changed"
--- when writing it took in a change Claude made.
---@param job parley.PostJob
---@return "unmarked"|"changed"|nil failed, string|nil why
local function begin(job)
    local thread = job.thread
    local stamp ---@type parley.ForgeRef|nil
    if not thread.forge then
        stamp = { name = job.target.forge.name, host = job.target.host, repo = job.target.repo }
    end
    Threads.set_post_running(thread, true)
    local ok, err = Threads.set_posting(thread, job.posting, stamp)
    if not ok then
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
--- thread on its lines, or, when the request does not change its file and the user says so, as a general comment;
--- each to the user's pending review when `opts.mode`, else `forge.post`, is "pending", or as a comment for everyone
--- when it is "comment". A reply that is an edit of a pending comment is saved to that comment. The target is the
--- forge of the checkout at `opts.toplevel`, else of the thread folder's request; the folder's request must have been
--- fetched. What is typed is taken first. The draft's file is marked with the text to post before anything is sent,
--- and stamped with the forge when it is not; a draft the mark cannot be written for is not posted. A draft Claude
--- changed is refused, also when writing the mark brings in Claude's change; one deleted, or whose mark is discarded,
--- before its write call is not sent. Says what it did.
---@param thread parley.Thread
---@param opts? { toplevel?: string, mode?: "pending"|"comment" }
function M.one(thread, opts)
    opts = opts or {}
    local mode, bad = mode_of(opts)
    if not mode then
        return Util.error(assert(bad))
    end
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
    local target, number, why_none = Write.target(dir, { toplevel = opts.toplevel, thread = thread, fetched = true })
    if not target then
        return Util.warn(assert(why_none))
    end
    ---@cast number integer
    local job = new_job(thread, target, number, mode)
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
---@field mode "pending"|"comment" where the drafts go
---@field count? integer the drafts listed, once the user said yes to them or, in pending mode, once listed
---@field jobs parley.PostJob[]
---@field left parley.LeftOut[] those left out after the yes, or, in pending mode, after the list was made
---@field unlisted parley.LeftOut[] in pending mode, those the list left out, which no question showed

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
    return ("  %s %s: %s"):format(thread.path, Format.span(thread.first, thread.last), what)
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
    local other = Write.foreign(thread, state.target)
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
--- to post and those left out and, in comment mode, asks, as only then do they reach anyone; then marks each listed
--- draft, and posts them in order, each mark's time rewritten just before its send, leaving out one Claude changed,
--- deleted or unmarked, or failing the line check by then. A failure or an unknown outcome stops it.
---@async
---@param flow parley.ForgeFlow
---@param state parley.PostAll
---@return nil, parley.FlowNote[]|nil
local function run_all(flow, state)
    local request, ref = Write.open_request(flow, state.target, state.number, "posted", "post to it")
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
    if state.mode == "comment" then
        local prompt = #listed == 1 and ("Post the draft listed to %s?"):format(ref)
            or ("Post the %d drafts listed to %s?"):format(#listed, ref)
        -- The list is in the question, which waits for the answer, so it stays in view until then.
        if not Util.ask(("%s\n%s"):format(list_text(ref, listed, left), prompt)) then
            flow:stop("not posted")
        end
    else
        state.unlisted = left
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
            local job = new_job(thread, state.target, state.number, state.mode)
            local noun = job.comment_id ~= nil and "edit" or job.thread_id and "reply" or "draft"
            job.label = ("the %s on %s of %s"):format(noun, Format.span(thread.first, thread.last), thread.path)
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
                notes = select(2, reply(flow, job, ref, request))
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
        if state.mode == "pending" then
            local comments = count == 1 and "comment" or "comments"
            msg = posted == count and ("added %d pending %s to %s"):format(posted, comments, state.ref)
                or ("added %d of the %d %s as pending comments to %s"):format(posted, count, noun, state.ref)
        end
        local waiting = count - posted - stopped - #state.left
        if waiting > 0 then
            msg = msg
                .. (
                    waiting == 1 and ": post all stopped, and the 1 draft not reached stays a draft"
                    or (": post all stopped, and the %d drafts not reached stay drafts"):format(waiting)
                )
        end
        local left = vim.list_extend(vim.list_extend({}, state.unlisted), state.left)
        table.sort(left, function(a, b)
            return before(a.thread, b.thread)
        end)
        if #left > 0 then
            local lines = { msg .. "; left out:" }
            for _, item in ipairs(left) do
                table.insert(lines, entry(item.thread, item.why))
            end
            msg = table.concat(lines, "\n")
        end
        local all = posted == count and #state.unlisted == 0
        Util.notify(msg, all and vim.log.levels.INFO or vim.log.levels.WARN)
    end
    Write.fetch_after(state.dir, state.jobs)
end

--- Posts every review thread of thread folder `dir` with unsent text, open in a buffer or not, in path then line
--- order, each as `M.one` would but in one write flow, so with one request and one diff, and with no general comment.
--- Leaves out, with why, a draft changed by Claude; being posted or may have been; stamped for another forge, host or
--- repo; a reply in a review thread of another request or in a pending new one; a new review thread when the forge
--- gave no commit ids; on a file the request does not change; failing the line check. As comments, it lists the
--- drafts to post and those left out, and asks first; to the pending review, which reaches no one, it does not ask,
--- and says what it left out when done. A failure or an unknown outcome stops it, the drafts not reached left as they
--- were; one fetch follows. The mode and the target are as `M.one`'s.
---@param dir string
---@param opts? { toplevel?: string, mode?: "pending"|"comment" }
function M.all(dir, opts)
    opts = opts or {}
    local mode, bad = mode_of(opts)
    if not mode then
        return Util.error(assert(bad))
    end
    require("parley.view.thread_buf").push_all()
    Threads.flush()
    if #drafts(dir) == 0 then
        return Util.notify("no review draft in this thread folder has text to post")
    end
    local target, number, why = Write.target(dir, { toplevel = opts.toplevel })
    if not target then
        return Util.warn(assert(why))
    end
    ---@cast number integer
    ---@type parley.PostAll
    local state = {
        dir = dir,
        target = target,
        number = number,
        ref = target.forge.ref(number),
        mode = mode,
        jobs = {},
        left = {},
        unlisted = {},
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
