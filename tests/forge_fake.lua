-- A made-up forge for tests, registered as `fake`. Its calls answer from the spec given to `install`, on the main
-- loop, and are listed in `Fake.calls`.
local Forge = require("parley.forge")

local Fake = {}

---@class parley.FakeForgeSpec
---@field user? string the username `user` gives, "fake-user" by default
---@field requests? parley.ForgeRequest[] `open_requests` gives the open ones; `request` finds one by number
---@field threads? parley.ForgeThread[]|fun(request: parley.ForgeRequest): parley.ForgeThread[]
---@field fail? { call: string, err: string, status?: integer } the call named fails with `err` and `status`
---@field env? fun(host: string): string|nil the forge's token from the environment
---@field hold? string the call named answers only when the test calls the function it adds to `Fake.held`

--- Each call made, in order, as `{ name, conn, ... }` with the call's other arguments but its callback.
---@type table[]
Fake.calls = {}

--- For each call held, in order, the function that gives its answer.
---@type fun()[]
Fake.held = {}

--- Registers the made-up forge and returns it.
---@param spec? parley.FakeForgeSpec
---@return parley.Forge
function Fake.install(spec)
    spec = spec or {}
    Fake.calls = {}
    Fake.held = {}

    --- Records the call, then gives `value` to `cb` on the main loop, or the failure the spec names for this call, or
    --- an `HTTP 404` when there is no value; a call the spec holds gives it when the test says.
    local function answer(name, args, cb, value)
        table.insert(Fake.calls, { name, unpack(args) })
        local function give()
            local fail = spec.fail
            if fail and fail.call == name then
                cb(nil, fail.err, fail.status)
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

    ---@type parley.Forge
    local provider = {
        title = "Fake",
        noun = "change request",
        label = "FK",
        words = { thread = "change thread", draft = "change draft, not posted" },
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
    }

    return Forge.register("fake", provider)
end

--- Takes the made-up forge away again.
function Fake.uninstall()
    Forge.forges.fake = nil
    Fake.calls = {}
    Fake.held = {}
end

return Fake
