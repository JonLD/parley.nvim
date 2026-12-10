-- Submitting the user's pending review of a thread folder's request, as snacks' `gh_submit_review` does: after a fetch
-- of the folder, so a post of unknown outcome settles first, a write flow lists the user's pending comments, asks what
-- the review sets and for a summary, and publishes the pending comments listed, refusing when they changed since; the
-- folder is fetched after. What the review sets is asked with the whole list in view: in a snacks picker, as
-- `gh_submit_review` asks it, when `forge.review_list` gives one (`lua/parley/forge/review_list.lua`), else as post all
-- asks with `Util.ask`, in a blocking question (`Util.choose`). The order, the event then the summary then the submit,
-- follows `gh_submit_review`, and the summary is taken as its body is (`edit = "body-file"`): in a scratch window of
-- several lines, asked with `flow:edit`. The only caller of a forge's `pending` and `submit`.
local Fetch = require("parley.forge.fetch")
local Flow = require("parley.forge.flow")
local Format = require("parley.format")
local ReviewList = require("parley.forge.review_list")
local Threads = require("parley.threads")
local Util = require("parley.util")
local Write = require("parley.forge.write")

local M = {}

-- Each event a submit can set, in the order offered: the question's button for it, and what the message says it did.
-- Comment's key is "o", so that "c" is Cancel's.
local EVENTS = {
    { event = "comment", button = "C&omment", done = "commented" },
    { event = "approve", button = "&Approve", done = "approved" },
    { event = "request_changes", button = "&Request changes", done = "changes requested" },
}

-- How the summary window is finished, as its footer says.
local SUMMARY_FOOTER = "closed saved (:wq) submits what was written; closed unsaved (:q!) cancels"

-- The summary last written for a submit of each thread folder's request that was not sent, or failed with the summary
-- not left pending on the forge, by folder then request number: the next summary window for that request opens
-- holding it, as snacks keeps its body until the request succeeds.
---@type table<string, table<integer, string[]>>
local kept = {}

--- Keeps `lines` as the summary of folder `dir`'s request `number`, or drops what was kept when nil.
---@param dir string
---@param number integer
---@param lines string[]|nil
local function keep(dir, number, lines)
    kept[dir] = kept[dir] or {}
    kept[dir][number] = lines
end

-- Why nothing is submitted while a pending comment is being edited, the forge would publish its old text: what is
-- edited, where, and which edit to post or discard.
local EDITING = "you are editing %s in %s: post or discard %s first (:Parley post / :Parley delete)"

--- One submit running: where it goes, and how far it got.
---@class parley.SubmitJob: parley.WriteJob
---@field target parley.ForgeTarget
---@field number integer the request whose pending review is submitted
---@field summary? true a summary was sent, which the forge may have added as a pending comment whatever the outcome

--- The first line of `lines` with text, trimmed, or "".
---@param lines string[]
---@return string
local function first_line(lines)
    for _, line in ipairs(lines) do
        if line:find("%S") then
            return vim.trim(line)
        end
    end
    return ""
end

--- Whether thread `a` comes before `b` in path then line order.
---@param a { path: string, first: integer, index: integer }
---@param b { path: string, first: integer, index: integer }
---@return boolean
local function before(a, b)
    if a.path ~= b.path then
        return a.path < b.path
    elseif a.first ~= b.first then
        return a.first < b.first
    end
    return a.index < b.index
end

--- The thread of folder `dir` on the forge's review thread `thread_id`, or nil.
---@param dir string
---@param thread_id string
---@return parley.Thread|nil
local function on_thread(dir, thread_id)
    return vim.iter(Threads.all(dir)):find(function(thread)
        return Format.is_fetched(thread) and thread.forge.thread_id == thread_id
    end)
end

--- An entry of the list for each of `pending`: one on lines, or in a review thread of the folder, as its path and
--- lines, in path then line order; then one in a review thread the folder does not hold as a reply, and one on neither
--- as general, each in the forge's order; each with its first line, and its whole text.
---@param dir string
---@param pending parley.ForgePending[]
---@return parley.ReviewEntry[]
local function entries(dir, pending)
    local placed, replies, general = {}, {}, {}
    for index, comment in ipairs(pending) do
        local text = first_line(comment.lines)
        local path, first, last = comment.path, comment.first, comment.last
        if not path and comment.thread_id then
            local thread = on_thread(dir, comment.thread_id)
            if thread then
                path, first, last = thread.path, thread.first, thread.last
            end
        end
        if path and type(first) == "number" then
            local label = ("%s %s: %s"):format(path, Format.span(first, last or first), text)
            local entry = { label = label, lines = comment.lines }
            table.insert(placed, { path = path, first = first, index = index, entry = entry })
        elseif comment.thread_id then
            table.insert(replies, { label = ("reply: %s"):format(text), lines = comment.lines })
        else
            table.insert(general, { label = ("general: %s"):format(text), lines = comment.lines })
        end
    end
    table.sort(placed, before)
    local list = vim.tbl_map(function(place)
        return place.entry
    end, placed)
    return vim.list_extend(vim.list_extend(list, replies), general)
end

--- A warning for each draft of folder `dir` whose post may have been made, in path then line order, with the text
--- posted: if it went to the pending review, the list holds it.
---@param dir string
---@return parley.ReviewEntry[]
local function unsettled(dir)
    local drafts = {}
    for index, thread in ipairs(Threads.all(dir)) do
        local state = Format.post_state(thread)
        if state == "unknown" or state == "general" then
            table.insert(drafts, { path = thread.path, first = thread.first, index = index, thread = thread })
        end
    end
    table.sort(drafts, before)
    return vim.tbl_map(function(draft)
        local thread = draft.thread
        local what = Format.is_fetched(thread) and "reply" or "draft"
        local how = thread.posting.general and "may have been posted as a general comment" or "may have been posted"
        local msg = "warning: the %s on %s of %s %s; if it went to your pending review, it is in this list"
        local label = msg:format(what, Format.span(thread.first, thread.last), thread.path, how)
        return { label = label, lines = thread.posting.lines }
    end, drafts)
end

--- How many review drafts of folder `dir` for request `number` hold text not posted, which the review does not include,
--- with a line saying so, or nil when none do. A draft whose post may have been made is warned of by `unsettled`, and a
--- reply in a pending new review thread is left out, as it cannot be posted until the review is submitted.
---@param dir string
---@param number integer
---@return { count: integer, label: string }|nil
local function unsent(dir, number)
    local count = 0
    for _, thread in ipairs(Threads.all(dir)) do
        local ours = not Format.is_fetched(thread) or thread.forge.number == number
        local held = thread.editing == nil and Write.still_pending(thread) ~= nil
        if thread.kind == "review" and ours and not held and Format.has_reply(thread) and not thread.posting then
            count = count + 1
        end
    end
    if count == 1 then
        return { count = 1, label = "1 unsent draft is not part of this review (post it first to include it)" }
    elseif count > 1 then
        local label = "%d unsent drafts are not part of this review (post them first to include them)"
        return { count = count, label = label:format(count) }
    end
end

--- What the submit lists: every pending comment on `ref`, the warnings of folder `dir`'s drafts, and the drafts of
--- request `number` not posted.
---@param dir string
---@param number integer
---@param ref string
---@param pending parley.ForgePending[]
---@return parley.ReviewListing
local function listing(dir, number, ref, pending)
    return { ref = ref, comments = entries(dir, pending), warnings = unsettled(dir), unsent = unsent(dir, number) }
end

--- The question that asks what the review sets: `list`, then what it asks. It is all in the question, which waits for
--- the answer, so the whole list stays in view until then.
---@param list parley.ReviewListing
---@return string
local function question(list)
    local noun = #list.comments == 1 and "pending comment" or "pending comments"
    local lines = { ("%d %s on %s:"):format(#list.comments, noun, list.ref) }
    for _, entry in ipairs(list.comments) do
        table.insert(lines, "  " .. entry.label)
    end
    for _, entry in ipairs(list.warnings) do
        table.insert(lines, entry.label)
    end
    if list.unsent then
        table.insert(lines, list.unsent.label)
    end
    table.insert(lines, ("Submit your review of %s as:"):format(list.ref))
    return table.concat(lines, "\n")
end

--- Asks what the review sets, one of `offered`, with `list` in view: in a snacks picker when `forge.review_list` gives
--- one, its answer the flow's as `flow:select`'s is, else in a `confirm()` question with a button for each and Cancel.
--- Gives the event chosen, or nil for none.
---@async
---@param flow parley.ForgeFlow
---@param list parley.ReviewListing
---@param offered { event: string, button: string, done: string }[]
---@return { event: string, button: string, done: string }|nil
local function choose_event(flow, list, offered)
    local events = vim.tbl_map(function(event)
        return { event = event.event, label = (event.button:gsub("&", "")) }
    end, offered)
    if ReviewList.which() == "picker" then
        local chosen = flow:ask({ review_list = { list = list, events = events } }, function(answer)
            ReviewList.pick(list, events, answer)
        end)
        return vim.iter(offered):find(function(event)
            return event.event == chosen
        end)
    end
    local buttons = vim.tbl_map(function(event)
        return event.button
    end, offered)
    table.insert(buttons, "&Cancel")
    local index = Util.choose(question(list), buttons)
    return index and offered[index]
end

--- Every pending comment of the user's on `request`, or the flow fails.
---@async
---@param flow parley.ForgeFlow
---@param request parley.ForgeRequest
---@param me string
---@param ref string
---@return parley.ForgePending[]
local function pending_of(flow, request, me, ref)
    local list, err, status = flow:call("pending", request, me)
    if type(list) ~= "table" then
        flow:fail(("could not read your pending comments on %s: %s"):format(ref, err or "no answer"), status)
    end
    return list
end

--- The forge ids of `pending`, in its order.
---@param pending parley.ForgePending[]
---@return (integer|string)[]
local function ids_of(pending)
    return vim.tbl_map(function(comment)
        return comment.comment_id
    end, pending)
end

--- Whether `a` and `b` hold the same forge ids, in any order.
---@param a parley.ForgePending[]
---@param b parley.ForgePending[]
---@return boolean
local function same_ids(a, b)
    local function set(pending)
        local out = {}
        for _, id in ipairs(ids_of(pending)) do
            out[("%s:%s"):format(type(id), tostring(id))] = true
        end
        return out
    end
    return #a == #b and vim.deep_equal(set(a), set(b))
end

--- Where `thread` is, as a list names it: its path and lines, or its title when it has no path.
---@param thread parley.Thread
---@return string
local function where(thread)
    if not thread.path then
        return thread.title or thread.id
    end
    return ("%s %s"):format(thread.path, Format.span(thread.first, thread.last))
end

--- Refuses while a thread of folder `dir` holds an edit of a pending comment, as the forge would publish its old text,
--- naming each such thread in path then line order, as an emptied edit shows no reply.
---@async
---@param flow parley.ForgeFlow
---@param dir string
local function refuse_editing(flow, dir)
    local editing = {}
    for index, thread in ipairs(Threads.all(dir)) do
        if thread.editing ~= nil then
            table.insert(
                editing,
                { path = thread.path or "", first = thread.first or 0, index = index, thread = thread }
            )
        end
    end
    if #editing == 0 then
        return
    end
    table.sort(editing, before)
    local places = vim.tbl_map(function(entry)
        return where(entry.thread)
    end, editing)
    local listed = #places == 1 and places[1]
        or ("%s and %s"):format(table.concat(places, ", ", 1, #places - 1), places[#places])
    local what = #places == 1 and "a pending comment" or "pending comments"
    local edit = #places == 1 and "the edit" or "each edit"
    flow:refuse(EDITING:format(what, listed, edit))
end

--- The submit's body: asks for the request as it is now; refuses while a pending comment of the folder is being edited
--- or nothing is pending; lists the pending comments where it asks what the review sets, then asks for a
--- summary; refuses when a pending comment is being edited by then, or the pending comments are not those listed; then
--- submits those listed. Done, it says what it submitted, as a warning when the approval failed or may not have been
--- made; failed, the flow fails; unknown, the flow ends saying so, and the fetch after tells.
---@async
---@param flow parley.ForgeFlow
---@param job parley.SubmitJob
---@return nil, parley.FlowNote[]
local function run(flow, job)
    local request, ref = Write.open_request(flow, job.target, job.number, "submitted")
    refuse_editing(flow, job.dir)
    local me = flow:user()
    local listed = pending_of(flow, request, me, ref)
    if #listed == 0 then
        flow:refuse(("nothing pending to submit on %s"):format(ref))
    end
    local offered = vim.tbl_filter(function(event)
        return vim.list_contains(job.target.forge.events, event.event)
    end, EVENTS)
    local chosen = choose_event(flow, listing(job.dir, job.number, ref, listed), offered)
    if not chosen then
        flow:stop("not submitted")
    end
    local summary = flow:edit({
        title = ("Summary of your review of %s (empty for none)"):format(ref),
        footer = SUMMARY_FOOTER,
        lines = kept[job.dir] and kept[job.dir][job.number],
    })
    if summary == nil then
        flow:stop("not submitted")
    end
    local has_summary = table.concat(summary, "\n"):find("%S") ~= nil
    keep(job.dir, job.number, has_summary and summary or nil)
    -- An edit started while the questions were open.
    refuse_editing(flow, job.dir)
    if not same_ids(listed, pending_of(flow, request, me, ref)) then
        flow:refuse("your pending comments changed since they were listed: submit again")
    end
    ---@type parley.ForgeReview
    local review = { event = chosen.event, ids = ids_of(listed) }
    if has_summary then
        review.summary = summary
        job.summary = true
    end
    job.sent = true
    local result, err, status, unsent = flow:call("submit", request, review)
    job.outcome = Write.outcome(err, status, unsent)
    -- A summary the forge holds, or may hold, as a pending comment is in the next list: kept, it would go out twice.
    if job.outcome ~= "failed" or (type(result) == "table" and result.summary_left) then
        keep(job.dir, job.number, nil)
    end
    if job.outcome == "failed" then
        flow:fail(("could not submit your review of %s: %s"):format(ref, err), status)
    elseif job.outcome == "unknown" then
        local msg = "your review of %s may have been submitted: %s; the fetch after will tell"
        return nil, { { msg:format(ref, err), vim.log.levels.WARN } }
    end
    result = type(result) == "table" and result or {}
    local msg = ("submitted your review of %s: %d %s"):format(ref, #listed, #listed == 1 and "comment" or "comments")
    if result.approved == false then
        local how = result.unknown and "may not have approved it" or "could not approve it"
        local why = ("%s, but %s: %s"):format(msg, how, result.why or "no reason given")
        return nil, { { why, vim.log.levels.WARN } }
    end
    return nil, { { ("%s, %s"):format(msg, chosen.done), vim.log.levels.INFO } }
end

--- Submits the user's pending review of thread folder `dir`'s request: fetches the folder first, so a post of unknown
--- outcome settles, then, whatever the fetch's result, lists the user's pending comments, in a picker or a question,
--- asking Comment, Approve or Request changes, those the forge can set, or none, then asks for a summary, and publishes
--- the pending comments listed, refusing when they changed since. The folder is fetched after a submit that was done or
--- may have been, or that sent a summary, which the forge may have added as a pending comment however it ended. The
--- target is the forge of the checkout at `opts.toplevel`, else of the folder's request; the folder's request must
--- have been fetched. Says what it did.
---@param dir string
---@param opts? { toplevel?: string }
function M.run(dir, opts)
    opts = opts or {}
    local target, number, why = Write.target(dir, { toplevel = opts.toplevel })
    if not target then
        return Util.warn(assert(why))
    end
    ---@cast number integer
    ---@type parley.SubmitJob
    local job = { dir = dir, target = target, number = number }
    Fetch.dir(dir, {
        after_write = true,
        done = function()
            Flow.start(dir, {
                kind = "write",
                run = function(flow)
                    return run(flow, job)
                end,
                done = function()
                    if job.sent and job.summary then
                        Fetch.dir(dir, { after_write = true })
                    else
                        Write.fetch_after(dir, { job })
                    end
                end,
            })
        end,
    })
end

return M
