-- Resolving or unresolving a review thread on its forge, through a write flow on its thread folder, with the folder
-- fetched after; a thread not on a forge is resolved in its file only. No text is sent: an unsent reply stays a draft.
local Fetch = require("parley.forge.fetch")
local Flow = require("parley.forge.flow")
local Format = require("parley.format")
local Post = require("parley.forge.post")
local Threads = require("parley.threads")
local Util = require("parley.util")

local M = {}

--- One resolve running: the review thread, where it goes, what it is set to, and how far it got.
---@class parley.ResolveJob
---@field dir string
---@field id string
---@field target parley.ForgeTarget
---@field number integer the request the review thread is on
---@field thread_id string
---@field resolved boolean what the review thread is set to
---@field what string the review thread as the messages name it, less its request
---@field sent? true the write call was made, so it may have reached the forge
---@field outcome? "done"|"failed"|"unknown" how the write call's answer was read

--- The resolve's body: asks for the request as it is now, then resolves or unresolves the review thread. Done, the
--- thread's file is set and the thread folded or unfolded to match; failed, the flow fails and the thread is left as it
--- was; unknown, the flow ends saying so, and the fetch after tells.
---@async
---@param flow parley.ForgeFlow
---@param job parley.ResolveJob
---@return nil, parley.FlowNote[]
local function run(flow, job)
    local verb = job.resolved and "resolve" or "unresolve"
    local request, ref = Post.request(flow, job.target, job.number, ("%s its review thread"):format(verb))
    local what = ("%s in %s"):format(job.what, ref)
    job.sent = true
    local _, err, status, unsent = flow:call("resolve", request, job.thread_id, job.resolved)
    job.outcome = Post.outcome(err, status, unsent)
    if job.outcome == "failed" then
        flow:fail(("could not %s %s: %s"):format(verb, what, err), status)
    elseif job.outcome == "unknown" then
        local msg = "%s may have been %sd: %s; the fetch after it will tell"
        return nil, { { msg:format(what, verb, err), vim.log.levels.WARN } }
    end
    local thread = Threads.get(job.dir, job.id)
    if thread then
        Threads.set_resolved(thread, job.resolved)
    end
    return nil, { { ("%sd %s"):format(verb, what), vim.log.levels.INFO } }
end

--- After the resolve's flow: one that was done or may have been is fetched, so the folder shows what the forge holds.
---@param job parley.ResolveJob
local function finished(job)
    if job.sent and job.outcome ~= "failed" then
        Fetch.dir(job.dir, { after_write = true })
    end
end

--- Resolves `thread`, or unresolves it when it is resolved. A fetched review thread is set so on its forge first, then
--- in its file, and its folder fetched after; its unsent reply is not posted. The target is the forge of the checkout
--- at `opts.toplevel`, else of the thread folder's request. Any other thread is resolved in its file only. Says what
--- it did on the forge.
---@param thread parley.Thread
---@param opts? { toplevel?: string }
function M.toggle(thread, opts)
    opts = opts or {}
    thread = Threads.get(thread.rt.dir, thread.id) or thread
    if not Format.is_fetched(thread) then
        return Threads.set_resolved(thread, not thread.resolved)
    end
    local dir = thread.rt.dir
    local target, err = Flow.target(dir, opts.toplevel)
    if not target then
        return Util.warn(err --[[@as string]])
    end
    local other = Post.foreign(thread, target, "review thread", "resolve")
    if other then
        return Util.warn(other)
    end
    local number = thread.forge.number
    if type(number) ~= "number" then
        return Util.warn("this review thread names no request: fetch it again: :Parley fetch")
    end
    ---@type parley.ResolveJob
    local job = {
        dir = dir,
        id = thread.id,
        target = target,
        number = number,
        thread_id = thread.forge.thread_id,
        resolved = not thread.resolved,
        what = ("the review thread on %s of %s"):format(Post.span(thread.first, thread.last), thread.path),
    }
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
