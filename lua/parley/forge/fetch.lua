-- The fetch: the review threads of a thread folder's request, from its forge, written as thread files, through a
-- forge flow that claims the folder.
local Apply = require("parley.forge.apply")
local Config = require("parley.config")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local Pane = require("parley.pane")
local Remote = require("parley.forge.remote")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Token = require("parley.forge.token")
local Util = require("parley.util")

local M = {}

---@class parley.FetchOpts
---@field number? integer the request to fetch, instead of the branch's or the folder's
---@field quiet? boolean say nothing when there is nothing to fetch, and choose no request
---@field after_write? boolean say only problems and the posts settled, not what was fetched: set for a fetch around a
--- write (after it, and before a submit), and for the one after a discarded edit of a pending comment
---@field done? fun(result: parley.FetchResult|nil, err: string|nil, failed: boolean) called once, when the fetch is
--- over; `failed` when it failed, not when it was refused or stopped
---@field checkout? { toplevel: string, branch: string } the checkout whose branch's request to fetch; without one,
--- the request the folder's `request.json` names

-- The thread folders looked at for a first-open fetch this session: true, or when one failed, the `vim.uv.now()` it
-- ended at, so it is tried again once `M._retry_ms` have passed since.
---@type table<string, true|integer>
local tried = {}
local did_subscribe = false

--- Milliseconds after a failed first-open fetch before opening a file of its folder tries again.
---@private
M._retry_ms = 300000

--- Ends a fetch that cannot start: says `msg` unless quiet, and calls `done` once with it.
---@param opts parley.FetchOpts
---@param msg string
local function refused(opts, msg)
    if not opts.quiet then
        Util.warn(msg)
    end
    if opts.done then
        local ok, err = pcall(opts.done, nil, msg, false)
        if not ok then
            Util.error(("the fetch's done callback failed: %s"):format(err))
        end
    end
end

--- Request `number` as the forge has it now; nil when the forge has no such request and `missing_ok` is set.
---@async
---@param flow parley.ForgeFlow
---@param number integer
---@param missing_ok? boolean
---@return parley.ForgeRequest|nil
local function get_request(flow, number, missing_ok)
    local request, err, status = flow:call("request", number)
    if type(request) ~= "table" and status == 404 and missing_ok then
        return nil
    elseif type(request) ~= "table" then
        flow:fail(("could not fetch %s: %s"):format(flow.forge.ref(number), err or "no answer"), status)
    end
    return request
end

--- The open request of the checkout's branch, the one chosen when there are several, or `fallback` when there is
--- none.
---@async
---@param flow parley.ForgeFlow
---@param target parley.ForgeTarget
---@param opts parley.FetchOpts
---@param fallback? parley.ForgeRequest
---@return parley.ForgeRequest
local function branch_request(flow, target, opts, fallback)
    local forge, branch = target.forge, opts.checkout.branch
    local list, err, status = flow:call("open_requests", branch)
    if type(list) ~= "table" then
        local msg = ("could not list the open %ss for branch %s"):format(forge.noun, branch)
        flow:fail(("%s: %s"):format(msg, err or "no answer"), status)
    elseif #list == 0 then
        if fallback then
            return fallback
        end
        local where = ("in %s on %s"):format(target.repo, target.host)
        flow:refuse(("no open %s for branch %s %s"):format(forge.noun, branch, where))
    elseif #list == 1 then
        return get_request(flow, list[1].number)
    elseif opts.quiet then
        local msg = ("%d open %ss for branch %s: run :Parley fetch to choose"):format(#list, forge.noun, branch)
        flow:stop(msg, vim.log.levels.INFO)
    end
    local items = vim.tbl_map(function(request)
        return ("%s %s"):format(forge.ref(request.number), request.title or "")
    end, list)
    local index = flow:select(items, { prompt = ("Fetch which %s?"):format(forge.noun) })
    if not index then
        flow:stop("nothing chosen")
    end
    return get_request(flow, list[index].number)
end

--- The request to fetch: the one asked for; without a checkout, the folder's stored one; with one, the stored one
--- while it is open, else the branch's open one, else the stored one if the forge still has it.
---@async
---@param flow parley.ForgeFlow
---@param target parley.ForgeTarget
---@param stored parley.RequestFile|nil
---@param opts parley.FetchOpts
---@return parley.ForgeRequest
local function choose(flow, target, stored, opts)
    if opts.number then
        return get_request(flow, opts.number)
    elseif not opts.checkout then
        return get_request(flow, assert(stored).number)
    elseif stored then
        local request = get_request(flow, stored.number, true)
        if request and request.state == "open" then
            return request
        end
        return branch_request(flow, target, opts, request)
    end
    return branch_request(flow, target, opts)
end

--- The fetch's body: reads the request stored in `dir`, connects, chooses the request, asks for its review threads,
--- and writes them in `dir`. A run dropped by a write starts again here, so it reads what the write stored.
---@async
---@param flow parley.ForgeFlow
---@param dir string
---@param target parley.ForgeTarget
---@param opts parley.FetchOpts
---@return parley.FetchResult, parley.FlowNote[]
local function run(flow, dir, target, opts)
    local started = Format.now()
    local forge = target.forge
    local stored, none = Flow.stored(dir, target)
    if not stored and not opts.checkout and not opts.number then
        flow:refuse(assert(none))
    end
    flow:connect(target)
    local me = flow:user()
    local request = choose(flow, target, stored, opts)
    local ref = forge.ref(request.number)
    local list, err, status = flow:call("threads", request, me)
    if type(list) ~= "table" then
        flow:fail(("could not fetch %s: %s"):format(ref, err or "no answer"), status)
    end
    if not flow:fresh() then
        flow:stop("the list of review threads came while a write was in flight")
    end
    -- A reply typed but not saved yet is in its file before the files change.
    require("parley.view.thread_buf").push_all()
    Threads.flush()
    Store.forget_commits()
    ---@type parley.RequestFile
    local file = {
        forge = forge.name,
        host = target.host,
        repo = target.repo,
        number = request.number,
        title = request.title,
        url = request.url,
        state = request.state,
        refs = request.refs,
        fetched = Format.now(),
    }
    local result = Apply.apply(dir, file, list, { started = started })
    local ok, write_err = Store.write_request(dir, file)
    if not ok then
        table.insert(result.errors, write_err)
    end
    Threads.sync_dir(dir, result.names)
    Threads.place_unplaced(dir)
    local notes = {} ---@type parley.FlowNote[]
    local settled = Apply.settled(forge, result)
    if not opts.after_write then
        table.insert(notes, { Apply.summary(forge, request.number, result), vim.log.levels.INFO })
    elseif settled then
        table.insert(notes, { settled, result.not_found > 0 and vim.log.levels.WARN or vim.log.levels.INFO })
    end
    if #result.errors > 0 then
        local what = #result.errors == 1 and "a problem" or #result.errors .. " problems"
        local msg = ("fetching %s met %s:\n%s"):format(ref, what, table.concat(result.errors, "\n"))
        table.insert(notes, { msg, vim.log.levels.WARN })
    end
    return result, notes
end

--- Fetches the review threads of a request into thread folder `dir`, from the forge the folder's checkout's `origin`
--- is on, or without `opts.checkout`, the forge the folder's `request.json` names. The request is `opts.number`;
--- else, without a checkout, the folder's stored one; else the stored one while it is open, else the branch's open
--- one, chosen with `vim.ui.select` when there are several. Says what it did, or why it did nothing; with
--- `opts.quiet`, says nothing when there is nothing to fetch, and chooses no request; with `opts.after_write`, says
--- only the problems it met and the posts it settled. `opts.done` is called once, when the fetch is over, with the
--- result or why there is none.
---@param dir string
---@param opts? parley.FetchOpts
function M.dir(dir, opts)
    opts = opts or {}
    local checkout = opts.checkout
    local target, _, err = Flow.target(dir, checkout and checkout.toplevel)
    if not target then
        return refused(opts, assert(err))
    end
    local forge, host = target.forge, target.host
    if checkout and not opts.number and checkout.branch == "@detached" then
        return refused(opts, ("not on a branch: name the %s, :Parley fetch <number>"):format(forge.noun))
    elseif opts.quiet and not Token.source(host, forge) then
        return refused(opts, ("no token for %s: set forge.token"):format(host))
    end
    Flow.start(dir, {
        kind = "fetch",
        quiet = opts.quiet,
        done = opts.done,
        run = function(flow)
            return run(flow, dir, target, opts)
        end,
    })
end

--- Fetches the review threads of the request of `buf`'s branch, or of `opts.number`, into the branch's thread
--- folder, as `M.dir` does with the buffer's checkout.
---@param buf integer
---@param opts? parley.FetchOpts
function M.buffer(buf, opts)
    opts = opts or {}
    local info = Pane.of(buf)
    if not info then
        return refused(opts, "this buffer is not a file in a git repository")
    end
    M.dir(info.dir, vim.tbl_extend("force", opts, { checkout = { toplevel = info.toplevel, branch = info.branch } }))
end

--- Starts a quiet fetch for file buffer `buf` when `forge.auto_fetch` is set, its thread folder was not tried this
--- session, and its checkout's `origin` is on a host that a forge serves and that has a token source. The folder
--- counts as tried the first time it is looked at here, whatever the answer, so git is asked once per folder; only a
--- fetch that failed, not one refused, is tried again, on an open at least `M._retry_ms` after it ended, so an
--- outage is said once in that time.
---@param buf integer
local function fetch_on_open(buf)
    if not Config.forge.auto_fetch or not vim.api.nvim_buf_is_valid(buf) or not Pane.is_file(buf) then
        return
    end
    local info = Pane.of(buf)
    local last = info and tried[info.dir]
    if not info or last == true or (last and vim.uv.now() - last < M._retry_ms) then
        return
    end
    local dir = info.dir
    tried[dir] = true
    local remote = Remote.of(info.toplevel)
    local forge = remote and Forge.of(remote.host)
    if not (forge and Token.source(remote.host, forge)) then
        return
    end
    vim.schedule(function()
        M.buffer(buf, {
            quiet = true,
            done = function(_, _, failed)
                if failed then
                    tried[dir] = vim.uv.now()
                end
            end,
        })
    end)
end

--- Fetches a branch's request when the first of its files is opened in a session. Safe to call again.
function M.setup()
    if did_subscribe then
        return
    end
    did_subscribe = true
    Threads.on_change(function(event, _, buf)
        if event == "placed" and buf then
            fetch_on_open(buf)
        end
    end)
end

return M
