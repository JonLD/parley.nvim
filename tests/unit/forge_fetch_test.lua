local Carry = require("parley.carry")
local Config = require("parley.config")
local Fake = require("tests.forge_fake")
local Fetch = require("parley.forge.fetch")
local Flow = require("parley.forge.flow")
local Forge = require("parley.forge")
local Format = require("parley.format")
local H = require("tests.harness")
local HttpFake = require("tests.http_fake")
local Post = require("parley.forge.post")
local Store = require("parley.store")
local Threads = require("parley.threads")

-- A token no message would hold by chance.
local TOKEN = "s3cret-TOKEN"
-- `forge.token` with the token for each host of these tests.
local TOKENS = { ["forge.example"] = TOKEN, ["gitlab.example.com"] = TOKEN }
local REMOTE = "git@forge.example:group/repo.git"
local GONE = "not on Fake any more"

---@param n integer
---@param word string
---@return string[]
local function numbered(n, word)
    local out = {}
    for i = 1, n do
        out[i] = ("%s %d"):format(word, i)
    end
    return out
end

--- A project whose a.lua has two commits, "old 1..50" then "line 1..50", with its thread folder located, and the
--- forge options set with the token.
local function project()
    local p = H.project({ ["a.lua"] = numbered(50, "old") })
    p.old = H.git(p.root, "rev-parse", "HEAD")
    H.write(p.root .. "/a.lua", numbered(50, "line"))
    H.commit(p.root)
    p.head = H.git(p.root, "rev-parse", "HEAD")
    Config.setup({ dir = p.base, forge = { token = TOKENS, auto_fetch = false } })
    p.dir = assert(Store.locate(p.root)).dir
    return p
end

---@param fields? table
---@return parley.ForgeRequest
local function request(number, title, fields)
    local url = "https://forge.example/group/repo/" .. number
    return vim.tbl_extend("force", { number = number, title = title, url = url, state = "open" }, fields or {})
end

-- The request file `apply` is given.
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

--- Review thread `n` of request 7, a reviewer's note on line 5n of a.lua at the head commit.
---@return parley.ForgeThread
local function review_thread(p, n, number)
    return {
        id = ("20261202T1647%02dZ-d%d"):format(n, n),
        path = "a.lua",
        side = "new",
        first = 5 * n,
        last = 5 * n,
        base = { commit = p.head, path = "a.lua" },
        resolved = false,
        comments = {
            { author = "Rhea Viewer", time = "2026-12-02T16:47:00Z", lines = { "note " .. n }, forge_id = 100 * n },
        },
        forge = {
            name = "fake",
            host = "forge.example",
            repo = "group/repo",
            number = number or 7,
            thread_id = "d" .. n,
            position = { line = 5 * n },
        },
    }
end

--- Six review threads of request `number`, 7 by default: a plain one, a resolved one, one on the old side, one with
--- three comments, one on a range and one more.
---@param number? integer
---@return parley.ForgeThread[]
local function six(p, number)
    local list = {}
    for n = 1, 6 do
        list[n] = review_thread(p, n, number)
    end
    list[2].resolved = true
    list[3].side, list[3].base = "old", { commit = p.old, path = "a.lua" }
    local mine = { author = "You", time = "2026-12-02T17:00:00Z", lines = { "why?" }, forge_id = 401 }
    table.insert(list[4].comments, mine)
    table.insert(list[4].comments, { author = "Rhea Viewer", time = "2026-12-02T17:10:00Z", lines = { "because" } })
    list[5].last = 27
    return list
end

--- What the made-up forge answers: `requests`, and six review threads of whichever request is asked for, with
--- `fields` over that.
---@param requests parley.ForgeRequest[]
---@param fields? parley.FakeForgeSpec
---@return parley.FakeForgeSpec
local function serve(p, requests, fields)
    return vim.tbl_extend("force", {
        requests = requests,
        threads = function(asked)
            return six(p, asked.number)
        end,
    }, fields or {})
end

local function path_of(p, id)
    return p.dir .. "/" .. id .. ".md"
end

---@return string|nil
local function text_of(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    return text
end

--- The text and modification time of every file of the thread folder, by name.
local function folder(p)
    local out = {}
    if vim.fn.isdirectory(p.dir) == 1 then
        for name, kind in vim.fs.dir(p.dir) do
            if kind == "file" then
                local stat = assert(vim.uv.fs_stat(p.dir .. "/" .. name))
                out[name] = { text = text_of(p.dir .. "/" .. name), mtime = { stat.mtime.sec, stat.mtime.nsec } }
            end
        end
    end
    return out
end

---@return string[]
local function md_files(p)
    local out = {}
    for name in pairs(folder(p)) do
        if vim.endswith(name, ".md") then
            table.insert(out, name)
        end
    end
    table.sort(out)
    return out
end

local function on_disk(p, id)
    local thread, _, err = Store.read(p.dir, id)
    return assert(thread, err or ("no file for " .. id))
end

--- Changes the thread file `id` as Neovim or the tool would.
local function change(p, id, fn)
    assert(Store.update(p.dir, id, function(thread)
        fn(thread)
        return thread, Store.quote(p.dir, thread)
    end))
end

--- Runs `body` with the made-up forge installed, then takes it away.
local function with_fake(spec, body)
    Fake.install(spec)
    local ok, err = pcall(body)
    Fake.uninstall()
    assert(ok, err)
end

local function count(names)
    return vim.tbl_count(names)
end

---@return parley.FetchResult
local function apply(p, list)
    return Forge.apply(p.dir, REQUEST, list)
end

-- A forge stamp of a draft for the made-up forge's group/repo.
local STAMP = { name = "fake", host = "forge.example", repo = "group/repo" }
-- When the fetches settling a post start, and two post times: more than a minute before that, and less.
local STARTED = "2026-12-08T10:01:10Z"
local LONG_AGO = "2026-12-08T10:00:00Z"
local JUST_NOW = "2026-12-08T10:01:00Z"

--- Applies `list` as a fetch that started at `started` does.
---@return parley.FetchResult
local function settle(p, list, started)
    return Forge.apply(p.dir, REQUEST, list, { started = started })
end

--- Marks thread file `id` as posting `lines` at `at`, with `fields` over that, and gives it the reply `lines`.
---@return parley.Posting
local function mark_posting(p, id, lines, at, fields)
    local posting = vim.tbl_extend("force", { lines = lines, at = at }, fields or {})
    change(p, id, function(thread)
        thread.reply, thread.posting = vim.deepcopy(lines), posting
    end)
    return posting
end

--- A review draft on `spec`'s lines of a.lua (or `spec.path`), stamped with the made-up forge, with `lines` posting
--- at `at` to request 7 at `paths` (its path when nil).
---@return parley.Thread
local function posting_draft(p, spec, lines, at, paths)
    local seeded = H.seed(p, vim.tbl_extend("force", { path = "a.lua", kind = "review", forge = STAMP }, spec))
    Config.setup({ dir = p.base, forge = { token = TOKENS, auto_fetch = false } })
    mark_posting(p, seeded.id, lines, at, { paths = paths or { seeded.path }, number = 7 })
    return on_disk(p, seeded.id)
end

--- Review thread `n` of request 7, on line 5n of `path`, whose first comment is yours, `lines`.
---@return parley.ForgeThread
local function yours(p, n, lines, path)
    local thread = review_thread(p, n)
    thread.path = path or thread.path
    thread.comments = { { author = "You", time = "2026-12-08T10:01:05Z", lines = lines, forge_id = 100 * n } }
    return thread
end

--- A pending comment of yours with forge id `forge_id`, as a provider gives it: with no time.
---@return parley.ForgeComment
local function pending_comment(lines, forge_id)
    return { author = "You", lines = lines, forge_id = forge_id, pending = true }
end

--- Review thread `n` of request 7 as a pending new one: on line 5n of `path`, holding your pending comment `lines`,
--- with the stand-in id "pending-<n>".
---@return parley.ForgeThread
local function pending_thread(p, n, lines, path)
    local thread = yours(p, n, lines, path)
    thread.comments = { pending_comment(lines, 100 * n) }
    thread.forge.thread_id, thread.forge.pending = "pending-" .. n, true
    return thread
end

--- Runs `body` with `Format.now` giving `now`.
local function at_time(now, body)
    local real = Format.now
    Format.now = function()
        return now
    end
    local ok, err = pcall(body)
    Format.now = real
    assert(ok, err)
end

-- The notifications of the test running, as { msg, level }.
local notes = {}

---@param text any
---@return boolean
local function holds_token(text)
    return tostring(text):find(TOKEN, 1, true) ~= nil
end

--- Runs `body` with every notification kept in `notes`, then checks that none held the token.
local function noting(body, ...)
    notes = {}
    local leaked = false
    local notify = vim.notify
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
        leaked = leaked or holds_token(msg)
    end
    local ok, err = pcall(body, ...)
    vim.notify = notify
    assert(ok, err)
    H.eq(leaked, false, "a message held the token")
end

--- Runs `body` with a project whose `origin` is `remote` (`REMOTE` when nil, none when false) and branch `main`, its
--- a.lua open and every notification kept in `notes`, none holding the token; then takes the made-up forge away,
--- which `body` installs, and puts everything back.
local function with_fetch(remote, body)
    local p = project()
    if remote ~= false then
        H.git(p.root, "remote", "add", "origin", remote or REMOTE)
    end
    vim.cmd.edit(vim.fn.fnameescape(p.root .. "/a.lua"))
    p.buf = vim.api.nvim_get_current_buf()
    local select = vim.ui.select
    local ok, err = pcall(noting, body, p)
    Fake.uninstall()
    vim.ui.select = select
    vim.cmd("silent! %bwipeout!")
    Config.setup()
    assert(ok, err)
end

--- Fetches for `p`'s a.lua, or for its thread folder with no checkout when `by_folder` is set, and waits for `done`,
--- which must be called once and not with the token; returns what it was given.
---@return parley.FetchResult|nil, string|nil
local function fetch(p, opts, by_folder)
    local calls, result, err = 0, nil, nil
    opts = vim.tbl_extend("force", opts or {}, {
        done = function(r, e)
            calls, result, err = calls + 1, r, e
        end,
    })
    if by_folder then
        Fetch.dir(p.dir, opts)
    else
        Forge.fetch(p.buf, opts)
    end
    H.ok(
        vim.wait(5000, function()
            return calls > 0
        end),
        "the fetch did not finish"
    )
    vim.wait(20)
    H.eq(calls, 1, "done was called " .. calls .. " times")
    H.eq(err ~= nil and holds_token(err), false, "the fetch's error holds the token")
    return result, err
end

--- Starts a fetch for `p`'s a.lua without waiting for it, and returns the record of its `done` calls: how many, and
--- the last result and error.
---@return { calls: integer, result: parley.FetchResult|nil, err: string|nil }
local function start_fetch(p, opts)
    local ended = { calls = 0 }
    Forge.fetch(
        p.buf,
        vim.tbl_extend("force", opts or {}, {
            done = function(result, err)
                ended.calls, ended.result, ended.err = ended.calls + 1, result, err
            end,
        })
    )
    return ended
end

--- What the made-up forge answers, holding each list of review threads until the test gives it: three review
--- threads the first time it is asked for them, six after that.
---@return parley.FakeForgeSpec
local function three_then_six(p)
    local asked = 0
    return serve(p, { request(7, "First") }, {
        hold = "threads",
        threads = function(given)
            asked = asked + 1
            local list = six(p, given.number)
            return asked == 1 and vim.list_slice(list, 1, 3) or list
        end,
    })
end

---@return string[]
local function messages()
    return vim.tbl_map(function(note)
        return note[1]
    end, notes)
end

---@return string[]
local function call_names(from)
    local out = {}
    for i = from or 1, #Fake.calls do
        table.insert(out, Fake.calls[i][1])
    end
    return out
end

--- A function for `forge.token` that counts its calls in `counter.n`.
local function counting(counter)
    counter.n = 0
    return function()
        counter.n = counter.n + 1
        return TOKEN
    end
end

local function set_token(token)
    Config.setup({ dir = Config.dir, forge = { token = token, auto_fetch = false } })
end

--- Sets the forge options with the first-open fetch on, or off when `auto_fetch` is false.
local function set_auto(token, auto_fetch)
    Config.setup({ dir = Config.dir, forge = { token = token, auto_fetch = auto_fetch ~= false } })
end

--- Opens `rel` of `p`'s checkout as the first-open fetch sees a file opened: read into a buffer and attached.
---@return integer buf
local function open_file(p, rel)
    vim.cmd.edit(vim.fn.fnameescape(p.root .. "/" .. rel))
    local buf = vim.api.nvim_get_current_buf()
    H.ok(Threads.attach(buf), rel .. " is not attached")
    return buf
end

--- Runs `body` with `module[name]` wrapped to count its calls in `counter.n`, then puts it back.
local function counting_calls(module, name, counter, body)
    local original = module[name]
    counter.n = 0
    module[name] = function(...)
        counter.n = counter.n + 1
        return original(...)
    end
    local ok, err = pcall(body)
    module[name] = original
    assert(ok, err)
end

--- Waits until `cond()` holds, for up to 5 seconds, then a little longer for anything that would follow.
local function wait_for(cond, msg)
    H.ok(vim.wait(5000, cond), msg)
    vim.wait(100)
end

return {
    {
        "a first apply writes one thread file for each review thread, with the lines it is on",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local result = apply(p, list)
                H.eq(
                    { result.total, result.new, result.changed, result.removed, result.kept, result.hidden },
                    { 6, 6, 0, 0, 0, 0 }
                )
                H.eq(result.errors, {})
                H.eq(count(result.names), 6)
                for _, given in ipairs(list) do
                    H.ok(result.names[given.id .. ".md"], given.id)
                    local thread = on_disk(p, given.id)
                    H.eq(thread.kind, "review")
                    for _, k in ipairs({ "path", "side", "first", "last", "base", "resolved", "comments", "forge" }) do
                        H.eq(thread[k], given[k], given.id .. " " .. k)
                    end
                    H.eq(thread.outdated, false)
                    H.eq(thread.reply, nil)
                end
                local word = { new = "line", old = "old" }
                for _, given in ipairs(list) do
                    local quote = numbered(50, word[given.side])
                    local lines = vim.list_slice(quote, given.first, given.last)
                    H.has(text_of(path_of(p, given.id)), "```\n" .. table.concat(lines, "\n") .. "\n```")
                end
            end)
        end,
    },
    {
        "an apply reads the commit texts of its review threads with one git process",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local system, gits = vim.system, {}
                vim.system = function(cmd, ...)
                    if cmd[1] == "git" then
                        table.insert(gits, cmd[4])
                    end
                    return system(cmd, ...)
                end
                local ok, err = pcall(apply, p, list)
                vim.system = system
                assert(ok, err)
                H.eq(gits, { "cat-file" })
                H.eq(#md_files(p), 6)
            end)
        end,
    },
    {
        "a second apply of the same review threads changes no file",
        function()
            local p = project()
            with_fake({}, function()
                apply(p, six(p))
                local before = folder(p)
                vim.wait(20)
                local result = apply(p, six(p))
                H.eq(folder(p), before)
                H.eq(result.names, {})
                H.eq({ result.total, result.new, result.changed, result.removed }, { 6, 0, 0, 0 })
            end)
        end,
    },
    {
        "an unsent reply stays beside a comment the forge adds",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                change(p, id, function(thread)
                    thread.reply = { "my draft" }
                end)
                local more = { author = "Rhea Viewer", time = "2026-12-02T18:00:00Z", lines = { "more" } }
                table.insert(list[1].comments, more)
                local result = apply(p, list)
                H.eq({ result.new, result.changed }, { 0, 1 })
                H.eq(result.names, { [id .. ".md"] = true })
                local thread = on_disk(p, id)
                H.eq(thread.reply, { "my draft" })
                H.eq(thread.comments, list[1].comments)
            end)
        end,
    },
    {
        "an unsent reply keeps its posting and changed-by-Claude marks beside a comment the forge adds",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                local posting = { lines = { "my draft" }, at = "2026-12-02T17:59:00Z" }
                change(p, id, function(thread)
                    thread.reply, thread.posting = { "my draft" }, posting
                end)
                local more = { author = "Rhea Viewer", time = "2026-12-02T18:00:00Z", lines = { "more" } }
                table.insert(list[1].comments, more)
                apply(p, list)
                H.eq({ on_disk(p, id).posting, on_disk(p, id).changed_by_claude }, { posting, nil })
                change(p, id, function(thread)
                    thread.posting, thread.changed_by_claude = nil, true
                end)
                table.insert(
                    list[1].comments,
                    { author = "Rhea Viewer", time = "2026-12-02T18:10:00Z", lines = { "+" } }
                )
                apply(p, list)
                H.eq({ on_disk(p, id).posting, on_disk(p, id).changed_by_claude }, { nil, true })
                H.eq(on_disk(p, id).comments, list[1].comments)
            end)
        end,
    },
    {
        "a reply that may have been posted is found",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                mark_posting(p, id, { "hello" }, JUST_NOW)
                local mine = { author = "You", time = "2026-12-08T10:01:05Z", lines = { "hello" }, forge_id = 900 }
                table.insert(list[1].comments, mine)
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found, result.new, result.changed }, { 1, 0, 0, 1 })
                H.eq(result.names, { [id .. ".md"] = true })
                local thread = on_disk(p, id)
                H.eq({ thread.reply, thread.posting }, { nil, nil })
                H.eq(thread.comments, list[1].comments)
            end)
        end,
    },
    {
        "a new thread that may have been posted is found and takes its thread id",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local draft = posting_draft(p, { first = 12 }, { "hello" }, JUST_NOW)
                local before = md_files(p)
                -- The forge puts it on line 35, not 12: only the path and the text are compared.
                local mine = yours(p, 7, { "hello" })
                table.insert(list, mine)
                local result = settle(p, list, STARTED)
                H.eq(result.errors, {})
                H.eq({ result.found, result.not_found, result.new, result.changed }, { 1, 0, 0, 1 })
                H.eq(result.names, { [draft.id .. ".md"] = true })
                H.eq(md_files(p), before)
                local thread = on_disk(p, draft.id)
                H.eq({ thread.forge.thread_id, thread.forge.number }, { "d7", 7 })
                H.eq({ thread.reply, thread.posting }, { nil, nil })
                H.eq(thread.comments, mine.comments)
                H.eq({ thread.first, thread.last, thread.base }, { 35, 35, mine.base })
                -- The next fetch finds the file by its thread id.
                result = settle(p, list, STARTED)
                H.eq({ result.found, result.new, result.changed }, { 0, 0, 0 })
                H.eq(md_files(p), before)
            end)
        end,
    },
    {
        "a post found under the file's other path settles",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                -- A draft on the old side of old.lua, renamed to a.lua, comes back on the new side of a.lua.
                local spec = { path = "old.lua", side = "old", text = numbered(20, "x"), first = 4 }
                local draft = posting_draft(p, spec, { "hello" }, LONG_AGO, { "a.lua", "old.lua" })
                -- Your same text on a path the post did not name is another comment.
                table.insert(list, yours(p, 8, { "hello" }, "b.lua"))
                table.insert(list, yours(p, 7, { "hello" }, "a.lua"))
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found, result.new }, { 1, 0, 1 })
                local thread = on_disk(p, draft.id)
                H.eq({ thread.forge.thread_id, thread.path, thread.side }, { "d7", "a.lua", "new" })
                H.eq(thread.posting, nil)
                H.eq(on_disk(p, list[7].id).forge.thread_id, "d8")
            end)
        end,
    },
    {
        "lines compare without trailing blanks and with CRLF as LF",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                mark_posting(p, id, { "hello", "world" }, LONG_AGO)
                local mine = { author = "You", time = "2026-12-08T10:01:05Z", lines = { "hello\r\nworld", "", " " } }
                table.insert(list[1].comments, mine)
                local draft = posting_draft(p, { first = 12 }, { "one", "two", "" }, LONG_AGO)
                table.insert(list, yours(p, 7, { "one\r", "two\r" }))
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 2, 0 })
                H.eq({ on_disk(p, id).reply, on_disk(p, id).posting }, { nil, nil })
                H.eq({ on_disk(p, draft.id).forge.thread_id, on_disk(p, draft.id).posting }, { "d7", nil })
            end)
        end,
    },
    {
        "a miss a minute after the post clears the mark",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                mark_posting(p, id, { "hello" }, LONG_AGO)
                local draft = posting_draft(p, { first = 12 }, { "hi" }, LONG_AGO)
                -- Your comment with other text, and a review thread of yours on the draft's path with other text.
                table.insert(list[1].comments, { author = "You", time = LONG_AGO, lines = { "hello there" } })
                table.insert(list, yours(p, 7, { "hi there" }))
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found, result.new }, { 0, 2, 1 })
                H.ok(result.names[id .. ".md"] and result.names[draft.id .. ".md"], "a file was not written")
                H.eq({ on_disk(p, id).reply, on_disk(p, id).posting }, { { "hello" }, nil })
                H.eq({ on_disk(p, draft.id).reply, on_disk(p, draft.id).posting }, { { "hi" }, nil })
                H.eq(on_disk(p, draft.id).forge, STAMP)
            end)
        end,
    },
    {
        "a miss within a minute keeps it",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                local reply = mark_posting(p, id, { "hello" }, JUST_NOW)
                local draft = posting_draft(p, { first = 12 }, { "hi" }, JUST_NOW)
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 0, 0 })
                H.eq(on_disk(p, id).posting, reply)
                H.eq(on_disk(p, draft.id).posting, draft.posting)
                -- Nor does a miss count when the fetch's start is not known.
                draft = posting_draft(p, { first = 14 }, { "hi" }, LONG_AGO)
                result = apply(p, list)
                H.eq({ result.found, result.not_found }, { 0, 0 })
                H.eq(on_disk(p, draft.id).posting, draft.posting)
            end)
        end,
    },
    {
        "a general comment's mark is never settled",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local lines = { "On `a.lua` line 12:", "", "hello" }
                local draft = posting_draft(p, { first = 12 }, { "hello" }, LONG_AGO)
                change(p, draft.id, function(thread)
                    thread.posting = { lines = lines, at = LONG_AGO, general = true }
                end)
                table.insert(list, yours(p, 7, lines))
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found, result.new }, { 0, 0, 1 })
                H.eq(on_disk(p, draft.id).posting, { lines = lines, at = LONG_AGO, general = true })
                H.eq(on_disk(p, draft.id).reply, { "hello" })
            end)
        end,
    },
    {
        "a reply is found only as a comment of yours the file does not hold yet",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                -- Review thread d4 holds your "why?" already, forge id 401.
                local id = list[4].id
                mark_posting(p, id, { "why?" }, LONG_AGO)
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 0, 1 })
                H.eq({ on_disk(p, id).reply, on_disk(p, id).posting }, { { "why?" }, nil })
                -- Posted again, it comes with a forge id the file lacks.
                mark_posting(p, id, { "why?" }, LONG_AGO)
                table.insert(list[4].comments, { author = "You", time = JUST_NOW, lines = { "why?" }, forge_id = 402 })
                result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 1, 0 })
                H.eq({ on_disk(p, id).reply, on_disk(p, id).posting }, { nil, nil })
                -- With no forge ids, a comment more than the file holds is the one posted.
                local d1 = list[1]
                d1.comments[1].forge_id = nil
                table.insert(d1.comments, { author = "You", time = LONG_AGO, lines = { "ok" } })
                apply(p, list)
                mark_posting(p, d1.id, { "ok" }, LONG_AGO)
                result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 0, 1 })
                mark_posting(p, d1.id, { "ok" }, LONG_AGO)
                table.insert(d1.comments, { author = "You", time = JUST_NOW, lines = { "ok" } })
                result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 1, 0 })
                H.eq({ on_disk(p, d1.id).reply, on_disk(p, d1.id).posting }, { nil, nil })
            end)
        end,
    },
    {
        "of two drafts with the same text, the one on the review thread's lines takes it",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local first = posting_draft(p, { first = 12 }, { "same" }, LONG_AGO)
                local second = posting_draft(p, { first = 35 }, { "same" }, LONG_AGO)
                -- Review thread d7 is on line 35.
                table.insert(list, yours(p, 7, { "same" }))
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found, result.new }, { 1, 1, 0 })
                H.eq({ on_disk(p, second.id).forge.thread_id, on_disk(p, second.id).posting }, { "d7", nil })
                H.eq({ on_disk(p, first.id).forge, on_disk(p, first.id).reply }, { STAMP, { "same" } })
                H.eq(on_disk(p, first.id).posting, nil)
            end)
        end,
    },
    {
        "a mark for another request is left alone",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local draft = posting_draft(p, { first = 12 }, { "hello" }, LONG_AGO)
                change(p, draft.id, function(thread)
                    thread.posting.number = 9
                end)
                local unnumbered = posting_draft(p, { first = 14 }, { "hi" }, LONG_AGO)
                change(p, unnumbered.id, function(thread)
                    thread.posting.number = nil
                end)
                table.insert(list, yours(p, 7, { "hello" }))
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found, result.new }, { 0, 0, 1 })
                H.eq(on_disk(p, draft.id).posting.number, 9)
                H.eq(on_disk(p, draft.id).forge, STAMP)
                H.eq(on_disk(p, unnumbered.id).posting.lines, { "hi" })
            end)
        end,
    },
    {
        "a pending comment's time is kept across fetches",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                table.insert(list[1].comments, pending_comment({ "later" }, 901))
                table.insert(list, pending_thread(p, 7, { "hello" }))
                at_time("2026-12-08T10:00:00Z", function()
                    apply(p, list)
                end)
                local written = { author = "You", time = "2026-12-08T10:00:00Z", lines = { "later" }, forge_id = 901 }
                written.pending = true
                H.eq(on_disk(p, list[1].id).comments[2], written)
                H.eq(on_disk(p, list[7].id).comments[1].time, "2026-12-08T10:00:00Z")
                local before = folder(p)
                local result
                at_time("2026-12-08T11:00:00Z", function()
                    result = apply(p, list)
                end)
                H.eq({ result.new, result.changed }, { 0, 0 })
                H.eq(result.names, {})
                H.eq(folder(p), before)
                -- A pending comment the file does not hold yet takes now.
                table.insert(list[1].comments, pending_comment({ "more" }, 902))
                at_time("2026-12-08T11:00:00Z", function()
                    result = apply(p, list)
                end)
                H.eq(result.changed, 1)
                local comments = on_disk(p, list[1].id).comments
                H.eq({ comments[2].time, comments[3].time }, { "2026-12-08T10:00:00Z", "2026-12-08T11:00:00Z" })
            end)
        end,
    },
    {
        "a pending comment being edited is left out",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                table.insert(list[1].comments, pending_comment({ "first try" }, 901))
                table.insert(list[1].comments, pending_comment({ "another" }, 902))
                apply(p, list)
                local id = list[1].id
                -- `:Parley edit` takes comment 901 back into the reply.
                change(p, id, function(thread)
                    table.remove(thread.comments, 2)
                    thread.reply, thread.editing = { "first try" }, { comment_id = 901 }
                end)
                local before = folder(p)
                local result = apply(p, list)
                H.eq({ result.new, result.changed }, { 0, 0 })
                H.eq(folder(p), before)
                local function forge_ids(thread)
                    return vim.tbl_map(function(comment)
                        return comment.forge_id
                    end, thread.comments)
                end
                -- A comment the forge adds is written, and the edit is kept.
                local more =
                    { author = "Rhea Viewer", time = "2026-12-08T10:00:00Z", lines = { "more" }, forge_id = 903 }
                table.insert(list[1].comments, more)
                result = apply(p, list)
                H.eq(result.changed, 1)
                local thread = on_disk(p, id)
                H.eq(forge_ids(thread), { 100, 902, 903 })
                H.eq({ thread.reply, thread.editing }, { { "first try" }, { comment_id = 901 } })
            end)
        end,
    },
    {
        "a pending new review thread is carried over its submit",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local pending = pending_thread(p, 7, { "hello" })
                table.insert(list, pending)
                apply(p, list)
                local id = pending.id
                H.eq({ on_disk(p, id).forge.thread_id, on_disk(p, id).forge.pending }, { "pending-7", true })
                -- A reply that may have been posted is settled in the same fetch.
                mark_posting(p, id, { "and more" }, LONG_AGO)
                -- Submitted, it is published as review thread d8 on line 40, the reply in it. Your same text on
                -- another path, given first, is another review thread.
                list[7] = yours(p, 9, { "hello" }, "b.lua")
                list[8] = yours(p, 8, { "hello" })
                table.insert(
                    list[8].comments,
                    { author = "You", time = JUST_NOW, lines = { "and more" }, forge_id = 801 }
                )
                local before = md_files(p)
                local result = settle(p, list, STARTED)
                H.eq(result.errors, {})
                H.eq({ result.new, result.changed, result.removed, result.kept }, { 1, 1, 0, 0 })
                H.eq({ result.found, result.not_found }, { 1, 0 })
                local thread = on_disk(p, id)
                H.eq({ thread.forge.thread_id, thread.forge.pending }, { "d8", nil })
                H.eq({ thread.comments, thread.reply, thread.posting }, { list[8].comments, nil, nil })
                H.eq({ thread.path, thread.first, thread.last, thread.base }, { "a.lua", 40, 40, list[8].base })
                table.insert(before, list[7].id .. ".md")
                table.sort(before)
                H.eq(md_files(p), before)
                H.eq(on_disk(p, list[7].id).forge.thread_id, "d9")
                -- The next fetch finds the file by its thread id.
                result = apply(p, list)
                H.eq({ result.new, result.changed, result.removed }, { 0, 0, 0 })
                H.eq(md_files(p), before)
            end)
        end,
    },
    {
        "two pending new review threads with the same text never take one review thread",
        function()
            -- Both published: each file takes one.
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local first, second = pending_thread(p, 7, { "same" }), pending_thread(p, 8, { "same" })
                list[7], list[8] = first, second
                apply(p, list)
                list[7], list[8] = yours(p, 9, { "same" }), yours(p, 10, { "same" })
                local result = apply(p, list)
                H.eq({ result.new, result.changed, result.removed }, { 0, 2, 0 })
                H.eq({ on_disk(p, first.id).forge.thread_id, on_disk(p, second.id).forge.thread_id }, { "d9", "d10" })
                H.eq(#md_files(p), 8)
            end)
            -- One published: the first by id takes it, and the other is gone.
            p = project()
            with_fake({}, function()
                local list = six(p)
                local first, second = pending_thread(p, 7, { "same" }), pending_thread(p, 8, { "same" })
                list[7], list[8] = first, second
                apply(p, list)
                list[7], list[8] = yours(p, 9, { "same" }), nil
                local result = apply(p, list)
                H.eq({ result.new, result.changed, result.removed }, { 0, 1, 1 })
                H.eq(on_disk(p, first.id).forge.thread_id, "d9")
                H.eq(text_of(path_of(p, second.id)), nil)
                H.eq(#md_files(p), 7)
            end)
        end,
    },
    {
        "two pending new review threads with the same text on one path each take the one on their own lines",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                -- On lines 35 and 40 of a.lua.
                local first, second = pending_thread(p, 7, { "same" }), pending_thread(p, 8, { "same" })
                list[7], list[8] = first, second
                apply(p, list)
                -- Published on the same lines, given in the other order.
                local on_35, on_40 = yours(p, 9, { "same" }), yours(p, 10, { "same" })
                on_35.first, on_35.last, on_40.first, on_40.last = 35, 35, 40, 40
                list[7], list[8] = on_40, on_35
                local result = apply(p, list)
                H.eq({ result.new, result.changed, result.removed }, { 0, 2, 0 })
                H.eq({ on_disk(p, first.id).forge.thread_id, on_disk(p, second.id).forge.thread_id }, { "d9", "d10" })
                H.eq(#md_files(p), 8)
            end)
        end,
    },
    {
        "a pending new review thread gone from the forge is removed",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local pending, kept = pending_thread(p, 7, { "hello" }), pending_thread(p, 8, { "hi" })
                list[7], list[8] = pending, kept
                apply(p, list)
                change(p, kept.id, function(thread)
                    thread.reply = { "unsent" }
                end)
                -- Deleted on the web: your same text on another path is another review thread.
                list[7], list[8] = yours(p, 9, { "hello" }, "b.lua"), nil
                local result = apply(p, list)
                H.eq({ result.new, result.changed, result.removed, result.kept }, { 1, 0, 1, 1 })
                H.eq(text_of(path_of(p, pending.id)), nil)
                local thread = on_disk(p, kept.id)
                H.eq({ thread.forge.thread_id, thread.outdated, thread.reply }, { "pending-8", GONE, { "unsent" } })
            end)
        end,
    },
    {
        "an unknown pending post settles against the pending comments",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                mark_posting(p, id, { "hello" }, LONG_AGO, { pending = true })
                table.insert(list[1].comments, pending_comment({ "hello" }, 900))
                local draft = posting_draft(p, { first = 12 }, { "hi" }, LONG_AGO)
                change(p, draft.id, function(thread)
                    thread.posting.pending = true
                end)
                table.insert(list, pending_thread(p, 7, { "hi" }))
                local before = md_files(p)
                local result = settle(p, list, STARTED)
                H.eq(result.errors, {})
                H.eq({ result.found, result.not_found, result.new, result.changed }, { 2, 0, 0, 2 })
                H.eq(md_files(p), before)
                local thread = on_disk(p, id)
                H.eq({ thread.reply, thread.posting }, { nil, nil })
                H.eq({ thread.comments[2].forge_id, thread.comments[2].pending }, { 900, true })
                thread = on_disk(p, draft.id)
                H.eq({ thread.reply, thread.posting }, { nil, nil })
                H.eq({ thread.forge.thread_id, thread.forge.pending }, { "pending-7", true })
                H.eq({ thread.comments[1].lines, thread.comments[1].pending }, { { "hi" }, true })
            end)
        end,
    },
    {
        "an unknown edit settles when the comment holds the new text",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                table.insert(list[1].comments, pending_comment({ "old text" }, 901))
                apply(p, list)
                local id = list[1].id
                -- `:Parley edit` took comment 901 into the reply, and its post's outcome is not known.
                local function edit(at)
                    change(p, id, function(thread)
                        thread.comments = vim.tbl_filter(function(comment)
                            return comment.forge_id ~= 901
                        end, thread.comments)
                        thread.reply, thread.editing = { "new text" }, { comment_id = 901 }
                        thread.posting = { lines = { "new text" }, at = at, pending = true, comment_id = 901 }
                    end)
                end
                -- Within a minute, the comment's old text keeps the mark.
                edit(JUST_NOW)
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 0, 0 })
                H.eq(on_disk(p, id).posting.comment_id, 901)
                -- A minute on, it is missed: the mark goes, the reply and the edit stay, and the comment is left out.
                edit(LONG_AGO)
                result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 0, 1 })
                local thread = on_disk(p, id)
                H.eq({ thread.posting, thread.reply, thread.editing }, { nil, { "new text" }, { comment_id = 901 } })
                H.eq(#thread.comments, 1)
                -- Another comment of yours with the new text is not the edit.
                edit(LONG_AGO)
                table.insert(list[1].comments, pending_comment({ "new text" }, 902))
                result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 0, 1 })
                H.eq(on_disk(p, id).editing, { comment_id = 901 })
                table.remove(list[1].comments)
                -- The comment holding the new text: found, and the mark, the reply and the edit go.
                edit(LONG_AGO)
                list[1].comments[2].lines = { "new text" }
                result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 1, 0 })
                thread = on_disk(p, id)
                H.eq({ thread.posting, thread.reply, thread.editing }, { nil, nil, nil })
                local comment = thread.comments[2]
                H.eq({ comment.forge_id, comment.lines, comment.pending }, { 901, { "new text" }, true })
            end)
        end,
    },
    {
        "an unknown edit is found by id and text, past a published comment that shares the pending one's id",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local published =
                    { author = "Rhea Viewer", time = "2026-12-08T09:00:00Z", lines = { "x" }, forge_id = 901 }
                table.insert(list[1].comments, published)
                table.insert(list[1].comments, pending_comment({ "old text" }, 901))
                apply(p, list)
                local id = list[1].id
                change(p, id, function(thread)
                    table.remove(thread.comments)
                    thread.reply, thread.editing = { "new text" }, { comment_id = 901 }
                    thread.posting = { lines = { "new text" }, at = JUST_NOW, pending = true, comment_id = 901 }
                end)
                list[1].comments[3].lines = { "new text" }
                local result = settle(p, list, STARTED)
                H.eq({ result.found, result.not_found }, { 1, 0 })
                local thread = on_disk(p, id)
                H.eq({ thread.posting, thread.reply, thread.editing }, { nil, nil, nil })
                H.eq({ thread.comments[3].lines, thread.comments[3].pending }, { { "new text" }, true })
            end)
        end,
    },
    {
        "a posting mark left by a restart is settled by a fetch",
        function()
            with_fetch(nil, function(p)
                local mine = yours(p, 7, { "hello" })
                Fake.install(serve(p, { request(7, "First") }, {
                    threads = function()
                        local list = six(p)
                        table.insert(list, mine)
                        return list
                    end,
                }))
                local draft = posting_draft(p, { first = 12 }, { "hello" }, LONG_AGO)
                -- Neovim starts again with the mark in the file and no post running.
                Threads.reload()
                Threads.all(p.dir)
                local live = assert(Threads.get(p.dir, draft.id))
                H.eq(live.rt.post_running, nil)
                H.eq({ Post.can(live) }, { false, "this draft may have been posted: the next fetch will tell" })
                local result = assert(fetch(p))
                H.eq({ result.found, result.not_found, result.new }, { 1, 0, 6 })
                H.eq(messages(), { "parley: fetched #7: 7 review threads, 6 new, 1 changed, 1 post found on Fake" })
                H.eq(on_disk(p, draft.id).posting, nil)
                live = assert(Threads.get(p.dir, draft.id))
                H.eq({ live.posting, live.reply, live.forge.thread_id }, { nil, nil, "d7" })
            end)
        end,
    },
    {
        "a fetch after a write says what settling found",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }))
                fetch(p)
                local mine = yours(p, 7, { "hello" })
                Fake.install(serve(p, { request(7, "First") }, {
                    threads = function()
                        local list = six(p)
                        table.insert(list, mine)
                        return list
                    end,
                }))
                local found = posting_draft(p, { first = 12 }, { "hello" }, LONG_AGO)
                local missed = posting_draft(p, { first = 14 }, { "gone" }, LONG_AGO)
                notes = {}
                local result = assert(fetch(p, { after_write = true }, true))
                H.eq({ result.found, result.not_found }, { 1, 1 })
                H.eq(notes, {
                    {
                        "parley: 1 post found on Fake, 1 post not found: it can be posted again",
                        vim.log.levels.WARN,
                    },
                })
                H.eq(on_disk(p, found.id).forge.thread_id, "d7")
                H.eq({ on_disk(p, missed.id).reply, on_disk(p, missed.id).posting }, { { "gone" }, nil })
                -- A post found, and none missed, is said as news, not as a problem.
                local again = posting_draft(p, { first = 16 }, { "again" }, LONG_AGO)
                Fake.install(serve(p, { request(7, "First") }, {
                    threads = function()
                        local list = six(p)
                        table.insert(list, mine)
                        table.insert(list, yours(p, 8, { "again" }))
                        return list
                    end,
                }))
                notes = {}
                fetch(p, { after_write = true }, true)
                H.eq(notes, { { "parley: 1 post found on Fake", vim.log.levels.INFO } })
                H.eq(on_disk(p, again.id).forge.thread_id, "d8")
            end)
        end,
    },
    {
        "a fetch that fails leaves every mark",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }))
                fetch(p)
                local id = six(p)[1].id
                local reply = mark_posting(p, id, { "note 1" }, LONG_AGO)
                local draft = posting_draft(p, { first = 12 }, { "hello" }, LONG_AGO)
                Fake.install(
                    serve(p, { request(7, "First") }, { fail = { call = "threads", err = "HTTP 500", status = 500 } })
                )
                local result, err = fetch(p)
                H.eq({ result, err }, { nil, "could not fetch #7: HTTP 500" })
                H.eq(on_disk(p, id).posting, reply)
                H.eq(on_disk(p, draft.id).posting, draft.posting)
            end)
        end,
    },
    {
        "a fetch after a write says only its problems",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }))
                fetch(p)
                notes = {}
                local result = fetch(p, { after_write = true }, true)
                H.eq(result and result.total, 6)
                H.eq(notes, {})
                Fake.install(
                    serve(p, { request(7, "First") }, { fail = { call = "threads", err = "HTTP 500", status = 500 } })
                )
                fetch(p, { after_write = true }, true)
                H.eq(messages(), { "parley: could not fetch #7: HTTP 500" })
            end)
        end,
    },
    {
        "a comment changed on the forge changes in the file",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                list[1].comments[1].lines = { "a better note" }
                apply(p, list)
                H.eq(on_disk(p, list[1].id).comments[1].lines, { "a better note" })
                H.eq(text_of(path_of(p, list[1].id)):find("note 1", 1, true), nil)
            end)
        end,
    },
    {
        "a rebased thread keeps its place and outdated word until the forge moves it",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local id = list[1].id
                local sha = assert(Store.put_snapshot(p.dir, table.concat(numbered(50, "line"), "\n") .. "\n"))
                change(p, id, function(thread)
                    thread.base, thread.first, thread.last, thread.outdated = { snapshot = sha }, 40, 40, Carry.CHANGED
                end)
                local result = apply(p, list)
                H.eq(result.names, {})
                local kept = on_disk(p, id)
                H.eq({ kept.base, kept.first, kept.last, kept.outdated }, { { snapshot = sha }, 40, 40, Carry.CHANGED })

                list[1].first, list[1].last, list[1].forge.position = 6, 6, { line = 6 }
                result = apply(p, list)
                H.eq({ result.changed, count(result.names) }, { 1, 1 })
                local moved = on_disk(p, id)
                H.eq({ moved.base, moved.first, moved.last, moved.outdated }, { list[1].base, 6, 6, false })
                H.eq(moved.forge.position, { line = 6 })
            end)
        end,
    },
    {
        "a review thread's file is found by the review thread's id, whatever the file's id",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local other = vim.tbl_extend("force", vim.deepcopy(list[1]), { id = "20261201T000000Z-0001" })
                other.kind = "review"
                other.comments[1].lines = { "as it was" }
                assert(Store.save(p.dir, Format.new(other)))
                local result = apply(p, list)
                H.eq({ result.new, result.changed }, { 5, 1 })
                H.eq(#md_files(p), 6)
                H.eq(text_of(path_of(p, list[1].id)), nil)
                H.eq(on_disk(p, other.id).comments, list[1].comments)
            end)
        end,
    },
    {
        "a review thread gone from the forge takes its file, unless the file holds a reply",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local result = apply(p, vim.list_slice(list, 1, 5))
                H.eq({ result.removed, result.kept }, { 1, 0 })
                H.eq(result.names, { [list[6].id .. ".md"] = true })
                H.eq(text_of(path_of(p, list[6].id)), nil)

                change(p, list[5].id, function(thread)
                    thread.reply = { "my draft" }
                end)
                result = apply(p, vim.list_slice(list, 1, 4))
                H.eq({ result.removed, result.kept }, { 0, 1 })
                H.eq(result.names, { [list[5].id .. ".md"] = true })
                local kept = on_disk(p, list[5].id)
                H.eq({ kept.outdated, kept.reply }, { GONE, { "my draft" } })

                -- Back on the forge, it is no longer marked gone.
                apply(p, list)
                H.eq(on_disk(p, list[5].id).outdated, false)
            end)
        end,
    },
    {
        "threads of another request, another forge, drafts and AI threads are left alone",
        function()
            local p = project()
            with_fake({}, function()
                local others = {}
                local eight = review_thread(p, 7, 8)
                eight.id = "20261201T000000Z-0008"
                local elsewhere = review_thread(p, 8)
                elsewhere.id, elsewhere.forge.name = "20261201T000000Z-0009", "other"
                local draft = review_thread(p, 9)
                draft.id, draft.forge, draft.comments, draft.reply = "20261201T000000Z-000a", nil, {}, { "mine" }
                local ai = review_thread(p, 10)
                ai.id, ai.forge = "20261201T000000Z-000b", nil
                for i, fields in ipairs({ eight, elsewhere, draft, ai }) do
                    fields.kind = i == 4 and "ai" or "review"
                    assert(Store.save(p.dir, Format.new(fields)))
                    others[fields.id .. ".md"] = true
                end
                local function theirs()
                    local out = {}
                    for name, file in pairs(folder(p)) do
                        if others[name] then
                            out[name] = file
                        end
                    end
                    return out
                end
                local before = theirs()
                H.eq(vim.tbl_count(before), 4)
                apply(p, six(p))
                H.eq(theirs(), before)
                local result = apply(p, {})
                H.eq(result.removed, 6)
                H.eq(theirs(), before)
                H.eq(#md_files(p), 4)
            end)
        end,
    },
    {
        "a review thread on a commit that is not in the repo is written and counted hidden",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                list[2].base = { commit = ("0"):rep(40), path = "a.lua" }
                local result = apply(p, list)
                H.eq({ result.new, result.hidden }, { 6, 1 })
                H.eq(on_disk(p, list[2].id).base, list[2].base)
            end)
        end,
    },
    {
        "a thread file that cannot be read is named in errors and left as it is",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                H.write(path_of(p, list[3].id), { "garbage" })
                local result = apply(p, list)
                H.eq(#result.errors, 1)
                H.has(result.errors[1], list[3].id .. ".md")
                H.eq(H.read(path_of(p, list[3].id)), { "garbage" })
                H.eq(result.new, 5)
                H.eq(#md_files(p), 6)
            end)
        end,
    },
    {
        "a review thread with fields a thread cannot have is named in errors, and the others are written",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                for n = 7, 9 do
                    list[n] = review_thread(p, n)
                end
                list[1].first = 0
                list[2] = "not a review thread"
                list[3].id = "../outside"
                list[4].comments = "x"
                list[5].comments = { "a string" }
                list[6].comments[1].author = nil
                local result
                local ok, err = pcall(function()
                    result = apply(p, list)
                end)
                H.ok(ok, err)
                H.eq(#result.errors, 6)
                local errors = table.concat(result.errors, "\n")
                for n = 4, 6 do
                    H.has(errors, "review thread d" .. n .. " was not written")
                end
                H.eq(result.new, 3)
                H.eq(md_files(p), { list[7].id .. ".md", list[8].id .. ".md", list[9].id .. ".md" })
                local _, problems = Store.load(p.dir)
                H.eq(problems, {})
            end)
        end,
    },
    {
        "a comment's time is read as UTC, kept as given when it cannot be read, and now when there is none",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                local times = { "2026-12-02T17:10:00.000+01:00", "not a time", nil, 1733157600, vim.NIL, "" }
                for n = 1, 6 do
                    list[n].comments[1].time = times[n]
                end
                local before = Format.now()
                local result
                local ok, err = pcall(function()
                    result = apply(p, list)
                end)
                H.ok(ok, err)
                H.eq(result.errors, {})
                H.eq(result.new, 6)
                local function time_of(n)
                    return on_disk(p, list[n].id).comments[1].time
                end
                H.eq({ time_of(1), time_of(2), time_of(6) }, { "2026-12-02T16:10:00Z", "not a time", "" })
                for n = 3, 5 do
                    H.ok(time_of(n) >= before and time_of(n) <= Format.now(), time_of(n))
                end
            end)
        end,
    },
    {
        "a refused review thread keeps its file, and an entry that names no review thread takes no file away",
        function()
            local p = project()
            with_fake({}, function()
                local list = six(p)
                apply(p, list)
                local before = folder(p)
                local broken = vim.deepcopy(list)
                broken[1].comments = "x"
                local result = apply(p, broken)
                H.eq({ #result.errors, result.removed, result.kept }, { 1, 0, 0 })
                H.has(result.errors[1], "review thread d1 was not written")
                H.eq(folder(p), before)

                local nameless = vim.list_slice(list, 1, 5)
                table.insert(nameless, { id = "20261201T000000Z-0001" })
                result = apply(p, nameless)
                H.eq({ #result.errors, result.removed, result.kept }, { 1, 0, 0 })
                H.eq(folder(p), before)
            end)
        end,
    },
    {
        "a thread on a commit that is not in the repo is shown by the fetch after the commit comes",
        function()
            with_fetch(nil, function(p)
                local other = H.git_repo({ ["a.lua"] = numbered(50, "far") })
                local d = review_thread(p, 1)
                d.base = { commit = H.git(other, "rev-parse", "HEAD"), path = "a.lua" }
                Fake.install({ requests = { request(7, "First") }, threads = { d } })
                H.ok(Threads.attach(p.buf), "a.lua is not attached")
                local result = fetch(p)
                H.eq(result and result.hidden, 1)
                H.has(messages()[1], "1 on a commit that is not in this repo (git fetch may bring it)")
                H.eq(Threads.range(p.buf, assert(Threads.get(p.dir, d.id))), nil)
                H.eq(text_of(path_of(p, d.id)):find("far 5", 1, true), nil)

                H.git(p.root, "fetch", "-q", other, "main")
                result = fetch(p)
                H.eq(result and result.hidden, 0)
                H.eq({ Threads.range(p.buf, assert(Threads.get(p.dir, d.id))) }, { 5, 5 })
                H.has(text_of(path_of(p, d.id)), "```\nfar 5\n```")
                Threads.detach(p.buf)
            end)
        end,
    },
    {
        "a fetch of the branch's one open request writes its threads and the request file",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First", { refs = { head = "h7" } }) }))
                local result = fetch(p)
                H.eq(call_names(), { "user", "open_requests", "request", "threads" })
                local conn = { host = "forge.example", repo = "group/repo", token = TOKEN }
                H.eq(Fake.calls[2], { "open_requests", conn, "main" })
                H.eq(Fake.calls[3], { "request", conn, 7 })
                H.eq(Fake.calls[4][4], "fake-user")
                H.eq(#md_files(p), 6)
                H.eq(result and result.new, 6)
                local stored = assert(Store.read_request(p.dir))
                H.ok(stored.fetched:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"), stored.fetched)
                stored.fetched = nil
                H.eq(stored, {
                    forge = "fake",
                    host = "forge.example",
                    repo = "group/repo",
                    number = 7,
                    title = "First",
                    url = "https://forge.example/group/repo/7",
                    state = "open",
                    refs = { head = "h7" },
                })
                H.eq(notes, { { "parley: fetched #7: 6 review threads, 6 new", vim.log.levels.INFO } })
                for name, file in pairs(folder(p)) do
                    H.eq(holds_token(file.text), false, name .. " holds the token")
                end
            end)
        end,
    },
    {
        "a second fetch asks for the stored request, and says when nothing changed",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }))
                fetch(p)
                local from = #Fake.calls + 1
                fetch(p)
                H.eq(call_names(from), { "request", "threads" })
                H.eq(messages()[2], "parley: fetched #7: 6 review threads, nothing new")
            end)
        end,
    },
    {
        "no open request for the branch is said, and nothing at all when quiet",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First", { state = "merged" }) }))
                local result, err = fetch(p)
                H.eq(result, nil)
                local want = "no open change request for branch main in group/repo on forge.example"
                H.eq(err, want)
                H.eq(messages(), { "parley: " .. want })
                notes = {}
                fetch(p, { quiet = true })
                H.eq(notes, {})
                H.eq(folder(p), {})
            end)
        end,
    },
    {
        "two open requests are chosen between, or named once when quiet",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First"), request(9, "Second") }))
                local items
                vim.ui.select = function(list, _, cb)
                    items = list
                    cb(list[2], 2)
                end
                local result = fetch(p)
                H.eq(items, { "#7 First", "#9 Second" })
                H.eq(call_names(), { "user", "open_requests", "request", "threads" })
                H.eq(Fake.calls[3][3], 9)
                H.eq(Fake.calls[4][3].number, 9)
                H.eq(result and result.new, 6)
                H.eq(messages(), { "parley: fetched #9: 6 review threads, 6 new" })
            end)
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First"), request(9, "Second") }))
                vim.ui.select = function()
                    error("asked to choose when quiet")
                end
                fetch(p, { quiet = true })
                H.eq(messages(), { "parley: 2 open change requests for branch main: run :Parley fetch to choose" })
                H.eq(call_names(), { "user", "open_requests" })
            end)
        end,
    },
    {
        "a request named by its number is fetched without asking for the open ones",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First"), request(9, "Second") }))
                fetch(p, { number = 9 })
                H.eq(call_names(), { "user", "request", "threads" })
                H.eq(Fake.calls[2][3], 9)
                H.eq(messages(), { "parley: fetched #9: 6 review threads, 6 new" })
            end)
        end,
    },
    {
        "the stored request is still fetched once merged, when no other is open",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First", { state = "merged" }) }))
                local stored = vim.tbl_extend("force", REQUEST, { fetched = "2000-01-01T00:00:00Z" })
                assert(Store.write_request(p.dir, stored))
                local result = fetch(p)
                H.eq(call_names(), { "user", "request", "open_requests", "threads" })
                H.eq(Fake.calls[4][3].number, 7)
                H.eq(result and result.new, 6)
                H.eq(assert(Store.read_request(p.dir)).state, "merged")
            end)
        end,
    },
    {
        "a failed fetch of the threads writes nothing and leaves the request file as it was",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }))
                fetch(p)
                local stored = assert(Store.read_request(p.dir))
                stored.fetched = "2000-01-01T00:00:00Z"
                assert(Store.write_request(p.dir, stored))
                local before = folder(p)
                local fail = { call = "threads", err = "HTTP 500", status = 500 }
                Fake.install(serve(p, { request(7, "First") }, { threads = vim.list_slice(six(p), 1, 3), fail = fail }))
                notes = {}
                local result, err = fetch(p)
                H.eq({ result, err }, { nil, "could not fetch #7: HTTP 500" })
                H.eq(messages(), { "parley: could not fetch #7: HTTP 500" })
                H.eq(notes[1][2], vim.log.levels.ERROR)
                H.eq(folder(p), before)
                H.eq(assert(Store.read_request(p.dir)).fetched, "2000-01-01T00:00:00Z")
            end)
        end,
    },
    {
        "a call refused with 401 says to check forge.token, and the next fetch asks for the token again",
        function()
            local tokens = {}
            with_fetch(nil, function(p)
                set_token(counting(tokens))
                local function refusing(call)
                    return serve(p, { request(7, "First") }, { fail = { call = call, err = "HTTP 401", status = 401 } })
                end
                Fake.install(refusing("user"))
                local _, err = fetch(p)
                H.ok(vim.endswith(err, "check forge.token"), err)
                H.ok(vim.endswith(messages()[1], "check forge.token"), messages()[1])
                H.eq(tokens.n, 1)
                fetch(p)
                H.eq(tokens.n, 2)

                Fake.install(refusing("threads"))
                _, err = fetch(p)
                H.ok(vim.endswith(err, "check forge.token"), err)
                H.eq(tokens.n, 3)

                Fake.install(serve(p, { request(7, "First") }))
                H.ok(fetch(p))
                H.eq(tokens.n, 4)
                H.ok(fetch(p))
                H.eq(tokens.n, 4)
            end)
        end,
    },
    {
        "a fetch started while one runs for the folder replaces it, and the first one's late list is never applied",
        function()
            with_fetch(nil, function(p)
                Fake.install(three_then_six(p))
                local first = start_fetch(p)
                Fake.wait_held(1)
                local second = start_fetch(p)
                H.eq({ first.calls, first.result, first.err }, { 1, nil, "replaced by another fetch" })
                H.eq(notes, {})
                Fake.wait_held(2)
                Fake.held[1]()
                H.eq(md_files(p), {})
                H.eq((Store.read_request(p.dir)), nil)
                H.eq(second.calls, 0)
                Fake.held[2]()
                H.eq({ second.calls, second.err }, { 1, nil })
                H.eq({ second.result.total, second.result.new }, { 6, 6 })
                H.eq(#md_files(p), 6)
                H.eq(first.calls, 1)
                local asked = { "open_requests", "request", "threads" }
                H.eq(call_names(), { "user", asked[1], asked[2], asked[3], asked[1], asked[2], asked[3] })
                H.eq(messages(), { "parley: fetched #7: 6 review threads, 6 new" })
                Fake.install(serve(p, { request(7, "First") }))
                fetch(p)
                H.eq(messages()[2], "parley: fetched #7: 6 review threads, nothing new")
            end)
        end,
    },
    {
        "a quiet fetch started while one runs for the folder gives way, and says nothing",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }, { hold = "threads" }))
                local first = start_fetch(p)
                Fake.wait_held(1)
                local quiet = start_fetch(p, { quiet = true })
                H.eq({ quiet.calls, quiet.result, quiet.err }, { 1, nil, "already fetching" })
                H.eq(notes, {})
                Fake.held[1]()
                H.eq({ first.calls, first.err, first.result and first.result.new }, { 1, nil, 6 })
                H.eq(#Fake.held, 1)
                H.eq(messages(), { "parley: fetched #7: 6 review threads, 6 new" })
            end)
        end,
    },
    {
        "a write started while a fetch waits for its list drops the fetch, which fetches a fresh list after the write",
        function()
            with_fetch(nil, function(p)
                Fake.install(three_then_six(p))
                local fetched = start_fetch(p)
                Fake.wait_held(1)
                local finish_write, written ---@type fun(...), any
                Flow.start(p.dir, {
                    kind = "write",
                    done = function(result)
                        written = result
                    end,
                    run = function(flow)
                        return flow:await(function(cb)
                            finish_write = cb
                        end)
                    end,
                })
                Fake.held[1]()
                H.eq(md_files(p), {})
                H.eq(fetched.calls, 0)
                finish_write("posted")
                H.eq(written, "posted")
                Fake.wait_held(2)
                H.eq(fetched.calls, 0)
                Fake.held[2]()
                H.eq({ fetched.calls, fetched.err }, { 1, nil })
                H.eq({ fetched.result.total, fetched.result.new }, { 6, 6 })
                H.eq(#md_files(p), 6)
                H.eq(messages(), { "parley: fetched #7: 6 review threads, 6 new" })
                vim.wait(100)
                H.eq(fetched.calls, 1)
            end)
        end,
    },
    {
        "a fetch dropped by a write that changes the stored request runs again with the request the write stored",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First"), request(9, "Second") }, { hold = "threads" }))
                assert(Store.write_request(p.dir, REQUEST))
                local ended = { calls = 0 }
                Fetch.dir(p.dir, {
                    done = function(result, err)
                        ended.calls, ended.result, ended.err = ended.calls + 1, result, err
                    end,
                })
                Fake.wait_held(1)
                H.eq(Fake.calls[#Fake.calls][3].number, 7)
                local finish_write ---@type fun()
                Flow.start(p.dir, {
                    kind = "write",
                    run = function(flow)
                        assert(Store.write_request(p.dir, vim.tbl_extend("force", REQUEST, { number = 9 })))
                        flow:await(function(cb)
                            finish_write = cb
                        end)
                    end,
                })
                Fake.held[1]()
                H.eq(md_files(p), {})
                local from = #Fake.calls + 1
                finish_write()
                Fake.wait_held(2)
                H.eq(call_names(from), { "request", "threads" })
                H.eq({ Fake.calls[from][3], Fake.calls[from + 1][3].number }, { 9, 9 })
                Fake.held[2]()
                H.eq({ ended.calls, ended.err }, { 1, nil })
                H.eq(ended.result and ended.result.new, 6)
                H.eq(assert(Store.read_request(p.dir)).number, 9)
                H.eq(messages(), { "parley: fetched #9: 6 review threads, 6 new" })
            end)
        end,
    },
    {
        "a by-folder fetch whose request names another repo says so",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }, { hold = "threads" }))
                assert(Store.write_request(p.dir, REQUEST))
                local ended = { calls = 0 }
                Fetch.dir(p.dir, {
                    done = function(result, err)
                        ended.calls, ended.result, ended.err = ended.calls + 1, result, err
                    end,
                })
                Fake.wait_held(1)
                local finish_write ---@type fun()
                Flow.start(p.dir, {
                    kind = "write",
                    run = function(flow)
                        assert(Store.write_request(p.dir, vim.tbl_extend("force", REQUEST, { repo = "group/other" })))
                        flow:await(function(cb)
                            finish_write = cb
                        end)
                    end,
                })
                Fake.held[1]()
                local from = #Fake.calls + 1
                finish_write()
                local msg = "this thread folder's request is now for #7 in group/other on forge.example"
                H.eq({ ended.calls, ended.result, ended.err }, { 1, nil, msg })
                H.eq(notes, { { "parley: " .. msg, vim.log.levels.WARN } })
                H.eq(call_names(from), {})
                H.eq(md_files(p), {})

                -- A forge parley does not know is named as the file names it.
                local target = { forge = Forge.get("fake"), host = "forge.example", repo = "group/repo" }
                assert(Store.write_request(p.dir, vim.tbl_extend("force", REQUEST, { forge = "nope" })))
                local stored, err = Flow.stored(p.dir, target)
                local nope = "this thread folder's request is now for nope 7 in group/repo on forge.example"
                H.eq({ stored, err }, { nil, nope })
            end)
        end,
    },
    {
        "a fetch by thread folder with no checkout fetches the stored request, and refuses when there is none",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First"), request(9, "Second") }))
                local none = "no request was fetched into this thread folder"
                local result, err = fetch(p, nil, true)
                H.eq({ result, err }, { nil, none })
                H.eq(notes, { { "parley: " .. none, vim.log.levels.WARN } })
                notes = {}
                fetch(p, { quiet = true }, true)
                H.eq(notes, {})
                H.eq(Fake.calls, {})

                assert(Store.write_request(p.dir, vim.tbl_extend("force", REQUEST, { number = 9 })))
                result = fetch(p, nil, true)
                H.eq(call_names(), { "user", "request", "threads" })
                H.eq({ Fake.calls[2][3], Fake.calls[3][3].number }, { 9, 9 })
                H.eq(result and result.new, 6)
                H.eq(messages(), { "parley: fetched #9: 6 review threads, 6 new" })
                H.eq(assert(Store.read_request(p.dir)).number, 9)

                local from = #Fake.calls + 1
                fetch(p, { number = 7 }, true)
                H.eq(call_names(from), { "request", "threads" })
                H.eq(Fake.calls[from][3], 7)
            end)
        end,
    },
    {
        "a fetch for a buffer that is not a file in a git repository is refused, and says nothing when quiet",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }))
                p.buf = vim.api.nvim_create_buf(true, true)
                local want = "this buffer is not a file in a git repository"
                local result, err = fetch(p)
                H.eq({ result, err }, { nil, want })
                H.eq(notes, { { "parley: " .. want, vim.log.levels.WARN } })
                notes = {}
                fetch(p, { quiet = true })
                H.eq(notes, {})
                H.eq(Fake.calls, {})
            end)
        end,
    },
    {
        "a detached HEAD, no origin and an unknown host are said, and nothing when quiet",
        function()
            local tokens = {}
            local cases = {
                {
                    REMOTE,
                    "not on a branch: name the change request, :Parley fetch <number>",
                    function(p)
                        H.git(p.root, "checkout", "-q", "--detach")
                    end,
                },
                { false, "this checkout has no origin remote" },
                {
                    "git@other.example:group/repo.git",
                    "no forge parley knows (fake, gitlab) serves other.example by its name: if one of them does, name "
                        .. "it in forge.hosts",
                },
            }
            for _, case in ipairs(cases) do
                with_fetch(case[1], function(p)
                    Fake.install(serve(p, { request(7, "First") }))
                    if case[3] then
                        case[3](p)
                    end
                    set_token(counting(tokens))
                    local result, err = fetch(p)
                    H.eq({ result, err }, { nil, case[2] })
                    H.eq(messages(), { "parley: " .. case[2] })
                    notes = {}
                    fetch(p, { quiet = true })
                    H.eq(notes, {})
                    H.eq(tokens.n, 0)
                    H.eq(Fake.calls, {})
                end)
            end
        end,
    },
    {
        "a host forge.hosts names a forge parley does not know for is said, and nothing when quiet",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(7, "First") }))
                local tokens = {}
                local forge = { token = counting(tokens), hosts = { ["Forge.Example"] = "gitlub" }, auto_fetch = false }
                Config.setup({ dir = Config.dir, forge = forge })
                local want = "forge.hosts names gitlub for forge.example, but parley knows no such forge "
                    .. "(it knows fake, gitlab)"
                local result, err = fetch(p)
                H.eq({ result, err }, { nil, want })
                H.eq(messages(), { "parley: " .. want })
                notes = {}
                fetch(p, { quiet = true })
                H.eq(notes, {})
                H.eq(tokens.n, 0)
                H.eq(Fake.calls, {})
            end)
        end,
    },
    {
        "a stored request the forge does not have gives way to the branch's open one, but a number asked for does not",
        function()
            with_fetch(nil, function(p)
                Fake.install(serve(p, { request(9, "Second") }))
                assert(Store.write_request(p.dir, vim.tbl_extend("force", REQUEST, { number = 5 })))
                local result = fetch(p)
                H.eq(call_names(), { "user", "request", "open_requests", "request", "threads" })
                H.eq({ Fake.calls[2][3], Fake.calls[4][3], Fake.calls[5][3].number }, { 5, 9, 9 })
                H.eq(result and result.new, 6)
                H.eq(messages(), { "parley: fetched #9: 6 review threads, 6 new" })
                H.eq(assert(Store.read_request(p.dir)).number, 9)

                notes = {}
                local _, err = fetch(p, { number = 5 })
                H.eq(err, "could not fetch #5: HTTP 404")
                H.eq(messages(), { "parley: could not fetch #5: HTTP 404" })

                -- With no open one either, there is nothing to fetch.
                Fake.install(serve(p, {}))
                assert(Store.write_request(p.dir, vim.tbl_extend("force", REQUEST, { number = 5 })))
                notes = {}
                _, err = fetch(p)
                H.eq(err, "no open change request for branch main in group/repo on forge.example")
                H.eq(call_names(), { "user", "request", "open_requests" })
            end)
        end,
    },
    {
        "a fetch through the real provider of the other forge writes its threads",
        function()
            local p = H.project({ ["src/old.lua"] = numbered(20, "old"), ["src/a.lua"] = numbered(20, "old") })
            local base = H.git(p.root, "rev-parse", "HEAD")
            H.write(p.root .. "/src/a.lua", numbered(40, "line"))
            H.commit(p.root)
            local head = H.git(p.root, "rev-parse", "HEAD")
            H.git(p.root, "remote", "add", "origin", "git@gitlab.example.com:group/repo.git")
            Config.setup({ dir = p.base, forge = { token = TOKENS, auto_fetch = false } })
            vim.cmd.edit(vim.fn.fnameescape(p.root .. "/src/a.lua"))
            p.buf = vim.api.nvim_get_current_buf()
            p.dir = assert(Store.locate(p.root)).dir

            local f = assert(io.open(H.root .. "/tests/fixtures/gitlab/discussions.json", "rb"))
            local text = f:read("*a"):gsub('"b1"', '"' .. base .. '"'):gsub('"h1"', '"' .. head .. '"')
            f:close()
            local api = "https://gitlab.example.com/api/v4"
            local project = api .. "/projects/group%2Frepo"
            local refs = { base_sha = base, start_sha = base, head_sha = head }
            local mr = { iid = 7, title = "First", web_url = "W", state = "opened", diff_refs = refs }
            HttpFake.install({
                ["GET " .. api .. "/user"] = { status = 200, json = { username = "jon" } },
                ["GET " .. project .. "/merge_requests?state=opened&source_branch=main&per_page=100"] = {
                    status = 200,
                    json = { mr },
                },
                ["GET " .. project .. "/merge_requests/7"] = { status = 200, json = mr },
                ["GET " .. project .. "/merge_requests/7/discussions?per_page=100&page=1"] = {
                    status = 200,
                    json = vim.json.decode(text, { luanil = { object = true, array = true } }),
                },
                ["GET " .. project .. "/merge_requests/7/draft_notes?per_page=100&page=1"] = {
                    status = 200,
                    json = {},
                },
            })
            local ok, err = pcall(noting, function()
                local result = fetch(p)
                H.eq(messages(), { "parley: fetched !7: 6 review threads, 6 new" })
                H.eq(result and result.hidden, 0)
                local threads = Store.load(p.dir)
                H.eq(#threads, 6)
                for _, thread in ipairs(threads) do
                    H.eq(thread.forge.name, "gitlab")
                end

                -- The same answer again writes nothing.
                local before = folder(p)
                before["request.json"] = nil
                vim.wait(20)
                result = fetch(p)
                H.eq(messages()[2], "parley: fetched !7: 6 review threads, nothing new")
                H.eq(result and result.names, {})
                local after = folder(p)
                after["request.json"] = nil
                H.eq(after, before)
            end)
            HttpFake.uninstall()
            vim.cmd("silent! %bwipeout!")
            Config.setup()
            assert(ok, err)
        end,
    },
    {
        "opening a file fetches its branch's request once, quietly, and another file of the branch does not",
        function()
            with_fetch(nil, function(p)
                Forge.setup()
                set_auto(TOKENS)
                H.write(p.root .. "/b.lua", { "b" })
                Fake.install(serve(p, { request(7, "First") }))
                local a = open_file(p, "a.lua")
                wait_for(function()
                    return #notes > 0
                end, "opening a.lua fetched nothing")
                H.eq(call_names(), { "user", "open_requests", "request", "threads" })
                H.eq(messages(), { "parley: fetched #7: 6 review threads, 6 new" })
                local b = open_file(p, "b.lua")
                vim.wait(200)
                H.eq(#Fake.calls, 4)
                H.eq(#notes, 1)
                Threads.detach(a)
                Threads.detach(b)
            end)
            -- Quietly: nothing is said when there is nothing to fetch, and no request is chosen.
            with_fetch(nil, function(p)
                set_auto(TOKENS)
                Fake.install(serve(p, { request(7, "First"), request(9, "Second") }))
                vim.ui.select = function()
                    error("asked to choose on opening a file")
                end
                local a = open_file(p, "a.lua")
                wait_for(function()
                    return #Fake.calls >= 2
                end, "opening a.lua fetched nothing")
                H.eq(call_names(), { "user", "open_requests" })
                H.eq(messages(), { "parley: 2 open change requests for branch main: run :Parley fetch to choose" })
                Threads.detach(a)
            end)
            with_fetch(nil, function(p)
                set_auto(TOKENS)
                Fake.install(serve(p, { request(7, "First", { state = "merged" }) }))
                local a = open_file(p, "a.lua")
                wait_for(function()
                    return #Fake.calls >= 2
                end, "opening a.lua fetched nothing")
                H.eq(notes, {})
                H.eq(folder(p), {})
                Threads.detach(a)
            end)
        end,
    },
    {
        "with auto_fetch off, opening a file fetches nothing",
        function()
            with_fetch(nil, function(p)
                Forge.setup()
                set_auto(TOKENS, false)
                Fake.install(serve(p, { request(7, "First") }))
                local a = open_file(p, "a.lua")
                vim.wait(300)
                H.eq(Fake.calls, {})
                H.eq(notes, {})
                Threads.detach(a)
            end)
        end,
    },
    {
        "a diffview revision buffer starts no fetch, and the branch's file opened after it does",
        function()
            with_fetch(nil, function(p)
                Forge.setup()
                set_auto(TOKENS)
                Fake.install(serve(p, { request(7, "First") }))
                local rev = vim.api.nvim_create_buf(true, false)
                vim.bo[rev].buftype = "nofile"
                vim.api.nvim_buf_set_name(rev, "diffview:///fake/a.lua")
                vim.api.nvim_buf_set_lines(rev, 0, -1, false, numbered(50, "line"))
                local file = {
                    bufnr = rev,
                    symbol = "b",
                    path = "a.lua",
                    adapter = { ctx = { toplevel = p.root } },
                    rev = { type = 1, commit = p.head },
                }
                package.loaded["diffview.vcs.rev"] = { RevType = { COMMIT = 1 } }
                package.loaded["diffview.lib"] = {
                    views = {
                        {
                            cur_entry = {
                                layout = {
                                    symbols = { "a", "b" },
                                    files = function()
                                        return { file }
                                    end,
                                },
                            },
                        },
                    },
                }
                local ok, err = pcall(function()
                    H.ok(Threads.attach(rev), "the revision buffer is not attached")
                    vim.wait(300)
                    H.eq(Fake.calls, {})
                    local a = open_file(p, "a.lua")
                    wait_for(function()
                        return #Fake.calls >= 4
                    end, "opening a.lua fetched nothing")
                    H.eq(call_names(), { "user", "open_requests", "request", "threads" })
                    Threads.detach(a)
                end)
                Threads.detach(rev)
                package.loaded["diffview.lib"], package.loaded["diffview.vcs.rev"] = nil, nil
                assert(ok, err)
            end)
        end,
    },
    {
        "opening a file whose origin no forge serves runs no token function and says nothing",
        function()
            with_fetch("git@other.example:group/repo.git", function(p)
                Forge.setup()
                local tokens = {}
                set_auto(counting(tokens))
                Fake.install(serve(p, { request(7, "First") }))
                local a = open_file(p, "a.lua")
                vim.wait(300)
                H.eq(tokens.n, 0)
                H.eq(Fake.calls, {})
                H.eq(notes, {})
                Threads.detach(a)
            end)
        end,
    },
    {
        "opening a file whose host a forge serves but has no token source fetches nothing, says nothing, runs nothing",
        function()
            with_fetch(nil, function(p)
                Forge.setup()
                local tokens = {}
                set_auto({ ["other.example"] = counting(tokens) })
                Fake.install(serve(p, { request(7, "First") }))
                local a = open_file(p, "a.lua")
                vim.wait(300)
                H.eq(tokens.n, 0)
                H.eq(Fake.calls, {})
                H.eq(notes, {})
                Threads.detach(a)
            end)
        end,
    },
    {
        "a thread folder is looked at once a session for the first-open fetch, with no forge for its host or no origin",
        function()
            local Remote = require("parley.forge.remote")
            for _, remote in ipairs({ "git@other.example:group/repo.git", false }) do
                with_fetch(remote, function(p)
                    Forge.setup()
                    set_auto(TOKENS)
                    H.write(p.root .. "/b.lua", { "b" })
                    Fake.install(serve(p, { request(7, "First") }))
                    local asked = {}
                    counting_calls(Remote, "of", asked, function()
                        local a = open_file(p, "a.lua")
                        local b = open_file(p, "b.lua")
                        H.ok(Threads.attach(a), "a.lua is not attached again")
                        vim.wait(200)
                        H.eq(asked.n, 1, tostring(remote))
                        Threads.detach(a)
                        Threads.detach(b)
                    end)
                    H.eq(Fake.calls, {})
                    H.eq(notes, {})
                end)
            end
        end,
    },
    {
        "a first-open fetch that fails is said once, and opening another file does not try again",
        function()
            with_fetch(nil, function(p)
                Forge.setup()
                set_auto(TOKENS)
                H.write(p.root .. "/b.lua", { "b" })
                local fail = { call = "threads", err = "HTTP 500", status = 500 }
                Fake.install(serve(p, { request(7, "First") }, { fail = fail }))
                local a = open_file(p, "a.lua")
                wait_for(function()
                    return #notes > 0
                end, "opening a.lua said nothing")
                H.eq(messages(), { "parley: could not fetch #7: HTTP 500" })
                local calls = #Fake.calls
                local b = open_file(p, "b.lua")
                vim.wait(300)
                H.eq(#Fake.calls, calls)
                H.eq(#notes, 1)
                Threads.detach(a)
                Threads.detach(b)
            end)
        end,
    },
    {
        "a failed first-open fetch is tried again on the next open after five minutes, not before",
        function()
            H.eq(Fetch._retry_ms, 300000)
            local retry = Fetch._retry_ms
            Fetch._retry_ms = 1500
            local ok, err = pcall(with_fetch, nil, function(p)
                Forge.setup()
                set_auto(TOKENS)
                H.write(p.root .. "/b.lua", { "b" })
                H.write(p.root .. "/c.lua", { "c" })
                local fail = { call = "threads", err = "HTTP 500", status = 500, nth = 1 }
                Fake.install(serve(p, { request(7, "First") }, { fail = fail }))
                local a = open_file(p, "a.lua")
                wait_for(function()
                    return #notes > 0
                end, "opening a.lua said nothing")
                H.eq(messages(), { "parley: could not fetch #7: HTTP 500" })
                local calls = #Fake.calls
                local b = open_file(p, "b.lua")
                vim.wait(200)
                H.eq(#Fake.calls, calls, "opening b.lua at once tried again")
                vim.wait(1500)
                local c = open_file(p, "c.lua")
                wait_for(function()
                    return #notes > 1
                end, "opening c.lua after the wait did not try again")
                H.eq(
                    messages(),
                    { "parley: could not fetch #7: HTTP 500", "parley: fetched #7: 6 review threads, 6 new" }
                )
                Threads.detach(a)
                Threads.detach(b)
                Threads.detach(c)
            end)
            -- A fetch refused, here as the branch has no open request, is not tried again.
            local refused = function(p)
                Forge.setup()
                set_auto(TOKENS)
                H.write(p.root .. "/b.lua", { "b" })
                Fake.install(serve(p, {}))
                local a = open_file(p, "a.lua")
                wait_for(function()
                    return #Fake.calls >= 2
                end, "opening a.lua fetched nothing")
                H.eq(call_names(), { "user", "open_requests" })
                vim.wait(1600)
                local b = open_file(p, "b.lua")
                vim.wait(300)
                H.eq(call_names(), { "user", "open_requests" })
                H.eq(notes, {})
                Threads.detach(a)
                Threads.detach(b)
            end
            if ok then
                ok, err = pcall(with_fetch, nil, refused)
            end
            Fetch._retry_ms = retry
            assert(ok, err)
        end,
    },
    {
        "setup called twice still fetches once",
        function()
            -- A second subscription would look at the buffer's place once more for each "placed" event.
            local Pane = require("parley.pane")
            local function looks()
                local seen = {}
                with_fetch("git@other.example:group/repo.git", function(p)
                    set_auto(TOKENS)
                    counting_calls(Pane, "of", seen, function()
                        Threads.detach(open_file(p, "a.lua"))
                    end)
                end)
                return seen.n
            end
            Forge.setup()
            local once = looks()
            Forge.setup()
            H.eq(looks(), once)
            with_fetch(nil, function(p)
                Forge.setup()
                Forge.setup()
                set_auto(TOKENS)
                Fake.install(serve(p, { request(7, "First") }))
                local a = open_file(p, "a.lua")
                wait_for(function()
                    return #notes > 0
                end, "opening a.lua fetched nothing")
                H.eq(call_names(), { "user", "open_requests", "request", "threads" })
                H.eq(#notes, 1)
                Threads.detach(a)
            end)
        end,
    },
}
