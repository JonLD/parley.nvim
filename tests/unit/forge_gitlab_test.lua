local Api = require("parley.forge.gitlab.api")
local Fake = require("tests.http_fake")
local Forge = require("parley.forge")
local Format = require("parley.format")
local GitLab = require("parley.forge.gitlab")
local H = require("tests.harness")
local LineCode = require("parley.forge.gitlab.line_code")
local Map = require("parley.forge.gitlab.map")

-- The provider is registered, as a fetch finds it, so its threads carry the name it is registered as.
Forge.get("gitlab")

local CTX = { forge = "gitlab", host = "gitlab.example.com", repo = "group/repo", number = 7, me = "jon" }
local CONN = { host = "gitlab.example.com", repo = "group/sub/repo", token = "t" }
local PROJECT = "https://gitlab.example.com/api/v4/projects/group%2Fsub%2Frepo"
local DISCUSSIONS = PROJECT .. "/merge_requests/7/discussions?per_page=100&page="
local DRAFTS = PROJECT .. "/merge_requests/7/draft_notes?per_page=100&page="
local REQUEST = { number = 7, title = "A", url = "W", state = "open" }
local REFS = { base_sha = "b1", start_sha = "s1", head_sha = "h1" }
local OPEN = { number = 7, title = "A", url = "W", state = "open", refs = REFS }
local MR = PROJECT .. "/merge_requests/7"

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

--- `routes` with the first page of draft notes answering `drafts`, none when nil.
---@param routes table<string, parley.HttpResult>
---@param drafts? table[]
---@return table<string, parley.HttpResult>
local function with_drafts(routes, drafts)
    return vim.tbl_extend("force", { ["GET " .. DRAFTS .. "1"] = { status = 200, json = drafts or {} } }, routes)
end

--- A draft note's position on new lines 12 to 14 of `src/a.lua`.
local function draft_position()
    return {
        base_sha = "b1",
        start_sha = "s1",
        head_sha = "h1",
        old_path = "src/a.lua",
        new_path = "src/a.lua",
        position_type = "text",
        new_line = 14,
        line_range = { start = { type = "new", new_line = 12 }, ["end"] = { type = "new", new_line = 14 } },
    }
end

--- A draft note with GitLab's fields: `id`, its text and the fields in `extra`.
---@param id integer
---@param note string
---@param extra? table
---@return table
local function draft_note(id, note, extra)
    local fields = { id = id, author_id = 5, merge_request_id = 70, resolve_discussion = false, note = note }
    return vim.tbl_extend("force", fields, extra or {})
end

--- `count` discussions taken in turn from the fixture.
local function discussions(count)
    local d, list = fixture(), {}
    for i = 1, count do
        table.insert(list, d[(i - 1) % #d + 1])
    end
    return list
end

--- The arguments given, with their count, so a trailing nil is seen.
local function pack(...)
    return { n = select("#", ...), ... }
end

--- A draft on `src/a.lua`, renamed from `src/old.lua`, from end `first` to end `last`.
---@param side "new"|"old"
---@param first parley.DraftEnd
---@param last parley.DraftEnd
---@return parley.ForgeDraft
local function draft(side, first, last)
    return {
        old_path = "src/old.lua",
        new_path = "src/a.lua",
        side = side,
        first = first,
        last = last,
        lines = { "a", "b" },
    }
end

--- Checks that the write `fn(conn, ...)`, sent as `method` to `url`, gives a refusal's error and status, and an unsent
--- failure's error with no status and `unsent`.
local function fails_as_given(method, url, fn, ...)
    local args = { ... }
    with_routes({ [method .. " " .. url] = { status = 403, err = "HTTP 403" } }, function()
        H.eq({ call(fn, CONN, unpack(args)) }, { nil, "HTTP 403", 403 })
    end)
    with_routes({ [method .. " " .. url] = { err = "curl failed (7)", unsent = true } }, function()
        H.eq({ call(fn, CONN, unpack(args)) }, { nil, "curl failed (7)", nil, true })
    end)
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
            local route = with_drafts({ ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = { fixture()[1] } } })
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
                H.eq(pack(call(Api.request, CONN, "POST", "/x", { a = 1 })), { n = 1 })
            end)
            H.eq(#requests, 1)
            H.eq({ requests[1].method, requests[1].url, requests[1].body }, { "POST", url, { a = 1 } })
        end,
    },
    {
        "Api.request passes unsent on",
        function()
            local url = "https://gitlab.example.com/api/v4/x"
            with_routes({ ["POST " .. url] = { err = "x", unsent = true } }, function()
                H.eq(pack(call(Api.request, CONN, "POST", "/x", { a = 1 })), { n = 4, nil, "x", nil, true })
            end)
        end,
    },
    {
        "sha1 of known strings",
        function()
            H.eq(LineCode.sha1("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
            H.eq(LineCode.sha1(""), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
            -- 56 bytes: the length no longer fits in the first block, so the padding takes a second.
            local long = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
            H.eq(LineCode.sha1(long), "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
        end,
    },
    {
        "a line code",
        function()
            H.eq(LineCode.encode("src/a.lua", nil, 12), "e440b67293404f0cea5627f24bca4290f4ada23c_0_12")
            H.eq(LineCode.encode("src/a.lua", 3, nil), "e440b67293404f0cea5627f24bca4290f4ada23c_3_0")
            H.eq(LineCode.encode("src/a.lua", 3, 4), "e440b67293404f0cea5627f24bca4290f4ada23c_3_4")
        end,
    },
    {
        "diff reads each changed file",
        function()
            local url = MR .. "/diffs?per_page=100&page=1"
            local files = {
                { old_path = "src/a.lua", new_path = "src/a.lua", diff = "@@ -1 +1 @@\n-a\n+b\n" },
                { old_path = "src/old.lua", new_path = "src/new.lua", renamed_file = true, diff = "" },
                { old_path = "big.txt", new_path = "big.txt", new_file = true, too_large = true, diff = "@@ x" },
                { old_path = "gone.txt", new_path = "gone.txt", deleted_file = true, collapsed = true, diff = "@@ y" },
            }
            for _, file in ipairs(files) do
                file.new_file = file.new_file or false
                file.deleted_file = file.deleted_file or false
                file.renamed_file = file.renamed_file or false
            end
            local requests = with_routes({ ["GET " .. url] = { status = 200, json = files } }, function()
                local function want(i, diff)
                    local f = files[i]
                    return {
                        old_path = f.old_path,
                        new_path = f.new_path,
                        new_file = f.new_file,
                        deleted_file = f.deleted_file,
                        renamed_file = f.renamed_file,
                        diff = diff,
                    }
                end
                H.eq({ call(GitLab.diff, CONN, OPEN) }, { { want(1, files[1].diff), want(2, ""), want(3), want(4) } })
            end)
            H.eq(urls(requests), { url })
            with_routes({}, function()
                H.eq({ call(GitLab.diff, CONN, OPEN) }, { nil, "HTTP 404", 404 })
            end)
        end,
    },
    {
        "post on one added line",
        function()
            local url = MR .. "/discussions"
            local answer = { id = "abc123", notes = { { id = 555, body = "a\nb" } } }
            local added = { new_line = 12, kind = "added" }
            local requests = with_routes({ ["POST " .. url] = { status = 201, json = answer } }, function()
                local result = call(GitLab.post, CONN, OPEN, draft("new", added, added))
                H.eq(result, { thread_id = "abc123", comment_id = 555 })
            end)
            H.eq({ #requests, requests[1].method, requests[1].url }, { 1, "POST", url })
            H.eq(requests[1].body, {
                body = "a\nb",
                position = {
                    position_type = "text",
                    base_sha = "b1",
                    start_sha = "s1",
                    head_sha = "h1",
                    old_path = "src/old.lua",
                    new_path = "src/a.lua",
                    new_line = 12,
                },
            })
            fails_as_given("POST", url, GitLab.post, OPEN, draft("new", added, added))
        end,
    },
    {
        "post on a range",
        function()
            local url = MR .. "/discussions"
            local answer = { id = "abc123", notes = { { id = 555 } } }
            local function code(old, new)
                return LineCode.encode("src/a.lua", old, new)
            end
            local function position(body)
                return body.position
            end
            local unmodified, added =
                { old_line = 4, new_line = 5, kind = "unmodified" }, { new_line = 8, kind = "added" }
            local removed, context =
                { old_line = 7, kind = "removed" }, { old_line = 9, new_line = 10, kind = "unmodified" }
            local requests = with_routes({ ["POST " .. url] = { status = 201, json = answer } }, function()
                call(GitLab.post, CONN, OPEN, draft("new", unmodified, added))
                call(GitLab.post, CONN, OPEN, draft("old", removed, context))
            end)
            local up = position(requests[1].body)
            H.eq({ up.old_line, up.new_line }, { nil, 8 })
            H.eq(up.line_range, {
                start = { line_code = code(4, 5), type = "old", old_line = 4, new_line = 5 },
                ["end"] = { line_code = code(nil, 8), type = "new", new_line = 8 },
            })
            local down = position(requests[2].body)
            H.eq({ down.old_line, down.new_line }, { 9, 10 })
            H.eq(down.line_range, {
                start = { line_code = code(7, nil), type = "old", old_line = 7 },
                ["end"] = { line_code = code(9, 10), type = "old", old_line = 9, new_line = 10 },
            })
            H.eq({ down.position_type, down.head_sha, down.old_path, down.new_path }, {
                "text",
                "h1",
                "src/old.lua",
                "src/a.lua",
            })
        end,
    },
    {
        "post whose answer names no discussion",
        function()
            local url = MR .. "/discussions"
            local added = { new_line = 12, kind = "added" }
            for _, answer in ipairs({ { notes = { { id = 555 } } }, { id = "abc123", notes = {} } }) do
                with_routes({ ["POST " .. url] = { status = 201, json = answer } }, function()
                    local got = pack(call(GitLab.post, CONN, OPEN, draft("new", added, added)))
                    H.eq({ got.n, got[1], type(got[2]) }, { 2, nil, "string" }, vim.inspect(answer))
                end)
            end
        end,
    },
    {
        "reply",
        function()
            local url = MR .. "/discussions/abc123/notes"
            local routes = { ["POST " .. url] = { status = 201, json = { id = 556, body = "a\nb" } } }
            local requests = with_routes(routes, function()
                H.eq(pack(call(GitLab.reply, CONN, OPEN, "abc123", { "a", "b" })), { n = 1, { comment_id = 556 } })
            end)
            H.eq({ #requests, requests[1].method, requests[1].url }, { 1, "POST", url })
            H.eq(requests[1].body, { body = "a\nb" })
            fails_as_given("POST", url, GitLab.reply, OPEN, "abc123", { "a" })
        end,
    },
    {
        "general comment",
        function()
            local url = MR .. "/notes"
            local routes = { ["POST " .. url] = { status = 201, json = { id = 557, body = "c" } } }
            local requests = with_routes(routes, function()
                H.eq(pack(call(GitLab.comment, CONN, OPEN, { "c", "", "d" })), { n = 1, { comment_id = 557 } })
            end)
            H.eq({ #requests, requests[1].method, requests[1].url }, { 1, "POST", url })
            H.eq(requests[1].body, { body = "c\n\nd" })
            fails_as_given("POST", url, GitLab.comment, OPEN, { "c" })
        end,
    },
    {
        "resolve",
        function()
            local url = MR .. "/discussions/abc123"
            local routes = { ["PUT " .. url] = { status = 200, json = { id = "abc123", resolved = true } } }
            local requests = with_routes(routes, function()
                H.eq(pack(call(GitLab.resolve, CONN, OPEN, "abc123", true)), { n = 1, {} })
                H.eq(pack(call(GitLab.resolve, CONN, OPEN, "abc123", false)), { n = 1, {} })
            end)
            H.eq({ #requests, requests[1].method, requests[1].url }, { 2, "PUT", url })
            H.eq({ requests[1].body, requests[2].body }, { { resolved = true }, { resolved = false } })
            fails_as_given("PUT", url, GitLab.resolve, OPEN, "abc123", true)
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
        "threads gives the discussions that map, in order, then asks for the draft notes",
        function()
            local d = fixture()
            local routes = with_drafts({ ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = d } })
            local requests = with_routes(routes, function()
                local list, err = call(GitLab.threads, CONN, REQUEST, "jon")
                H.eq(err, nil)
                H.eq(#list, 6)
                H.eq(list, mapped({ d[1], d[2], d[3], d[4], d[8], d[9] }))
            end)
            H.eq(urls(requests), { DISCUSSIONS .. "1", DRAFTS .. "1" })
        end,
    },
    {
        "threads reads every page until one has fewer than 100",
        function()
            local all = discussions(103)
            local routes = with_drafts({
                ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = vim.list_slice(all, 1, 100) },
                ["GET " .. DISCUSSIONS .. "2"] = { status = 200, json = vim.list_slice(all, 101, 103) },
            })
            local requests = with_routes(routes, function()
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, { mapped(all) })
            end)
            H.eq(urls(requests), { DISCUSSIONS .. "1", DISCUSSIONS .. "2", DRAFTS .. "1" })
        end,
    },
    {
        "threads asks for the page after a full one, and an empty page ends it",
        function()
            local all = discussions(100)
            local routes = with_drafts({
                ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = all },
                ["GET " .. DISCUSSIONS .. "2"] = { status = 200, json = {} },
            })
            local requests = with_routes(routes, function()
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, { mapped(all) })
            end)
            H.eq(urls(requests), { DISCUSSIONS .. "1", DISCUSSIONS .. "2", DRAFTS .. "1" })
        end,
    },
    {
        "threads appends a draft note on a discussion to its thread as the user's pending comment, with no time",
        function()
            local d = fixture()
            local drafts = {
                draft_note(901, "my\r\nreply", { discussion_id = d[1].id }),
                draft_note(902, "again", { discussion_id = d[1].id, position = d[1].notes[1].position }),
                -- A discussion not shown inline, and one not given at all.
                draft_note(903, "on a general discussion", { discussion_id = d[5].id }),
                draft_note(904, "on nothing given", { discussion_id = "f00d" }),
            }
            local routes = with_drafts({ ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = d } }, drafts)
            with_routes(routes, function()
                local list = call(GitLab.threads, CONN, REQUEST, "jon")
                local want = mapped({ d[1], d[2], d[3], d[4], d[8], d[9] })
                vim.list_extend(want[1].comments, {
                    { author = "You", lines = { "my", "reply" }, forge_id = 901, pending = true },
                    { author = "You", lines = { "again" }, forge_id = 902, pending = true },
                })
                H.eq(list, want)
            end)
        end,
    },
    {
        "threads gives a draft note on a line and on no discussion as a pending new review thread with a stand-in id",
        function()
            local image = { position_type = "image", new_path = "a.png", head_sha = "h1" }
            local drafts = {
                draft_note(905, "new\nthread", { position = draft_position() }),
                -- A general draft note, and one on an image: neither is on a line of the text.
                draft_note(906, "general"),
                draft_note(907, "image", { position = image }),
            }
            local routes = with_drafts({ ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = {} } }, drafts)
            with_routes(routes, function()
                local list = call(GitLab.threads, CONN, REQUEST, "jon")
                H.eq(#list, 1)
                local t = list[1]
                H.ok(t.id:match("^%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ%-pending%-905$"), t.id)
                H.ok(Format.is_id(t.id), t.id)
                t.id = nil
                H.eq(t, {
                    path = "src/a.lua",
                    side = "new",
                    first = 12,
                    last = 14,
                    base = { commit = "h1", path = "src/a.lua" },
                    resolved = false,
                    comments = { { author = "You", lines = { "new", "thread" }, forge_id = 905, pending = true } },
                    forge = {
                        name = "gitlab",
                        host = CONN.host,
                        repo = CONN.repo,
                        number = 7,
                        thread_id = "pending-905",
                        pending = true,
                        position = draft_position(),
                    },
                })
                H.eq(Map.stand_in(905), "pending-905")
            end)
        end,
    },
    {
        "threads gives nothing when the draft notes fail",
        function()
            local d = discussions(2)
            local routes = { ["GET " .. DISCUSSIONS .. "1"] = { status = 200, json = d } }
            routes["GET " .. DRAFTS .. "1"] = { err = "HTTP 500", status = 500 }
            with_routes(routes, function()
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, { nil, "HTTP 500", 500 })
            end)
            routes["GET " .. DRAFTS .. "1"] = { status = 200, json = { "not a draft note" } }
            with_routes(routes, function()
                H.eq({ call(GitLab.threads, CONN, REQUEST, "jon") }, { mapped(d) })
            end)
        end,
    },
    {
        "pending gives every draft note of the user's: on a discussion, on a line and general",
        function()
            local d = fixture()
            local drafts = {
                draft_note(901, "reply", { discussion_id = d[1].id }),
                draft_note(902, "positioned reply", { discussion_id = d[1].id, position = d[1].notes[1].position }),
                draft_note(905, "new\r\nthread", { position = draft_position() }),
                draft_note(906, "general"),
                { note = "no id" },
            }
            local requests = with_routes({ ["GET " .. DRAFTS .. "1"] = { status = 200, json = drafts } }, function()
                H.eq({ call(GitLab.pending, CONN, OPEN, "jon") }, {
                    {
                        { comment_id = 901, lines = { "reply" }, thread_id = d[1].id },
                        {
                            comment_id = 902,
                            lines = { "positioned reply" },
                            thread_id = d[1].id,
                            path = "src/a.lua",
                            side = "new",
                            first = 12,
                            last = 12,
                        },
                        {
                            comment_id = 905,
                            lines = { "new", "thread" },
                            thread_id = "pending-905",
                            path = "src/a.lua",
                            side = "new",
                            first = 12,
                            last = 14,
                        },
                        { comment_id = 906, lines = { "general" } },
                    },
                })
            end)
            H.eq(urls(requests), { DRAFTS .. "1" })
            with_routes({}, function()
                H.eq({ call(GitLab.pending, CONN, OPEN, "jon") }, { nil, "HTTP 404", 404 })
            end)
        end,
    },
    {
        "the provider can hold a general comment pending",
        function()
            H.eq(GitLab.pending_general, true)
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
