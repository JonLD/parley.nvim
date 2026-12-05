local Api = require("parley.forge.gitlab.api")
local Fake = require("tests.http_fake")
local Forge = require("parley.forge")
local Format = require("parley.format")
local GitLab = require("parley.forge.gitlab")
local H = require("tests.harness")
local Map = require("parley.forge.gitlab.map")

-- The provider is registered, as a fetch finds it, so its threads carry the name it is registered as.
Forge.get("gitlab")

local CTX = { forge = "gitlab", host = "gitlab.example.com", repo = "group/repo", number = 7, me = "jon" }
local CONN = { host = "gitlab.example.com", repo = "group/sub/repo", token = "t" }
local PROJECT = "https://gitlab.example.com/api/v4/projects/group%2Fsub%2Frepo"
local DISCUSSIONS = PROJECT .. "/merge_requests/7/discussions?per_page=100&page="
local REQUEST = { number = 7, title = "A", url = "W", state = "open" }

--- The made-up discussions, decoded as `Http.request` decodes an answer.
---@return table[]
local function fixture()
    local f = assert(io.open(H.root .. "/tests/fixtures/gitlab/discussions.json", "rb"))
    local text = f:read("*a")
    f:close()
    return vim.json.decode(text, { luanil = { object = true, array = true } })
end

--- Calls `fn` with `...` and a callback, waits for its answer, which must come once and on the main loop, and returns
--- what the callback was given.
---@param fn function
---@return any ...
local function call(fn, ...)
    local results, fast = {}, nil
    local args = { n = select("#", ...) + 1, ... }
    args[args.n] = function(...)
        table.insert(results, { n = select("#", ...), ... })
        fast = vim.in_fast_event()
    end
    fn(unpack(args, 1, args.n))
    vim.wait(5000, function()
        return #results > 0
    end)
    vim.wait(20)
    H.eq(#results, 1, "the callback ran " .. #results .. " times")
    H.eq(fast, false, "the callback ran in a fast event")
    return unpack(results[1], 1, results[1].n)
end

--- Runs `body` with `Http.request` answering from `routes`, then puts it back, and returns the requests asked. Every
--- request must carry the token in `PRIVATE-TOKEN` and no other header.
local function with_routes(routes, body)
    Fake.install(routes)
    local ok, err = pcall(body)
    local requests = Fake.requests
    Fake.uninstall()
    assert(ok, err)
    for _, req in ipairs(requests) do
        H.eq(req.headers, { ["PRIVATE-TOKEN"] = "t" }, req.url)
    end
    return requests
end

---@param requests parley.HttpRequest[]
---@return string[]
local function urls(requests)
    return vim.tbl_map(function(req)
        return req.url
    end, requests)
end

--- The threads of `discussions` that map, as `Map.thread` gives them for the connection's request 7.
local function mapped(discussions)
    local ctx = { forge = "gitlab", host = CONN.host, repo = CONN.repo, number = 7, me = "jon" }
    local list = {}
    for _, discussion in ipairs(discussions) do
        local thread = Map.thread(discussion, ctx)
        if thread then
            table.insert(list, thread)
        end
    end
    return list
end

--- `count` discussions taken in turn from the fixture.
local function discussions(count)
    local d, list = fixture(), {}
    for i = 1, count do
        table.insert(list, d[(i - 1) % #d + 1])
    end
    return list
end

--- Runs `body` with the environment variables in `env` set (false unsets one), then puts back what they were.
local function with_env(env, body)
    local saved = {}
    for name, value in pairs(env) do
        saved[name] = vim.env[name] or false
        vim.env[name] = value or nil
    end
    local ok, err = pcall(body)
    for name, value in pairs(saved) do
        vim.env[name] = value or nil
    end
    assert(ok, err)
end

return {
    {
        "a discussion on a new line maps to a thread on that line",
        function()
            local d = fixture()
            local t = Map.thread(d[1], CTX)
            H.eq({ t.path, t.side, t.first, t.last }, { "src/a.lua", "new", 12, 12 })
            H.eq(t.base, { commit = "h1", path = "src/a.lua" })
            H.eq(t.resolved, false)
            H.eq(
                t.comments[1],
                { author = "Rhea Viewer", time = "2026-12-02T16:47:00.123Z", lines = { "..." }, forge_id = 101 }
            )
            H.eq(t.forge, {
                name = "gitlab",
                host = CTX.host,
                repo = CTX.repo,
                number = 7,
                thread_id = d[1].id,
                position = d[1].notes[1].position,
            })
            H.eq(t.id, "20261202T164700Z-" .. d[1].id:sub(1, 12))
        end,
    },
    {
        "a range, the user's note and a resolved discussion",
        function()
            local r = Map.thread(fixture()[2], CTX)
            H.eq({ r.first, r.last, r.resolved, r.comments[2].author }, { 5, 7, true, "You" })
            H.eq(r.comments[2].time, "2026-12-02T17:10:00.000+01:00")
            H.eq(#r.comments, 3)
        end,
    },
    {
        "a removed line is on the old side, in the old path and the base commit",
        function()
            local o = Map.thread(fixture()[3], CTX)
            local base = { commit = "b1", path = "src/old.lua" }
            H.eq({ o.side, o.path, o.first, o.last, o.base }, { "old", "src/old.lua", 9, 9, base })
        end,
    },
    {
        "a context line is on the new side",
        function()
            local c = Map.thread(fixture()[4], CTX)
            H.eq({ c.side, c.first, c.last }, { "new", 4, 4 })
        end,
    },
    {
        "a note with no position, only system notes and a file note are not shown inline",
        function()
            local d = fixture()
            for _, i in ipairs({ 5, 6, 7 }) do
                H.eq(Map.thread(d[i], CTX), nil, "discussion " .. i)
            end
        end,
    },
    {
        "a range that starts on the old side starts at its last line",
        function()
            H.eq(Map.thread(fixture()[8], CTX).first, 30)
        end,
    },
    {
        "markup, CRLF, an empty note and reviewers named You and Claude are kept as they are",
        function()
            local odd = Map.thread(fixture()[9], CTX)
            local c = odd.comments
            H.eq(c[1].lines, { "first", '<!-- comment {"author":"x"} -->' })
            H.eq({ c[1].author, c[2].author, c[2].lines }, { "@stranger", "@cl", { "" } })
            local thread = Format.new(vim.tbl_extend("force", odd, { kind = "review" }))
            local back = Format.parse(Format.serialise(thread))
            H.eq(back.comments, odd.comments)
        end,
    },
    {
        "a lone carriage return ends a line, and the thread reads back the same",
        function()
            local d = fixture()[9]
            d.notes[1].body = "a\r\r\nb"
            d.notes[2].body = "c\rd\r"
            local t = Map.thread(d, CTX)
            H.eq({ t.comments[1].lines, t.comments[2].lines }, { { "a", "", "b" }, { "c", "d" } })
            local thread = Format.new(vim.tbl_extend("force", t, { kind = "review" }))
            H.eq(Format.parse(Format.serialise(thread)).comments, t.comments)
        end,
    },
    {
        "a note's time is given as GitLab wrote it, none when it is not a string, and the thread id uses now for one "
            .. "that cannot be read",
        function()
            local d = fixture()[1]
            d.notes[1].created_at = "not a time"
            local t = Map.thread(d, CTX)
            H.eq(t.comments[1].time, "not a time")
            H.ok(t.id:match("^%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ%-" .. d.id:sub(1, 12) .. "$"), t.id)
            for _, at in ipairs({ vim.NIL, 1733157600 }) do
                d.notes[1].created_at = at
                t = Map.thread(d, CTX)
                H.eq(t.comments[1].time, nil)
            end
            d.notes[1].created_at = nil
            H.eq(Map.thread(d, CTX).comments[1].time, nil)
        end,
    },
    {
        "a thread carries the forge name it is given, and the provider's threads the name it is registered as",
        function()
            local t = Map.thread(fixture()[1], vim.tbl_extend("force", CTX, { forge = "other" }))
            H.eq(t.forge.name, "other")
            local route = { ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = { fixture()[1] } } }
            with_routes(route, function()
                local list = call(GitLab.threads, CONN, REQUEST, "jon")
                H.eq(list[1].forge.name, "gitlab")
            end)
        end,
    },
    {
        "a merge request maps to a request, its states to open, merged and closed",
        function()
            local refs = { base_sha = "b", start_sha = "s", head_sha = "h" }
            H.eq(
                Map.request({ iid = 7, title = "T", web_url = "W", state = "opened", diff_refs = refs }),
                { number = 7, title = "T", url = "W", state = "open", refs = refs }
            )
            for state, want in pairs({ locked = "closed", closed = "closed", merged = "merged" }) do
                H.eq(Map.request({ iid = 7, title = "T", web_url = "W", state = state }).state, want, state)
            end
        end,
    },
    {
        "the provider is the registry's gitlab, and names itself and its requests",
        function()
            H.eq(Forge.get("gitlab"), GitLab)
            local names = { GitLab.name, GitLab.title, GitLab.noun, GitLab.ref(7) }
            H.eq(names, { "gitlab", "GitLab", "merge request", "!7" })
        end,
    },
    {
        "encode escapes everything but unreserved characters",
        function()
            H.eq(Api.encode("group/sub/repo"), "group%2Fsub%2Frepo")
            H.eq(Api.encode("feature/x y+z"), "feature%2Fx%20y%2Bz")
            H.eq(Api.encode("a-b_c.d~e"), "a-b_c.d~e")
        end,
    },
    {
        "serves gitlab.com and hosts named for it",
        function()
            for _, host in ipairs({ "gitlab.com", "gitlab.example.com", "GitLab.Example.com" }) do
                H.eq(GitLab.serves(host), true, host)
            end
            for _, host in ipairs({ "github.com", "code.example.com" }) do
                H.eq(GitLab.serves(host), false, host)
            end
        end,
    },
    {
        "env_token gives the environment's token for its host",
        function()
            with_env({ GITLAB_TOKEN = "env-t", GITLAB_URL = "https://gitlab.example.com/" }, function()
                H.eq(GitLab.env_token("gitlab.example.com"), "env-t")
                H.eq(GitLab.env_token("GitLab.Example.com"), "env-t")
                H.eq(GitLab.env_token("gitlab.com"), nil)
            end)
            with_env({ GITLAB_TOKEN = "env-t", GITLAB_URL = false }, function()
                H.eq(GitLab.env_token("gitlab.com"), "env-t")
                H.eq(GitLab.env_token("gitlab.example.com"), nil)
            end)
            with_env({ GITLAB_TOKEN = false, GITLAB_URL = false }, function()
                H.eq(GitLab.env_token("gitlab.com"), nil)
            end)
        end,
    },
    {
        "open_requests asks for the branch's open merge requests",
        function()
            local url = PROJECT .. "/merge_requests?state=opened&source_branch=feature%2Fx&per_page=100"
            local mrs = {
                { iid = 7, title = "A", web_url = "W7", state = "opened", diff_refs = { head_sha = "h7" } },
                { iid = 9, title = "B", web_url = "W9", state = "opened" },
            }
            local requests = with_routes({ ["GET " .. url] = { status = 200, json = mrs } }, function()
                H.eq({ call(GitLab.open_requests, CONN, "feature/x") }, {
                    {
                        { number = 7, title = "A", url = "W7", state = "open", refs = { head_sha = "h7" } },
                        { number = 9, title = "B", url = "W9", state = "open" },
                    },
                })
            end)
            H.eq(urls(requests), { url })
        end,
    },
    {
        "request asks for one merge request",
        function()
            local url = PROJECT .. "/merge_requests/7"
            local mr = { iid = 7, title = "A", web_url = "W", state = "merged" }
            local requests = with_routes({ ["GET " .. url] = { status = 200, json = mr } }, function()
                H.eq({ call(GitLab.request, CONN, 7) }, { { number = 7, title = "A", url = "W", state = "merged" } })
            end)
            H.eq(urls(requests), { url })
        end,
    },
    {
        "user asks who the token's user is",
        function()
            local url = "https://gitlab.example.com/api/v4/user"
            local routes = { ["GET " .. url] = { status = 200, json = { id = 12, username = "jon" } } }
            local requests = with_routes(routes, function()
                H.eq({ call(GitLab.user, CONN) }, { "jon" })
            end)
            H.eq(urls(requests), { url })
        end,
    },
    {
        "request sends its method, url and body, and an empty answer reaches the callback as no data and no error",
        function()
            local url = "https://gitlab.example.com/api/v4/x"
            local requests = with_routes({ ["POST " .. url] = { status = 201 } }, function()
                local function pack(...)
                    return { n = select("#", ...), ... }
                end
                H.eq(pack(call(Api.request, CONN, "POST", "/x", { a = 1 })), { n = 1 })
            end)
            H.eq(#requests, 1)
            H.eq({ requests[1].method, requests[1].url, requests[1].body }, { "POST", url, { a = 1 } })
        end,
    },
    {
        "a failed call gives the error and its status",
        function()
            with_routes({}, function()
                local failed = { nil, "HTTP 404", 404 }
                H.eq({ call(GitLab.user, CONN) }, failed)
                H.eq({ call(GitLab.request, CONN, 7) }, failed)
                H.eq({ call(GitLab.open_requests, CONN, "main") }, failed)
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, failed)
            end)
        end,
    },
    {
        "threads gives the discussions that map, in order",
        function()
            local d = fixture()
            local requests = with_routes({ ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = d } }, function()
                local list, err = call(GitLab.threads, CONN, REQUEST, "jon")
                H.eq(err, nil)
                H.eq(#list, 6)
                H.eq(list, mapped({ d[1], d[2], d[3], d[4], d[8], d[9] }))
            end)
            H.eq(urls(requests), { DISCUSSIONS .. "1" })
        end,
    },
    {
        "threads reads every page until one has fewer than 100",
        function()
            local all = discussions(103)
            local routes = {
                ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = vim.list_slice(all, 1, 100) },
                ["GET " .. DISCUSSIONS .. "2"] = { status = 200, json = vim.list_slice(all, 101, 103) },
            }
            local requests = with_routes(routes, function()
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, { mapped(all) })
            end)
            H.eq(urls(requests), { DISCUSSIONS .. "1", DISCUSSIONS .. "2" })
        end,
    },
    {
        "threads asks for the page after a full one, and an empty page ends it",
        function()
            local all = discussions(100)
            local routes = {
                ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = all },
                ["GET " .. DISCUSSIONS .. "2"] = { status = 200, json = {} },
            }
            local requests = with_routes(routes, function()
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, { mapped(all) })
            end)
            H.eq(urls(requests), { DISCUSSIONS .. "1", DISCUSSIONS .. "2" })
        end,
    },
    {
        "threads gives nothing when a later page fails",
        function()
            local routes = {
                ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = discussions(100) },
                ["GET " .. DISCUSSIONS .. "2"] = { err = "HTTP 500", status = 500 },
            }
            with_routes(routes, function()
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, { nil, "HTTP 500", 500 })
            end)
        end,
    },
    {
        "the token is only in its header, never in a url or an error",
        function()
            local conn = vim.tbl_extend("force", CONN, { token = "s3cret-TOKEN" })
            Fake.install({})
            local ok, err = pcall(function()
                local results = { { call(GitLab.user, conn) }, { call(GitLab.threads, conn, REQUEST, "jon") } }
                H.eq(vim.inspect(results):find("s3cret", 1, true), nil)
                H.eq(#Fake.requests, 2)
                for _, req in ipairs(Fake.requests) do
                    H.eq(req.url:find("s3cret", 1, true), nil)
                    H.eq(req.headers, { ["PRIVATE-TOKEN"] = "s3cret-TOKEN" })
                end
            end)
            Fake.uninstall()
            assert(ok, err)
        end,
    },
}
