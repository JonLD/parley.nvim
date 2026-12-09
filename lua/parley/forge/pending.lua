-- Deleting one of the user's pending comments on its forge, after asking, through a write flow on its thread folder,
-- with the folder fetched after; and discarding a reply, fetching the folder when the reply was an edit of a pending
-- comment that only a fetch brings back. The only caller of a forge's `delete_pending`.
local Fetch = require("parley.forge.fetch")
local Flow = require("parley.forge.flow")
local Threads = require("parley.threads")
local Util = require("parley.util")
local Write = require("parley.forge.write")

local M = {}

--- One delete of a pending comment running: its thread, where it goes, and how far it got.
---@class parley.DeleteJob: parley.WriteJob
---@field id string
---@field target parley.ForgeTarget
---@field number integer the request the pending comment is on
---@field comment_id integer|string the pending comment's forge id
---@field gone? true the forge no longer held the pending comment

--- The delete's body: asks for the request as it is now, then deletes the pending comment. Done, the comment leaves the
--- thread's file; one the forge no longer holds (submitted or deleted) is said so, and the fetch after shows what it
--- holds; any other failure fails the flow, the thread left as it was; unknown, the flow ends saying so, and the fetch
--- after tells.
---@async
---@param flow parley.ForgeFlow
---@param job parley.DeleteJob
---@return nil, parley.FlowNote[]
local function run(flow, job)
    local request, ref = Write.request(flow, job.target, job.number, "delete your pending comment on it")
    job.sent = true
    local _, err, status, unsent = flow:call("delete_pending", request, job.comment_id)
    job.outcome = Write.outcome(err, status, unsent)
    if job.outcome == "failed" and status == 404 then
        job.gone = true
        local msg = "your pending comment is no longer on %s (submitted or deleted): the fetch after it shows what is "
            .. "there"
        return nil, { { msg:format(job.target.forge.title), vim.log.levels.WARN } }
    elseif job.outcome == "failed" then
        flow:fail(("could not delete your pending comment on %s: %s"):format(ref, err), status)
    elseif job.outcome == "unknown" then
        local msg = "your pending comment on %s may have been deleted: %s; the fetch after it will tell"
        return nil, { { msg:format(ref, err), vim.log.levels.WARN } }
    end
    local notes = { { ("deleted your pending comment on %s"):format(ref), vim.log.levels.INFO } } ---@type parley.FlowNote[]
    local thread = Threads.get(job.dir, job.id)
    if thread then
        local ok, write_err = Threads.remove_pending(thread, job.comment_id)
        if not ok then
            local msg = "could not take the deleted comment out of its thread file: %s; the fetch after it will try"
            table.insert(notes, { msg:format(write_err), vim.log.levels.ERROR })
        end
    end
    return nil, notes
end

--- Deletes `thread`'s pending comment with forge id `comment_id` on its forge, after asking, then fetches its folder.
--- The target is the forge of the checkout at `opts.toplevel`, else of the thread folder's request. A thread of another
--- forge, host or repo, or naming no request, is refused before asking. Says what it did.
---@param thread parley.Thread
---@param comment_id integer|string
---@param opts? { toplevel?: string }
function M.delete(thread, comment_id, opts)
    opts = opts or {}
    thread = Threads.get(thread.rt.dir, thread.id) or thread
    local dir = thread.rt.dir
    local target, _, err = Flow.target(dir, opts.toplevel)
    if not target then
        return Util.warn(assert(err))
    end
    local other = Write.foreign(thread, target, "review thread", "delete your pending comment in")
    if other then
        return Util.warn(other)
    end
    local number = type(thread.forge) == "table" and thread.forge.number or nil
    if type(number) ~= "number" then
        return Util.warn("this review thread names no request: fetch it again: :Parley fetch")
    end
    if not Util.ask(("Delete your pending comment on %s?"):format(target.forge.title)) then
        return
    end
    ---@type parley.DeleteJob
    local job = { dir = dir, id = thread.id, target = target, number = number, comment_id = comment_id }
    Flow.start(dir, {
        kind = "write",
        run = function(flow)
            return run(flow, job)
        end,
        done = function()
            if job.gone then
                Fetch.dir(job.dir, { after_write = true })
            else
                Write.fetch_after(job.dir, { job })
            end
        end,
    })
end

--- Discards `thread`'s unsent reply and the mark of its post, as `Threads.discard_reply` does. When the reply was an
--- edit of a pending comment that could not be put back, as one taken back before a reload, says the comment comes
--- back with the fetch, and fetches the thread folder. Says when the file cannot be written.
---@param thread parley.Thread
function M.discard(thread)
    local ok, err, missing = Threads.discard_reply(thread)
    if not ok then
        return Util.error(("could not discard the reply: %s"):format(err))
    elseif missing then
        Util.notify("your pending comment comes back with the fetch")
        Fetch.dir(thread.rt.dir, { after_write = true })
    end
end

return M
