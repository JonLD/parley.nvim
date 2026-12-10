local Config = require("parley.config")
local Fake = require("tests.forge_fake")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local H = require("tests.harness")
local Store = require("parley.store")
local Token = require("parley.forge.token")
local Util = require("parley.util")

local levels = vim.log.levels

-- A token no message would hold by chance.
local TOKEN = "s3cret-TOKEN"

-- A request file for the made-up forge.
local REQUEST = {
    forge = "fake",
    host = "forge.example",
    repo = "group/repo",
    number = 7,
    title = "First",
    url = "https://forge.example/group/repo/7",
    state = "open",
    fetched = "2026-12-02T16:47:00Z",
}

-- The notifications of the test running, as { msg, level }.
local notes = {}

--- Runs `body` with every notification kept in `notes`, then checks that none held the token.
local function noting(body)
    notes = {}
    local notify = vim.notify
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
    end
    local ok, err = pcall(body)
    vim.notify = notify
    assert(ok, err)
    for _, note in ipairs(notes) do
        H.eq(note[1]:find(TOKEN, 1, true), nil, "a message held the token")
    end
end

--- Runs `body` with the made-up forge installed from `spec`, then takes it away and puts the options back.
local function with_fake(spec, body)
    Fake.install(spec)
    local ok, err = pcall(body)
    Fake.uninstall()
    Config.setup()
    assert(ok, err)
end

local count = 0

--- A thread folder no other test uses. Only `target` needs it on disk.
---@return string
local function new_dir()
    count = count + 1
    return "flow-test-" .. count
end

--- A function for `await` that keeps the callback it is given in `held.cb`, and its other arguments in `held.args`,
--- so the test calls the callback when it chooses.
local function holder()
    local held = {}
    function held.fn(...)
        local args = { ... }
        held.cb = table.remove(args)
        held.args = args
    end
    return held
end

---@return table
local function pack(...)
    return { n = select("#", ...), ... }
end

--- Starts a flow of `kind` for `dir` with the body `run` and `opts`, and returns it with a record of its `done`
--- calls: how many, and the last result and error.
---@return parley.ForgeFlow, { calls: integer, result: any, err: string|nil }
local function start(dir, kind, run, opts)
    local ended = { calls = 0 }
    local flow = Flow.start(
        dir,
        vim.tbl_extend("force", opts or {}, {
            kind = kind,
            run = run,
            done = function(result, err)
                ended.calls = ended.calls + 1
                ended.result, ended.err = result, err
            end,
        })
    )
    return flow, ended
end

--- Waits until `ended` records a `done` call.
local function wait_done(ended, what)
    H.ok(
        vim.wait(5000, function()
            return ended.calls > 0
        end),
        (what or "the flow") .. " did not end"
    )
end

--- Runs `body` with a write's limit of `ms`, the made-up forge installed from `spec` with a token for its host, and
--- every notification kept in `notes`, none holding the token. `body` is given the made-up forge's target.
local function with_limit(ms, spec, body)
    with_fake(spec, function()
        Config.setup({ forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
        local target = { forge = Forge.get("fake"), host = "forge.example", repo = "group/repo" }
        local limit = Flow._write_limit_ms
        Flow._write_limit_ms = ms
        local ok, err = pcall(noting, function()
            body(target)
        end)
        Flow._write_limit_ms = limit
        assert(ok, err)
    end)
end

--- Runs `body` with `vim.ui.select` keeping each picker it is asked to open, as `{ items, opts, cb }`, in the list
--- `body` is given, then puts `vim.ui.select` back.
local function with_pickers(body)
    local pickers = {}
    local select = vim.ui.select
    vim.ui.select = function(items, opts, cb)
        table.insert(pickers, { items = items, opts = opts, cb = cb })
    end
    local ok, err = pcall(body, pickers)
    vim.ui.select = select
    assert(ok, err)
end

--- Runs `body` with `Util.edit` keeping each window it is asked to open, as `{ opts, cb }`, in the list `body` is
--- given, then puts `Util.edit` back.
local function with_edits(body)
    local edits = {}
    local edit = Util.edit
    Util.edit = function(opts, cb)
        table.insert(edits, { opts = opts, cb = cb })
    end
    local ok, err = pcall(body, edits)
    Util.edit = edit
    assert(ok, err)
end

-- What a test's flows ask for in a scratch window.
local SUMMARY = { title = "Summary", footer = "how to finish", lines = { "kept" } }

--- The made-up forge's `user` calls so far.
---@return table[]
local function user_calls()
    return vim.tbl_filter(function(call)
        return call[1] == "user"
    end, Fake.calls)
end

return {
    {
        "a body's result and notes reach done and the user once, and a later callback is ignored",
        function()
            noting(function()
                local held = holder()
                local flow, ended = start(new_dir(), "write", function(flow)
                    local value = flow:await(held.fn, "asked")
                    return value * 2, { { "first" }, { "second", levels.WARN } }
                end)
                H.eq(held.args, { "asked" })
                H.eq(ended.calls, 0)
                held.cb(21)
                H.eq({ ended.calls, ended.result, ended.err }, { 1, 42, nil })
                H.eq(notes, { { "parley: first", levels.INFO }, { "parley: second", levels.WARN } })
                H.eq(flow.ended, true)
                held.cb(5)
                H.eq(ended.calls, 1)
                H.eq(#notes, 2)
            end)
        end,
    },
    {
        "refuse warns, says nothing when the flow is quiet, and stops the body",
        function()
            for _, quiet in ipairs({ false, true }) do
                noting(function()
                    local after = false
                    local _, ended = start(new_dir(), "fetch", function(flow)
                        flow:refuse("nothing to fetch")
                        after = true
                    end, { quiet = quiet })
                    H.eq({ ended.calls, ended.result, ended.err }, { 1, nil, "nothing to fetch" })
                    H.eq(after, false)
                    H.eq(notes, quiet and {} or { { "parley: nothing to fetch", levels.WARN } })
                end)
            end
        end,
    },
    {
        "stop ends the flow with its message, shown at the level given, or not at all",
        function()
            noting(function()
                local _, said = start(new_dir(), "fetch", function(flow)
                    flow:stop("2 open change requests", levels.INFO)
                end)
                local _, silent = start(new_dir(), "fetch", function(flow)
                    flow:stop("nothing chosen")
                end)
                H.eq({ said.calls, said.err }, { 1, "2 open change requests" })
                H.eq({ silent.calls, silent.err }, { 1, "nothing chosen" })
                H.eq(notes, { { "parley: 2 open change requests", levels.INFO } })
            end)
        end,
    },
    {
        "connect keeps the forge and connection, user asks the forge once, and fail with 401 forgets both",
        function()
            with_fake({ user = "rhea" }, function()
                Config.setup({ forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
                local target = { forge = Forge.get("fake"), host = "forge.example", repo = "group/repo" }
                local forgotten = {}
                local forget = Token.forget
                Token.forget = function(host)
                    table.insert(forgotten, host)
                    return forget(host)
                end
                local ok, err = pcall(noting, function()
                    local seen = {}
                    local _, ended = start(new_dir(), "write", function(flow)
                        seen.conn = flow:connect(target)
                        seen.forge, seen.kept = flow.forge, flow.conn
                        seen.names = { flow:user(), flow:user() }
                        flow:fail("could not post", 401)
                    end)
                    wait_done(ended)
                    H.eq(seen.conn, { host = "forge.example", repo = "group/repo", token = TOKEN })
                    H.eq(seen.kept, seen.conn)
                    H.eq(seen.forge, target.forge)
                    H.eq(seen.names, { "rhea", "rhea" })
                    H.eq(#user_calls(), 1)
                    H.eq(ended.err, "could not post: check forge.token")
                    H.eq(forgotten, { "forge.example" })
                    H.eq(notes, { { "parley: could not post: check forge.token", levels.ERROR } })

                    -- Who the user is was forgotten, so it is asked again; another failure forgets nothing.
                    _, ended = start(new_dir(), "write", function(flow)
                        flow:connect(target)
                        flow:user()
                        flow:fail("could not post", 500)
                    end)
                    wait_done(ended)
                    H.eq(#user_calls(), 2)
                    H.eq(ended.err, "could not post")
                    H.eq(forgotten, { "forge.example" })
                    H.eq(notes[2], { "parley: could not post", levels.ERROR })

                    -- Now it is known for the forge and token.
                    _, ended = start(new_dir(), "write", function(flow)
                        flow:connect(target)
                        return flow:user()
                    end)
                    wait_done(ended)
                    H.eq({ ended.result, #user_calls() }, { "rhea", 2 })
                end)
                Token.forget = forget
                assert(ok, err)
            end)
        end,
    },
    {
        "user fails when the forge does not say, and a 401 there forgets the token",
        function()
            with_fake({ fail = { call = "user", err = "HTTP 401", status = 401 } }, function()
                Config.setup({ forge = { token = { ["forge.example"] = TOKEN }, auto_fetch = false } })
                local target = { forge = Forge.get("fake"), host = "forge.example", repo = "group/repo" }
                noting(function()
                    local _, ended = start(new_dir(), "fetch", function(flow)
                        flow:connect(target)
                        flow:user()
                    end)
                    wait_done(ended)
                    local msg = "could not ask Fake at forge.example who you are: HTTP 401: check forge.token"
                    H.eq(ended.err, msg)
                    H.eq(notes, { { "parley: " .. msg, levels.ERROR } })
                end)
            end)
        end,
    },
    {
        "connect fails with why there is no token",
        function()
            with_fake({}, function()
                Config.setup({ forge = { auto_fetch = false } })
                noting(function()
                    local after = false
                    local _, ended = start(new_dir(), "fetch", function(flow)
                        flow:connect({ forge = Forge.get("fake"), host = "forge.example", repo = "group/repo" })
                        after = true
                    end)
                    wait_done(ended)
                    H.eq(ended.err, "no token for forge.example: set forge.token")
                    H.eq(after, false)
                    H.eq(notes, { { "parley: no token for forge.example: set forge.token", levels.ERROR } })
                end)
            end)
        end,
    },
    {
        "an error in the body, after an await, or in a function it awaits, ends the flow as a failure",
        function()
            local bodies = {
                function()
                    error("boom")
                end,
                function(flow)
                    flow:await(function(cb)
                        vim.schedule(cb)
                    end)
                    error("boom")
                end,
                function(flow)
                    flow:await(function()
                        error("boom")
                    end)
                end,
            }
            for _, body in ipairs(bodies) do
                noting(function()
                    local _, ended = start(new_dir(), "write", body)
                    wait_done(ended)
                    H.eq(ended.calls, 1)
                    H.ok(vim.startswith(ended.err, "the write failed: "), ended.err)
                    H.ok(vim.endswith(ended.err, "boom"), ended.err)
                    H.eq(notes, { { "parley: " .. ended.err, levels.ERROR } })
                end)
            end
        end,
    },
    {
        "an error in done is reported, and the folder is free again",
        function()
            noting(function()
                local dir = new_dir()
                Flow.start(dir, {
                    kind = "fetch",
                    run = function()
                        return "fetched", { { "fetched" } }
                    end,
                    done = function()
                        error("oops")
                    end,
                })
                H.eq(#notes, 2)
                H.eq(notes[1], { "parley: fetched", levels.INFO })
                H.ok(vim.startswith(notes[2][1], "parley: the fetch's done callback failed: "), notes[2][1])
                H.has(notes[2][1], "oops")
                H.eq(notes[2][2], levels.ERROR)
                local _, ended = start(dir, "fetch", function()
                    return "again"
                end, { quiet = true })
                H.eq({ ended.calls, ended.result, ended.err }, { 1, "again", nil })
            end)
        end,
    },
    {
        "a callback called before its function returns gives its values without suspending the body",
        function()
            local order = {}
            local _, ended = start(new_dir(), "write", function(flow)
                local values = pack(flow:await(function(first, cb)
                    cb(first, nil, "three")
                end, "one"))
                table.insert(order, "body")
                return values
            end)
            table.insert(order, "started")
            H.eq(order, { "body", "started" })
            H.eq(ended.calls, 1)
            H.eq(ended.result, { n = 3, "one", nil, "three" })
        end,
    },
    {
        "a callback called a second time is ignored",
        function()
            local _, ended = start(new_dir(), "write", function(flow)
                return flow:await(function(cb)
                    cb(1)
                    cb(2)
                end)
            end)
            H.eq({ ended.calls, ended.result }, { 1, 1 })

            local first, second = holder(), holder()
            _, ended = start(new_dir(), "write", function(flow)
                return { flow:await(first.fn), flow:await(second.fn) }
            end)
            first.cb("a")
            first.cb("b")
            H.eq(ended.calls, 0)
            second.cb("c")
            second.cb("d")
            H.eq({ ended.calls, ended.result }, { 1, { "a", "c" } })
        end,
    },
    {
        "an explicit fetch replaces a running one, silently, and the old one's late callback is ignored",
        function()
            noting(function()
                local dir = new_dir()
                local old, new = holder(), holder()
                local after = false
                local first, replaced = start(dir, "fetch", function(flow)
                    flow:await(old.fn)
                    after = true
                    return "first"
                end)
                local _, ended = start(dir, "fetch", function(flow)
                    return flow:await(new.fn)
                end)
                H.eq({ replaced.calls, replaced.result, replaced.err }, { 1, nil, "replaced by another fetch" })
                H.eq(first.ended, true)
                old.cb("late")
                H.eq(after, false)
                H.eq({ replaced.calls, ended.calls }, { 1, 0 })
                new.cb("second")
                H.eq({ ended.calls, ended.result }, { 1, "second" })
                H.eq(notes, {})
            end)
        end,
    },
    {
        "a quiet fetch gives way to a running fetch, silently",
        function()
            noting(function()
                local dir = new_dir()
                local held = holder()
                local _, running = start(dir, "fetch", function(flow)
                    return flow:await(held.fn)
                end)
                local ran = false
                local _, quiet = start(dir, "fetch", function()
                    ran = true
                end, { quiet = true })
                H.eq({ quiet.calls, quiet.result, quiet.err }, { 1, nil, "already fetching" })
                H.eq(ran, false)
                held.cb("first")
                H.eq({ running.calls, running.result }, { 1, "first" })
                H.eq(notes, {})
            end)
        end,
    },
    {
        "a write drops a running fetch, which runs again from the start once the write is done, with one done",
        function()
            local dir = new_dir()
            local runs = {}
            local fetch, fetched = start(dir, "fetch", function(flow)
                local held = holder()
                table.insert(runs, held)
                held.fresh = flow:fresh()
                return flow:await(held.fn)
            end)
            H.eq(#runs, 1)
            H.eq(runs[1].fresh, true)
            local write = holder()
            local _, written = start(dir, "write", function(flow)
                return flow:await(write.fn)
            end)
            H.eq(Flow._folder(dir).waiting, fetch)
            H.eq({ fetched.calls, fetch.ended }, { 0, nil })
            runs[1].cb("stale")
            H.eq({ fetched.calls, #runs }, { 0, 1 })
            write.cb("posted")
            H.eq({ written.calls, written.result }, { 1, "posted" })
            H.eq(#runs, 2)
            H.eq(runs[2].fresh, true)
            H.eq(Flow._folder(dir).fetch, fetch)
            runs[2].cb("fresh")
            H.eq({ fetched.calls, fetched.result }, { 1, "fresh" })
            runs[1].cb("late")
            H.eq(fetched.calls, 1)
        end,
    },
    {
        "writes to a folder run one at a time in the order started, the fetch they drop runs again after the last, "
            .. "and another folder's write runs at once",
        function()
            local dir = new_dir()
            local order = {}
            local fetch_held = holder()
            local _, fetched = start(dir, "fetch", function(flow)
                table.insert(order, "fetch runs")
                return flow:await(fetch_held.fn)
            end)
            local held, written = {}, {}
            for i = 1, 3 do
                held[i] = holder()
                _, written[i] = start(dir, "write", function(flow)
                    table.insert(order, i .. " runs")
                    flow:await(held[i].fn)
                    table.insert(order, i .. " ends")
                end)
            end
            local _, elsewhere = start(new_dir(), "write", function()
                table.insert(order, "elsewhere runs")
            end)
            local function calls()
                return { written[1].calls, written[2].calls, written[3].calls, fetched.calls }
            end
            H.eq(order, { "fetch runs", "1 runs", "elsewhere runs" })
            H.eq(elsewhere.calls, 1)
            held[1].cb()
            H.eq(order, { "fetch runs", "1 runs", "elsewhere runs", "1 ends", "2 runs" })
            H.eq(calls(), { 1, 0, 0, 0 })
            held[2].cb()
            H.eq(vim.list_slice(order, 6), { "2 ends", "3 runs" })
            H.eq(calls(), { 1, 1, 0, 0 })
            held[3].cb()
            H.eq(vim.list_slice(order, 8), { "3 ends", "fetch runs" })
            H.eq(calls(), { 1, 1, 1, 0 })
            fetch_held.cb("fetched")
            H.eq({ fetched.calls, fetched.result }, { 1, "fetched" })
        end,
    },
    {
        "a fetch started during a write waits, an explicit one replaces the waiting one, and a quiet one gives way",
        function()
            noting(function()
                local dir = new_dir()
                local write = holder()
                start(dir, "write", function(flow)
                    flow:await(write.fn)
                end)
                local ran = {}
                local waiting, first = start(dir, "fetch", function()
                    table.insert(ran, "first")
                end)
                H.eq({ ran, first.calls, Flow._folder(dir).waiting == waiting }, { {}, 0, true })
                local _, quiet = start(dir, "fetch", function()
                    table.insert(ran, "quiet")
                end, { quiet = true })
                H.eq({ quiet.calls, quiet.err }, { 1, "already fetching" })
                local _, second = start(dir, "fetch", function()
                    table.insert(ran, "second")
                    return "second"
                end)
                H.eq({ first.calls, first.err }, { 1, "replaced by another fetch" })
                H.eq({ ran, second.calls }, { {}, 0 })
                write.cb()
                H.eq(ran, { "second" })
                H.eq({ second.calls, second.result }, { 1, "second" })
                H.eq(notes, {})
            end)
        end,
    },
    {
        "fresh is false once a write to the folder has started, and a body that checks it applies nothing",
        function()
            local dir = new_dir()
            local held = holder()
            local seen = {}
            local flow, ended = start(dir, "fetch", function(flow)
                table.insert(seen, flow:fresh())
                flow:await(held.fn)
                table.insert(seen, flow:fresh())
                if not flow:fresh() then
                    flow:stop("the list is stale")
                end
                return "applied"
            end)
            -- The count a write's start raises, raised without dropping the fetch.
            local claim = Flow._folder(dir)
            claim.started = claim.started + 1
            held.cb()
            H.eq(seen, { true, false })
            H.eq({ ended.calls, ended.result, ended.err }, { 1, nil, "the list is stale" })
            H.eq(flow.ended, true)
        end,
    },
    {
        "fresh answers for the run that asks: a dropped run is not fresh once the run after it has started",
        function()
            local dir = new_dir()
            local held = holder()
            local runs, seen = 0, {}
            local _, ended = start(dir, "fetch", function(flow)
                runs = runs + 1
                local run = runs
                if run == 1 then
                    -- A write that ends at once, so this run is dropped and the next one starts and waits, all before
                    -- `start` returns.
                    start(dir, "write", function() end)
                end
                table.insert(seen, { run, flow:fresh() })
                if run == 1 then
                    return "stale"
                end
                return flow:await(held.fn)
            end)
            H.eq(seen, { { 2, true }, { 1, false } })
            H.eq(ended.calls, 0)
            held.cb("fresh")
            H.eq({ ended.calls, ended.result }, { 1, "fresh" })
        end,
    },
    {
        "a flow that ends while its body runs stops there, and nothing after says anything or ends it again",
        function()
            noting(function()
                local dir = new_dir()
                local after = false
                local second
                local _, first = start(dir, "fetch", function(flow)
                    _, second = start(dir, "fetch", function()
                        return "second"
                    end)
                    flow:refuse("late")
                    after = true
                end)
                H.eq({ first.calls, first.err }, { 1, "replaced by another fetch" })
                H.eq({ second.calls, second.result }, { 1, "second" })
                H.eq(after, false)
                H.eq(notes, {})
            end)
        end,
    },
    {
        "a fetch dropped while its body runs stops at its next await, and runs again after the write",
        function()
            local dir = new_dir()
            local runs, after = 0, false
            local write = holder()
            local _, fetched = start(dir, "fetch", function(flow)
                runs = runs + 1
                if runs == 1 then
                    start(dir, "write", function(w)
                        w:await(write.fn)
                    end)
                    flow:await(function(cb)
                        cb()
                    end)
                    after = true
                end
                return "fetched"
            end)
            H.eq({ runs, after, fetched.calls }, { 1, false, 0 })
            write.cb()
            H.eq({ runs, after, fetched.calls, fetched.result }, { 2, false, 1, "fetched" })
        end,
    },
    {
        "a write call with no answer ends as unknown and the next write runs",
        function()
            with_limit(200, { hold = "post" }, function(target)
                local dir = new_dir()
                local _, first = start(dir, "write", function(flow)
                    flow:connect(target)
                    return pack(flow:call("post", { number = 7 }, { lines = { "hi" } }, {}))
                end)
                local ran = false
                local _, second = start(dir, "write", function()
                    ran = true
                    return "second"
                end)
                Fake.wait_held(1)
                H.eq({ first.calls, ran, second.calls }, { 0, false, 0 })
                wait_done(first, "the write")
                H.eq(first.result, { n = 4, nil, "Fake gave no answer in time", nil, nil })
                H.eq({ ran, second.calls, second.result }, { true, 1, "second" })
                Fake.held[1]()
                vim.wait(50)
                H.eq({ first.calls, first.result[2], second.calls }, { 1, "Fake gave no answer in time", 1 })
                H.eq(notes, {})
            end)
        end,
    },
    {
        "a fetch call has no time limit",
        function()
            local request = { number = 7, title = "First", state = "open" }
            with_limit(200, { hold = "request", requests = { request } }, function(target)
                local _, ended = start(new_dir(), "fetch", function(flow)
                    flow:connect(target)
                    return pack(flow:call("request", 7))
                end)
                Fake.wait_held(1)
                vim.wait(500)
                H.eq(ended.calls, 0)
                Fake.held[1]()
                wait_done(ended, "the fetch")
                H.eq(ended.result, { n = 1, request })
            end)
        end,
    },
    {
        "an answer in time stops the timer",
        function()
            local timers = {}
            local new_timer = vim.uv.new_timer
            vim.uv.new_timer = function()
                local timer = new_timer()
                table.insert(timers, timer)
                return timer
            end
            local ok, err = pcall(with_limit, 200, { hold = "post" }, function(target)
                local after = holder()
                local _, ended = start(new_dir(), "write", function(flow)
                    flow:connect(target)
                    local answer = flow:call("post", { number = 7 }, { lines = { "hi" } }, {})
                    flow:await(after.fn)
                    return answer
                end)
                Fake.wait_held(1)
                H.eq(#timers, 1)
                H.eq(timers[1]:is_active(), true)
                Fake.held[1]()
                H.eq(timers[1]:is_closing(), true)
                vim.wait(500)
                H.eq(ended.calls, 0)
                after.cb()
                H.eq({ ended.calls, ended.result }, { 1, { thread_id = "thread-1", comment_id = 1 } })
                H.eq(#timers, 1)
            end)
            vim.uv.new_timer = new_timer
            assert(ok, err)
        end,
    },
    {
        "a choice made in a dropped run's picker is used by its re-run",
        function()
            with_pickers(function(pickers)
                local items = { "#7 First", "#9 Second" }
                for _, answer_during_write in ipairs({ false, true }) do
                    local dir = new_dir()
                    local runs = 0
                    local _, fetched = start(dir, "fetch", function(flow)
                        runs = runs + 1
                        return flow:select(items, { prompt = "Fetch which?" })
                    end)
                    H.eq({ runs, #pickers }, { 1, 1 })
                    H.eq({ pickers[1].items, pickers[1].opts }, { items, { prompt = "Fetch which?" } })
                    local write = holder()
                    start(dir, "write", function(flow)
                        flow:await(write.fn)
                    end)
                    if answer_during_write then
                        pickers[1].cb(items[2], 2)
                        H.eq(fetched.calls, 0)
                        write.cb()
                    else
                        write.cb()
                        H.eq({ runs, #pickers, fetched.calls }, { 2, 1, 0 })
                        pickers[1].cb(items[2], 2)
                    end
                    H.eq({ runs, #pickers, fetched.calls, fetched.result }, { 2, 1, 1, 2 })
                    for i = #pickers, 1, -1 do
                        pickers[i] = nil
                    end
                end
            end)
        end,
    },
    {
        "a choice after the flow ended is ignored",
        function()
            with_pickers(function(pickers)
                noting(function()
                    local dir = new_dir()
                    local items = { "#7 First", "#9 Second" }
                    local _, first = start(dir, "fetch", function(flow)
                        return flow:select(items, {})
                    end)
                    local _, second = start(dir, "fetch", function(flow)
                        return flow:select(items, {})
                    end)
                    H.eq({ first.calls, first.err, #pickers }, { 1, "replaced by another fetch", 2 })
                    pickers[1].cb(items[1], 1)
                    H.eq({ first.calls, first.result, second.calls }, { 1, nil, 0 })
                    pickers[2].cb(items[2], 2)
                    H.eq({ first.calls, second.calls, second.result }, { 1, 1, 2 })
                    H.eq(notes, {})
                end)
            end)
        end,
    },
    {
        "an edit answered in a dropped run is used by its re-run, once",
        function()
            with_edits(function(edits)
                for _, answer_during_write in ipairs({ false, true }) do
                    local dir = new_dir()
                    local runs = 0
                    local _, fetched = start(dir, "fetch", function(flow)
                        runs = runs + 1
                        return flow:edit(SUMMARY)
                    end)
                    H.eq({ runs, #edits, edits[1].opts }, { 1, 1, SUMMARY })
                    local write = holder()
                    start(dir, "write", function(flow)
                        flow:await(write.fn)
                    end)
                    if answer_during_write then
                        edits[1].cb({ "looks", "good" })
                        edits[1].cb({ "a second answer" })
                        H.eq(fetched.calls, 0)
                        write.cb()
                    else
                        write.cb()
                        H.eq({ runs, #edits, fetched.calls }, { 2, 1, 0 })
                        edits[1].cb({ "looks", "good" })
                        edits[1].cb({ "a second answer" })
                    end
                    H.eq({ runs, #edits, fetched.calls, fetched.result }, { 2, 1, 1, { "looks", "good" } })
                    for i = #edits, 1, -1 do
                        edits[i] = nil
                    end
                end
            end)
        end,
    },
    {
        "an edit closed unwritten answers nil, and one answered after the flow ended is ignored",
        function()
            with_edits(function(edits)
                noting(function()
                    local dir = new_dir()
                    local function ask(flow)
                        local answer = flow:edit(SUMMARY)
                        return { answer = answer }
                    end
                    local _, first = start(dir, "fetch", ask)
                    local _, second = start(dir, "fetch", ask)
                    H.eq({ first.calls, first.err, #edits }, { 1, "replaced by another fetch", 2 })
                    edits[1].cb({ "late" })
                    H.eq({ first.calls, first.result, second.calls }, { 1, nil, 0 })
                    edits[2].cb(nil)
                    H.eq({ second.calls, second.result }, { 1, {} })
                    local _, third = start(new_dir(), "fetch", ask)
                    edits[3].cb({ "" })
                    H.eq({ third.calls, third.result }, { 1, { answer = { "" } } })
                    H.eq(notes, {})
                end)
            end)
        end,
    },
    {
        "target finds the forge of a checkout's origin, and gives the request stored for it, or why there is none",
        function()
            with_fake({}, function()
                local root = H.git_repo({ ["a.lua"] = { "x" } })
                H.git(root, "remote", "add", "origin", "git@forge.example:group/repo.git")
                local dir = H.tmpdir()
                local expected = { forge = Forge.get("fake"), host = "forge.example", repo = "group/repo" }
                H.eq(pack(Flow.target(dir, root)), { n = 3, expected, nil, Flow.NO_REQUEST })
                assert(Store.write_request(dir, REQUEST))
                H.eq(pack(Flow.target(dir, root)), { n = 3, expected, REQUEST, nil })
                assert(Store.write_request(dir, vim.tbl_extend("force", REQUEST, { repo = "group/other" })))
                local other = "this thread folder's request is now for #7 in group/other on forge.example"
                H.eq(pack(Flow.target(dir, root)), { n = 3, expected, nil, other })
            end)
        end,
    },
    {
        "target refuses a checkout with no origin, or whose host no forge serves",
        function()
            with_fake({}, function()
                local root = H.git_repo({ ["a.lua"] = { "x" } })
                H.eq(pack(Flow.target(H.tmpdir(), root)), { n = 3, nil, nil, "this checkout has no origin remote" })
                H.git(root, "remote", "add", "origin", "git@other.example:group/repo.git")
                H.eq(pack(Flow.target(H.tmpdir(), root)), { n = 3, nil, nil, Forge.unknown("other.example") })
            end)
        end,
    },
    {
        "target without a checkout reads the folder's request, and refuses when it has none or names no known forge",
        function()
            with_fake({}, function()
                local dir = H.tmpdir()
                H.eq(pack(Flow.target(dir)), { n = 3, nil, nil, "no request was fetched into this thread folder" })
                assert(Store.write_request(dir, REQUEST))
                local expected = { forge = Forge.get("fake"), host = "forge.example", repo = "group/repo" }
                H.eq(pack(Flow.target(dir)), { n = 3, expected, REQUEST, nil })
                assert(Store.write_request(dir, vim.tbl_extend("force", REQUEST, { forge = "nope" })))
                local msg = "this thread folder's request is on nope, a forge parley does not know"
                H.eq(pack(Flow.target(dir)), { n = 3, nil, nil, msg })
            end)
        end,
    },
}
