-- The steps every write flow on a forge shares: finding where it writes, asking for the request it writes to, reading
-- its write call's answer, the fetch after it, and refusing a thread stamped for another forge, host or repo or on a
-- pending new review thread. Each write flow's module (post, resolve, pending, submit) makes its own write call and says
-- what it did. A write that fetches the folder even when its write call failed (a delete of a pending comment the
-- forge no longer holds, a submit that sent a summary, which the forge may have kept as a pending comment) fetches
-- through `Fetch.dir` itself, not `M.fetch_after`.
local Fetch = require("parley.forge.fetch")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local Http = require("parley.forge.http")

local M = {}

--- One write running, as each write flow's job holds it: the thread folder, and how far its write call got.
---@class parley.WriteJob
---@field dir string
---@field sent? true a write call was made, so it may have reached the forge
---@field outcome? "done"|"failed"|"unknown" how the write call's answer was read

--- How a write call's answer is read: done with no error; failed, nothing written, when the request never reached the
--- forge or the forge refused it (a 4xx); else, a 5xx (a proxy may answer one after the forge acted), no status or no
--- answer in time, the outcome is unknown.
---@param err string|nil
---@param status integer|nil
---@param unsent boolean|nil
---@return "done"|"failed"|"unknown"
function M.outcome(err, status, unsent)
    if not err then
        return "done"
    elseif Http.refused(status, unsent) then
        return "failed"
    end
    return "unknown"
end

--- Whether `job`'s write call may have reached the forge: it was made, and its answer was not read as failed.
---@param job parley.WriteJob
---@return boolean
function M.reached(job)
    return job.sent == true and job.outcome ~= "failed"
end

--- After a write flow on thread folder `dir`: fetches the folder when any of `jobs` may have reached the forge, so it
--- shows what the forge holds.
---@param dir string
---@param jobs parley.WriteJob[]
function M.fetch_after(dir, jobs)
    if vim.iter(jobs):any(M.reached) then
        Fetch.dir(dir, { after_write = true })
    end
end

--- Connects to `target` and asks for request `number` as it is now, or fails saying it could not, to do `purpose`
--- when given.
---@async
---@param flow parley.ForgeFlow
---@param target parley.ForgeTarget
---@param number integer
---@param purpose? string what the request is asked for, as "post to it"
---@return parley.ForgeRequest, string ref
function M.request(flow, target, number, purpose)
    flow:connect(target)
    local ref = target.forge.ref(number)
    local request, err, status = flow:call("request", number)
    if type(request) ~= "table" then
        local what = purpose and ("%s to %s"):format(ref, purpose) or ref
        flow:fail(("could not fetch %s: %s"):format(what, err or "no answer"), status)
    end
    return request, ref
end

--- Connects to `target` and asks for request `number` as it is now, as `M.request` does; refuses, saying nothing was
--- `verb`, unless it is open.
---@async
---@param flow parley.ForgeFlow
---@param target parley.ForgeTarget
---@param number integer
---@param verb string what the write does, as "posted"
---@param purpose? string what the request is asked for, as `M.request`'s
---@return parley.ForgeRequest, string ref
function M.open_request(flow, target, number, verb, purpose)
    local request, ref = M.request(flow, target, number, purpose)
    if request.state ~= "open" then
        flow:refuse(("%s is %s, so nothing was %s"):format(ref, request.state, verb))
    end
    return request, ref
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

--- What to say when the thread folder holds no request fetched from the target, `why` being why, as `Flow.target`
--- gives it.
---@param why string
---@return string
function M.unfetched(why)
    local msg = "fetch the request first: :Parley fetch"
    return why == Flow.NO_REQUEST and msg or ("%s: %s"):format(why, msg)
end

--- Where a write on thread folder `dir` goes: the forge of the checkout at `opts.toplevel`, else of the folder's
--- request, and the request it writes to. With `opts.thread`, a thread stamped for another forge, host or repo is
--- refused as `M.foreign` says, with `opts.what` and `opts.verb`, and a fetched review thread's request is the one it is
--- on. A draft's, and that of a write with no thread, is the request fetched into the folder, which `opts.fetched` asks
--- for with a review thread too. Nil and why when there is no target or no request.
---@param dir string
---@param opts { toplevel?: string, thread?: parley.Thread, what?: string, verb?: string, fetched?: boolean }
---@return parley.ForgeTarget|nil, integer|nil number, string|nil why
function M.target(dir, opts)
    local target, stored, why = Flow.target(dir, opts.toplevel)
    if not target then
        return nil, nil, why
    end
    local thread = opts.thread
    local other = thread and M.foreign(thread, target, opts.what, opts.verb)
    if other then
        return nil, nil, other
    end
    local on_thread = thread ~= nil and Format.is_fetched(thread)
    if not stored and (opts.fetched or not on_thread) then
        return nil, nil, M.unfetched(assert(why))
    elseif not on_thread then
        return target, stored.number
    end
    ---@cast thread parley.Thread
    local number = thread.forge.number
    if type(number) ~= "number" then
        return nil, nil, "this review thread names no request: fetch it again: :Parley fetch"
    end
    return target, number
end

--- Why nothing but an edit of its comment may be written to `thread`'s review thread, or nil: it is a pending new one,
--- whose id is a stand-in until the review is submitted.
---@param thread parley.Thread
---@return string|nil
function M.still_pending(thread)
    local ref = thread.forge
    if type(ref) == "table" and ref.pending == true then
        local forge = type(ref.name) == "string" and Forge.get(ref.name) or nil
        local msg = "this review thread is still pending on %s: edit its comment with :Parley edit, or submit your "
            .. "review first"
        return msg:format(forge and forge.title or "the forge")
    end
end

return M
