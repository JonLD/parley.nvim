-- A flow on a forge: a fetch, or a write (a post, a reply, a resolve, an edit or a delete of a pending comment, a
-- submit), run as a coroutine that waits for each callback in turn, resumed straight from the callback, ended once, and
-- claiming its thread folder so that a list of review threads is applied only if no write to the folder was in flight
-- at any moment since the list was asked for.
local Remote = require("parley.forge.remote")
local Store = require("parley.store")
local Token = require("parley.forge.token")
local Util = require("parley.util")

local M = {}

-- How long a write waits for each answer of its forge, in milliseconds.
---@private
M._write_limit_ms = 120000

--- A message to show when a flow ends, at a `vim.log.levels` value (INFO when nil).
---@alias parley.FlowNote { [1]: string, [2]: integer|nil }

---@class parley.ForgeFlowOpts
---@field kind "fetch"|"write"
---@field quiet? boolean a fetch that gives way to any other, and whose refusals say nothing
---@field done? fun(result: any|nil, err: string|nil, failed: boolean) called exactly once, when the flow is over;
--- `failed` when it ended through `fail` or an error, not through `refuse` or `stop`
---@field run async fun(flow: parley.ForgeFlow): any, parley.FlowNote[]|nil the flow's body

--- Where a flow reaches a forge.
---@class parley.ForgeTarget
---@field forge parley.Forge
---@field host string
---@field repo string

--- A flow for one thread folder. Its body runs as a coroutine and stops early through `refuse`, `fail` and `stop`.
---@class parley.ForgeFlow
---@field dir string the thread folder
---@field kind "fetch"|"write"
---@field opts parley.ForgeFlowOpts
---@field ended? true once the flow is over
---@field private failed? true once it ends through `fail` or an error
---@field forge? parley.Forge set by `connect`
---@field conn? parley.Conn set by `connect`
---@field private co? thread the coroutine of the body's current run; nil before it runs, once dropped or ended
---@field private since? integer the folder's count of writes started when the current run started
---@field private timer? uv.uv_timer_t the time limit of the forge call the body waits for
---@field private question? parley.FlowQuestion the last question asked, whose answer outlives a dropped run
local Flow = {}
Flow.__index = Flow

--- A question a flow asked, with a picker or a scratch window: what was asked, its answer once given, and the callback
--- of the run waiting for it.
---@class parley.FlowQuestion
---@field asked table what was asked under its kind: the picker's items, or the window's options
---@field answered? true
---@field answer? any
---@field cb? fun(answer: any)

-- Raised to unwind a body that is stopped, or that runs on after its flow ended or was dropped. Never shown.
local STOP = {}

--- What claims each thread folder: the fetch running, the fetch waiting for the writes, the writes in the order
--- started (the first one running), and the count of writes started.
---@class parley.FlowFolder
---@field fetch? parley.ForgeFlow
---@field waiting? parley.ForgeFlow
---@field writes parley.ForgeFlow[]
---@field started integer

---@type table<string, parley.FlowFolder>
local folders = {}

-- Who the user is on each lower-cased host, with the forge and token that were asked.
---@type table<string, { forge: parley.Forge, token: string, name: string }>
local users = {}

---@param dir string
---@return parley.FlowFolder
local function folder(dir)
    folders[dir] = folders[dir] or { writes = {}, started = 0 }
    return folders[dir]
end

--- The claim of `dir`'s folder, for tests.
---@private
---@param dir string
---@return parley.FlowFolder
function M._folder(dir)
    return folder(dir)
end

--- Whether `co` is the current run of the flow, which has not ended.
---@private
---@param co thread|nil
---@return boolean
function Flow:owns(co)
    return not self.ended and co ~= nil and self.co == co
end

--- Raises the stop unless the caller is the flow's current run: a run dropped, or of a flow that ended, goes no
--- further.
---@private
function Flow:check()
    local co, main = coroutine.running()
    assert(co and not main, "a flow's body calls this")
    if not self:owns(co) then
        error(STOP, 0)
    end
end

--- Resumes the run `co` with `...`, and ends the flow with what the body returns, or as failed with any error the
--- resume gives but the stop, unless the run no longer owns the flow.
---@private
---@param co thread
function Flow:resume(co, ...)
    local ok, result, notes = coroutine.resume(co, ...)
    if not self:owns(co) then
        return
    elseif not ok then
        local msg = ("the %s failed: %s"):format(self.kind, tostring(result))
        self.failed = true
        return self:finish(nil, msg, { { msg, vim.log.levels.ERROR } })
    elseif coroutine.status(co) == "dead" then
        return self:finish(result, nil, notes)
    end
end

--- Runs the body from the start, in a new coroutine.
---@private
function Flow:run()
    local co = coroutine.create(self.opts.run)
    self.co, self.since = co, folder(self.dir).started
    self.forge, self.conn = nil, nil
    self:resume(co, self)
end

--- Stops and closes the time limit of the forge call the body waits for, if it has one.
---@private
function Flow:stop_timer()
    local timer = self.timer
    self.timer = nil
    if timer and not timer:is_closing() then
        timer:stop()
        timer:close()
    end
end

--- Leaves the current run behind, without ending the flow: its late callbacks are ignored.
---@private
function Flow:drop()
    self.co, self.since = nil, nil
    self:stop_timer()
end

--- Starts what may run next in `dir`: the first write queued, if it has not started, else, with no write queued, the
--- waiting fetch.
---@param dir string
local function advance(dir)
    local claim = folder(dir)
    local write = claim.writes[1]
    if write then
        if not write.co then
            write:run()
        end
    elseif claim.waiting and not claim.fetch then
        local fetch = claim.waiting
        claim.waiting, claim.fetch = nil, fetch
        fetch:run()
    end
end

--- Ends the flow, once: releases its claim, notifies each of `notes`, calls `done`, then starts what waited for it.
---@private
---@param result any
---@param err string|nil
---@param notes parley.FlowNote[]|nil
function Flow:finish(result, err, notes)
    if self.ended then
        return
    end
    self.ended = true
    self.co, self.since = nil, nil
    self:stop_timer()
    local claim = folder(self.dir)
    if claim.fetch == self then
        claim.fetch = nil
    elseif claim.waiting == self then
        claim.waiting = nil
    else
        for i, write in ipairs(claim.writes) do
            if write == self then
                table.remove(claim.writes, i)
                break
            end
        end
    end
    for _, note in ipairs(notes or {}) do
        Util.notify(note[1], note[2])
    end
    if self.opts.done then
        local ok, done_err = pcall(self.opts.done, result, err, self.failed == true)
        if not ok then
            Util.error(("the %s's done callback failed: %s"):format(self.kind, done_err))
        end
    end
    advance(self.dir)
end

--- Calls `fn(..., cb)` and returns what `cb` is given, suspending the body until then unless `cb` is called before
--- `fn` returns. Only the first call of `cb` counts, and none once the flow has ended or this run was dropped; the
--- body then stops here. An error `fn` raises is the body's.
---@async
---@param fn function
---@return any ...
function Flow:await(fn, ...)
    return self:await_within(nil, nil, fn, ...)
end

--- As `await`, but when `ms` is given and `cb` has not been called `ms` milliseconds after `fn` returned, `cb` is
--- called with the values of `expired`. The timer is stopped and closed on the first call of `cb` or the flow's end.
---@async
---@private
---@param ms integer|nil
---@param expired { n: integer }|nil
---@param fn function
---@return any ...
function Flow:await_within(ms, expired, fn, ...)
    self:check()
    local co = coroutine.running()
    local called, waiting, values = false, false, nil ---@type boolean, boolean, table|nil
    local args = { n = select("#", ...) + 1, ... }
    local cb = function(...)
        if called or not self:owns(co) then
            return
        end
        called, values = true, { n = select("#", ...), ... }
        self:stop_timer()
        if waiting then
            self:resume(co)
        end
    end
    args[args.n] = cb
    fn(unpack(args, 1, args.n))
    if not called then
        if ms then
            ---@cast expired { n: integer }
            local timer = assert(vim.uv.new_timer())
            self.timer = timer
            timer:start(
                ms,
                0,
                vim.schedule_wrap(function()
                    cb(unpack(expired, 1, expired.n))
                end)
            )
        end
        waiting = true
        coroutine.yield()
    end
    self:check()
    return unpack(values, 1, values.n)
end

--- Ends the flow with `msg` as its error, shown at `level` when given, and stops the body.
---@param msg string
---@param level? integer
function Flow:stop(msg, level)
    self:check()
    self:finish(nil, msg, level and { { msg, level } } or nil)
    error(STOP, 0)
end

--- Stops with nothing to do: `msg` is a warning, or said nowhere but `done` when the flow is quiet.
---@param msg string
function Flow:refuse(msg)
    self:stop(msg, not self.opts.quiet and vim.log.levels.WARN or nil)
end

--- Stops with the error `msg`. A call the forge refused as unauthorised (`status` 401) forgets the host's token and
--- who the user is there, and says to check `forge.token`.
---@param msg string
---@param status? integer
function Flow:fail(msg, status)
    self:check()
    if status == 401 then
        if self.conn then
            Token.forget(self.conn.host)
            users[self.conn.host:lower()] = nil
        end
        msg = msg .. ": check forge.token"
    end
    self.failed = true
    self:stop(msg, vim.log.levels.ERROR)
end

--- Finds the token for `target`'s host, failing with why there is none, and keeps the forge and the connection in
--- `self.forge` and `self.conn`.
---@async
---@param target parley.ForgeTarget
---@return parley.Conn
function Flow:connect(target)
    local token, err = self:await(Token.get, target.host, target.forge)
    if not token then
        self:fail(err)
    end
    self.forge = target.forge
    self.conn = { host = target.host, repo = target.repo, token = token }
    return self.conn
end

--- Calls the forge's `name` with the connection, `...` and a callback, and returns what the callback is given. A
--- write waits at most `M._write_limit_ms` for the answer, then returns an error with no status and nothing unsent,
--- an outcome unknown; a later answer is ignored.
---@async
---@param name string
---@return any ...
function Flow:call(name, ...)
    if self.kind ~= "write" then
        return self:await(self.forge[name], self.conn, ...)
    end
    local expired = { n = 4, nil, ("%s gave no answer in time"):format(self.forge.title), nil, nil }
    return self:await_within(M._write_limit_ms, expired, self.forge[name], self.conn, ...)
end

--- Asks the user with `open`, given the function to call with the answer, and returns the answer. The answer belongs
--- to the flow, not the run: a run dropped while the question is open leaves it open, and a later run asking the same,
--- `asked`, takes that answer instead of asking again. Only the first answer counts, and none given once the flow has
--- ended or asked something else. `select` and `edit` ask through it; a question of another kind, such as submit's
--- picker, calls it itself.
---@async
---@param asked table
---@param open fun(answer: fun(value: any))
---@return any
function Flow:ask(asked, open)
    self:check()
    local question = self.question
    if not (question and vim.deep_equal(question.asked, asked)) then
        question = { asked = asked } ---@type parley.FlowQuestion
        self.question = question
        open(function(value)
            if self.ended or self.question ~= question or question.answered then
                return
            end
            question.answered, question.answer = true, value
            if question.cb then
                question.cb(value)
            end
        end)
    end
    return self:await(function(cb)
        if question.answered then
            cb(question.answer)
        else
            question.cb = cb
        end
    end)
end

--- Asks the user to choose one of `items` with `vim.ui.select` and returns its index, or nil when none is chosen. The
--- answer belongs to the flow, not the run: a run dropped while the picker is open leaves it open, and a later run
--- given the same `items` takes that answer instead of asking again. An answer given once the flow has ended is
--- ignored.
---@async
---@param items string[]
---@param opts table
---@return integer|nil
function Flow:select(items, opts)
    return self:ask({ select = items }, function(answer)
        vim.ui.select(items, opts, function(_, index)
            answer(index)
        end)
    end)
end

--- Asks the user for text of several lines in a scratch window (`Util.edit` with `opts`) and returns the lines last
--- written when it closed saved, or nil when it closed with changes not written. Its answer belongs to the flow as
--- `select`'s does: a later run given the same `opts` takes it.
---@async
---@param opts parley.EditOpts
---@return string[]|nil
function Flow:edit(opts)
    return self:ask({ edit = opts }, function(answer)
        Util.edit(opts, answer)
    end)
end

--- The user's name on the connection's host, asked of the forge once for each forge and token; fails when the forge
--- does not say.
---@async
---@return string
function Flow:user()
    self:check()
    local host = self.conn.host
    local known = users[host:lower()]
    if known and known.forge == self.forge and known.token == self.conn.token then
        return known.name
    end
    local name, err, status = self:call("user")
    if type(name) ~= "string" then
        local msg = ("could not ask %s at %s who you are"):format(self.forge.title, host)
        self:fail(("%s: %s"):format(msg, err or "no answer"), status)
    end
    users[host:lower()] = { forge = self.forge, token = self.conn.token, name = name }
    return name
end

--- Whether a list the calling run asked for may still be applied: the caller is the current run of a flow that has
--- not ended, and no write to its folder has started since that run started.
---@return boolean
function Flow:fresh()
    return self:owns((coroutine.running())) and self.since == folder(self.dir).started
end

--- Starts a flow for thread folder `dir` and returns it. A write waits for the folder's writes started before it, and
--- drops the folder's running fetch, which runs again from the start once the writes are done. A fetch waits while
--- writes are queued; an explicit one ends the folder's running or waiting fetch with "replaced by another fetch",
--- and a quiet one ends at once with "already fetching" while another runs or waits. Neither ending says anything.
---@param dir string
---@param opts parley.ForgeFlowOpts
---@return parley.ForgeFlow
function M.start(dir, opts)
    assert(opts.kind == "fetch" or opts.kind == "write", "a flow is a fetch or a write")
    local self = setmetatable({ dir = dir, kind = opts.kind, opts = opts }, Flow)
    local claim = folder(dir)
    if opts.kind == "write" then
        claim.started = claim.started + 1
        table.insert(claim.writes, self)
        local running = claim.fetch
        if running then
            -- A fetch runs only while no write is queued, so none waits yet.
            assert(not claim.waiting, "a fetch waits while another runs")
            claim.fetch, claim.waiting = nil, running
            running:drop()
        end
        advance(dir)
        return self
    end
    if opts.quiet and (claim.fetch or claim.waiting) then
        self:finish(nil, "already fetching")
        return self
    end
    -- A loop, as the `done` of a fetch replaced may start another.
    while claim.fetch or claim.waiting do
        (claim.fetch or claim.waiting):finish(nil, "replaced by another fetch")
    end
    claim.waiting = self
    advance(dir)
    return self
end

--- Why a thread folder with no `request.json` has no stored request.
M.NO_REQUEST = "no request was fetched into this thread folder"

--- The request stored in thread folder `dir`, read now, when it is for `target`'s forge, host and repo; else nil and
--- why there is none: `M.NO_REQUEST`, or the request the folder holds when it is for another.
---@param dir string
---@param target parley.ForgeTarget
---@return parley.RequestFile|nil, string|nil err
function M.stored(dir, target)
    local stored = Store.read_request(dir)
    if not stored then
        return nil, M.NO_REQUEST
    elseif stored.forge ~= target.forge.name or stored.host ~= target.host or stored.repo ~= target.repo then
        local forge = require("parley.forge").get(stored.forge)
        local ref = forge and forge.ref(stored.number) or stored.forge .. " " .. stored.number
        return nil, ("this thread folder's request is now for %s in %s on %s"):format(ref, stored.repo, stored.host)
    end
    return stored
end

--- The forge a flow for thread folder `dir` reaches: with the checkout at `toplevel`, the forge serving its `origin`
--- remote's host; without one, the forge, host and repo of the folder's `request.json`. Gives the target and the
--- request stored in the folder, when it is for that forge, host and repo, else nil and why there is none, as
--- `M.stored` says it; or nil, nil and why there is no target.
---@param dir string
---@param toplevel? string
---@return parley.ForgeTarget|nil, parley.RequestFile|nil stored, string|nil why
function M.target(dir, toplevel)
    local Forge = require("parley.forge")
    local target ---@type parley.ForgeTarget
    if toplevel then
        local remote, err = Remote.of(toplevel)
        if not remote then
            return nil, nil, err
        end
        local forge = Forge.of(remote.host)
        if not forge then
            return nil, nil, Forge.unknown(remote.host)
        end
        target = { forge = forge, host = remote.host, repo = remote.repo }
    else
        local stored = Store.read_request(dir)
        if not stored then
            return nil, nil, M.NO_REQUEST
        end
        local forge = Forge.get(stored.forge)
        if not forge then
            local msg = "this thread folder's request is on %s, a forge parley does not know"
            return nil, nil, msg:format(stored.forge)
        end
        target = { forge = forge, host = stored.host, repo = stored.repo }
    end
    local stored, why = M.stored(dir, target)
    return target, stored, why
end

return M
