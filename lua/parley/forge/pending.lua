-- Deleting one of the user's pending comments on its forge, after asking, through a write flow on its thread folder,
-- with the folder fetched after. The only caller of a forge's `delete_pending`.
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

--- The delete's body: asks for the request as it is now, then deletes the pending comment. Done, the comment leaves the
--- thread's file; failed, the flow fails and the thread is left as it was; unknown, the flow ends saying so, and the
--- fetch after tells.
---@async
---@param flow parley.ForgeFlow
---@param job parley.DeleteJob
---@return nil, parley.FlowNote[]
local function run(flow, job)
    local request, ref = Write.request(flow, job.target, job.number, "delete your pending comment on it")
    job.sent = true
    local _, err, status, unsent = flow:call("delete_pending", request, job.comment_id)
    job.outcome = Write.outcome(err, status, unsent)
    if job.outcome == "failed" then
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
            Write.fetch_after(job.dir, { job })
        end,
    })
end

return M
