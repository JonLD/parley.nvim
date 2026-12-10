-- A made-up forge for tests, registered as `fake`. Its calls answer from the spec given to `install`, on the main
-- loop, and are listed in `Fake.calls`.
local Forge = require("parley.forge")
local H = require("tests.harness")

local Fake = {}

---@class parley.FakeForgeSpec
---@field user? string the username `user` gives, "fake-user" by default
---@field requests? parley.ForgeRequest[] `open_requests` gives the open ones; `request` finds one by number
---@field threads? parley.ForgeThread[]|fun(request: parley.ForgeRequest): parley.ForgeThread[] given as they are,
---pending comments and pending new review threads included
---@field pending? parley.ForgePending[]|fun(request: parley.ForgeRequest): parley.ForgePending[] what `pending` gives,
---none by default
---@field pending_general? boolean whether a general comment can be held pending, true by default
---@field events? parley.ForgeEvent[] what `submit` can set, all three by default
---@field not_approved? string `submit` answers `{ approved = false, why = <this> }`, as when its approval failed
---@field approval_unknown? boolean with `not_approved`, the answer also holds `unknown = true`, as when the approval
---may have been made
---@field diffs? parley.ForgeFileDiff[] the files `diff` gives, none by default
---@field fail? { call: string, err: string, status?: integer, unsent?: boolean, nth?: integer, result?: table } the
---call named fails with these, and `result` given with the error: every call of that name, or only the `nth`
---@field env? fun(host: string): string|nil the forge's token from the environment
---@field hold? string the call named answers only when the test calls the function it adds to `Fake.held`

--- Each call made, in order, as `{ name, conn, ... }` with the call's other arguments but its callback.
---@type table[]
Fake.calls = {}

--- For each call held, in order, the function that gives its answer.
---@type fun()[]
Fake.held = {}

--- Registers the made-up forge and returns it. Its write calls `post`, `reply`, `comment` and `resolve` each answer
--- `{ thread_id = "thread-<n>", comment_id = <n> }`, `n` counting those calls made since `install`, but a pending `post`
--- `{ thread_id = "pending-<n>", comment_id = <n> }` and a pending `reply` or `comment` `{ comment_id = <n> }`;
--- `edit_pending`, `delete_pending` and `submit` answer `{}`, but `submit` as `not_approved` and `approval_unknown`
--- say when set.
---@param spec? parley.FakeForgeSpec
---@return parley.Forge
function Fake.install(spec)
    spec = spec or {}
    Fake.calls = {}
    Fake.held = {}
    local writes = 0
    local counts = {} ---@type table<string, integer>

    --- Records the call, then gives `value` to `cb` on the main loop, or the failure the spec names for this call, or
    --- an `HTTP 404` when there is no value; a call the spec holds gives it when the test says.
    local function answer(name, args, cb, value)
        table.insert(Fake.calls, { name, unpack(args) })
        counts[name] = (counts[name] or 0) + 1
        local nth = counts[name]
        local function give()
            local fail = spec.fail
            if fail and fail.call == name and (not fail.nth or fail.nth == nth) then
                cb(vim.deepcopy(fail.result), fail.err, fail.status, fail.unsent)
            elseif value == nil then
                cb(nil, "HTTP 404", 404)
            else
                cb(vim.deepcopy(value))
            end
        end
        if spec.hold == name then
            table.insert(Fake.held, give)
        else
            vim.schedule(give)
        end
    end

    --- A write call's answer: the review thread and the comment written, `thread_prefix` before the thread's number,
    --- or the comment alone when `thread_prefix` is false.
    ---@param thread_prefix? string|false
    local function write(name, args, cb, thread_prefix)
        writes = writes + 1
        local thread_id = thread_prefix ~= false and (thread_prefix or "thread-") .. writes or nil
        answer(name, args, cb, { thread_id = thread_id, comment_id = writes })
    end

    --- False for a pending reply or general comment, whose answer names the comment alone, as GitLab's does.
    ---@param opts parley.ForgeWriteOpts
    ---@return false|nil
    local function comment_only(opts)
        if opts.pending then
            return false
        end
    end

    ---@type parley.Forge
    local provider = {
        title = "Fake",
        noun = "change request",
        label = "FK",
        words = { thread = "change thread", draft = "change draft, not posted" },
        pending_general = spec.pending_general ~= false,
        events = spec.events or { "comment", "approve", "request_changes" },
        ref = function(number)
            return "#" .. number
        end,
        serves = function(host)
            return host == "forge.example"
        end,
        env_token = function(host)
            return spec.env and spec.env(host) or nil
        end,
        user = function(conn, cb)
            answer("user", { conn }, cb, spec.user or "fake-user")
        end,
        open_requests = function(conn, branch, cb)
            local open = vim.tbl_filter(function(request)
                return request.state == "open"
            end, spec.requests or {})
            answer("open_requests", { conn, branch }, cb, open)
        end,
        request = function(conn, number, cb)
            local found = vim.iter(spec.requests or {}):find(function(request)
                return request.number == number
            end)
            answer("request", { conn, number }, cb, found)
        end,
        threads = function(conn, request, me, cb)
            local threads = spec.threads or {}
            if type(threads) == "function" then
                threads = threads(request)
            end
            answer("threads", { conn, request, me }, cb, threads)
        end,
        pending = function(conn, request, me, cb)
            local pending = spec.pending or {}
            if type(pending) == "function" then
                pending = pending(request)
            end
            answer("pending", { conn, request, me }, cb, pending)
        end,
        diff = function(conn, request, cb)
            answer("diff", { conn, request }, cb, spec.diffs or {})
        end,
        post = function(conn, request, draft, opts, cb)
            write("post", { conn, request, draft, opts }, cb, opts.pending and "pending-" or nil)
        end,
        reply = function(conn, request, thread_id, lines, opts, cb)
            write("reply", { conn, request, thread_id, lines, opts }, cb, comment_only(opts))
        end,
        comment = function(conn, request, lines, opts, cb)
            write("comment", { conn, request, lines, opts }, cb, comment_only(opts))
        end,
        resolve = function(conn, request, thread_id, resolved, cb)
            write("resolve", { conn, request, thread_id, resolved }, cb)
        end,
        edit_pending = function(conn, request, comment_id, lines, cb)
            answer("edit_pending", { conn, request, comment_id, lines }, cb, {})
        end,
        delete_pending = function(conn, request, comment_id, cb)
            answer("delete_pending", { conn, request, comment_id }, cb, {})
        end,
        submit = function(conn, request, review, cb)
            local why = spec.not_approved
            local unknown = spec.approval_unknown or nil
            answer(
                "submit",
                { conn, request, review },
                cb,
                why and { approved = false, why = why, unknown = unknown } or {}
            )
        end,
    }

    return Forge.register("fake", provider)
end

--- Waits until the made-up forge holds `n` answers.
---@param n integer
function Fake.wait_held(n)
    H.ok(
        vim.wait(5000, function()
            return #Fake.held >= n
        end),
        ("the made-up forge holds %d answers, not %d"):format(#Fake.held, n)
    )
end

--- Takes the made-up forge away again.
function Fake.uninstall()
    Forge.forges.fake = nil
    Fake.calls = {}
    Fake.held = {}
end

return Fake
