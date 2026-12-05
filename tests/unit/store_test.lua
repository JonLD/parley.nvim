local Config = require("parley.config")
local H = require("tests.harness")
local Store = require("parley.store")
local win = vim.fn.has("win32") == 1

local function sample(id)
    return {
        id = id or Store.new_id(),
        kind = "ai",
        path = "a.lua",
        side = "new",
        first = 1,
        last = 1,
        base = { snapshot = "none" },
        resolved = false,
        outdated = false,
        comments = {},
        reply = { "hi" },
    }
end
local function files(dir)
    return vim.fn.readdir(dir)
end
--- A project whose a.lua has two commits, "x" then "y", located with its thread folder under the project's base.
local function two_commits()
    local p = H.project({ ["a.lua"] = { "x" } })
    H.write(p.root .. "/a.lua", { "y" })
    H.commit(p.root)
    Config.setup({ dir = p.base })
    return p, assert(Store.locate(p.root)), H.git(p.root, "rev-parse", "HEAD~1")
end
--- A located project whose commit holds a.lua, a file with no final newline, an empty one, one with CRLF line ends
--- and a folder, with `p.bases`: those, then a missing commit, a missing path, the folder, a commit that is not hex
--- and a snapshot.
local function primed_repo()
    local p = H.project({ ["a.lua"] = { "a", "b" }, ["sub/s.lua"] = { "s" } })
    local function put(name, text)
        local f = assert(io.open(p.root .. "/" .. name, "wb"))
        f:write(text)
        f:close()
    end
    put("nofinal.lua", "no final")
    put("empty.lua", "")
    put("crlf.lua", "c1\r\nc2\r\n\r\r\n")
    H.commit(p.root)
    Config.setup({ dir = p.base })
    p.dir = assert(Store.locate(p.root)).dir
    local head = H.git(p.root, "rev-parse", "HEAD")
    p.bases = {
        { commit = head, path = "a.lua" },
        { commit = head, path = "nofinal.lua" },
        { commit = head, path = "empty.lua" },
        { commit = head, path = "crlf.lua" },
        { commit = ("0"):rep(40), path = "a.lua" },
        { commit = head, path = "nope.lua" },
        { commit = head, path = "sub" },
        { commit = "--version", path = "a.lua" },
        { snapshot = assert(Store.put_snapshot(p.dir, "snap\n")) },
    }
    return p
end
--- Forgets every commit text kept, and locates `p`'s thread folder again.
local function relocate(p)
    Store.forget()
    assert(Store.locate(p.root))
end
--- The commands `fn` starts with `vim.system`, which still runs them.
---@return string[][]
local function commands_run(fn)
    local system, calls = vim.system, {}
    vim.system = function(cmd, ...)
        table.insert(calls, cmd)
        return system(cmd, ...)
    end
    local ok, err = pcall(fn)
    vim.system = system
    assert(ok, err)
    return calls
end
-- Sets the snapshot's mtime 11 minutes back, past the grace period that keeps a new snapshot from being collected.
local function age(dir, sha)
    local past = os.time() - 11 * 60
    assert(vim.uv.fs_utime(dir .. "/snapshots/" .. sha .. ".txt", past, past))
end

return {
    {
        "slug",
        function()
            H.eq(Store.slug("feature/x"), "feature%x")
            H.eq(Store.slug("C:/Users/Jon/dotfiles"), win and "c%users%jon%dotfiles" or "C%Users%Jon%dotfiles")
        end,
    },
    {
        "locate in a repo, a worktree with a slashed branch, and a detached HEAD",
        function()
            local p = H.project({ ["a.lua"] = { "x" } })
            Config.setup({ dir = p.base })
            local main = Store.locate(p.root)
            H.eq(main.root, p.root)
            H.eq(main.branch, "main")
            H.eq(main.dir, p.base .. "/" .. Store.slug(p.root) .. "/main")

            local wt = H.tmpdir() .. "/wt"
            H.git(p.root, "worktree", "add", wt, "-b", "feature/x")
            local other = Store.locate(wt)
            H.eq(other.root, p.root)
            H.eq(other.toplevel, wt)
            H.eq(other.dir, p.base .. "/" .. Store.slug(p.root) .. "/feature%x")

            H.git(wt, "checkout", "--detach")
            local detached = Store.locate(wt)
            H.eq(detached.branch, "@detached")
            H.ok(detached.dir ~= other.dir and detached.dir ~= main.dir)
        end,
    },
    {
        "locate outside a repo gives nil and a reason",
        function()
            local info, err = Store.locate(H.tmpdir())
            H.eq(info, nil)
            H.ok(type(err) == "string")
        end,
    },
    {
        "dir as a function",
        function()
            local p = H.project({ ["a.lua"] = { "x" } })
            Config.setup({
                dir = function(info)
                    return p.base .. "/custom-" .. info.branch_slug
                end,
            })
            H.eq(Store.locate(p.root).dir, p.base .. "/custom-main")
        end,
    },
    {
        "submodules of one superproject locate to their own folders",
        function()
            local p = H.project({ ["a.lua"] = { "x" } })
            Config.setup({ dir = p.base })
            for _, name in ipairs({ "m1", "m2" }) do
                local sub = H.git_repo({ [name .. ".lua"] = { name } })
                H.git(p.root, "-c", "protocol.file.allow=always", "submodule", "add", "-q", sub, name)
            end
            H.git(
                p.root,
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@t",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "-m",
                "submodules"
            )
            local m1 = Store.locate(p.root .. "/m1")
            local m2 = Store.locate(p.root .. "/m2")
            H.eq(m1.root, p.root .. "/m1")
            H.eq(m2.root, p.root .. "/m2")
            H.ok(m1.dir ~= m2.dir)
        end,
    },
    {
        "save then load, with nothing left beside the file",
        function()
            local dir = H.tmpdir() .. "/threads"
            local t = sample("20261202T164700Z-0001")
            Store.save(dir, t, { "x" })
            H.eq(files(dir), { "20261202T164700Z-0001.md" })
            local loaded, problems = Store.load(dir)
            H.eq(problems, {})
            H.eq(loaded[1].reply, { "hi" })
            local text = table.concat(H.read(dir .. "/20261202T164700Z-0001.md"), "\n") .. "\n"
            H.eq(loaded[1].rt, { dir = dir, collapsed = false, disk = text })
            H.eq(t.rt, nil)
        end,
    },
    {
        "save returns the text it wrote",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-0004")
            local text = Store.save(dir, t, nil)
            H.eq(text, table.concat(H.read(dir .. "/" .. t.id .. ".md"), "\n") .. "\n")
        end,
    },
    {
        "read returns the thread, its text, and nil for a missing file",
        function()
            local p = H.project({ ["a.lua"] = { "one", "two" } })
            local t = H.seed(p, { path = "a.lua", first = 2 })
            local path = t.rt.dir .. "/" .. t.id .. ".md"
            local bytes = table.concat(H.read(path), "\n") .. "\n"
            local thread, text, err = Store.read(t.rt.dir, t.id)
            H.eq(thread.id, t.id)
            H.eq({ text, err }, { bytes, nil })
            H.eq(thread.rt, { dir = t.rt.dir, collapsed = false, disk = bytes })
            H.eq({ Store.read(t.rt.dir, "nope") }, {})
            H.write(path, { "not a thread" })
            local bad, bad_text, bad_err = Store.read(t.rt.dir, t.id)
            H.eq({ bad, bad_text }, { nil, "not a thread\n" })
            H.ok(type(bad_err) == "string")
        end,
    },
    {
        "read reports a file it cannot look at, and only a missing one as missing",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-0006")
            Store.save(dir, t)
            local stat = vim.uv.fs_stat
            vim.uv.fs_stat = function(path)
                if path:find(t.id, 1, true) then
                    return nil, "EACCES: permission denied: " .. path, "EACCES"
                end
                return stat(path)
            end
            local ok, thread, text, err = pcall(Store.read, dir, t.id)
            vim.uv.fs_stat = stat
            assert(ok, thread)
            H.eq({ thread, text }, { nil, nil })
            H.has(err, "could not read ")
            H.has(err, "EACCES")
        end,
    },
    {
        "update writes what change gives from the file as it is, and leaves no other file",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-0007")
            local seen = {}
            local text = Store.update(dir, t.id, function(thread, now, err)
                table.insert(seen, { thread, now, err })
                return t, { "x" }
            end)
            H.eq(seen, { {} })
            H.eq(files(dir), { t.id .. ".md" })
            H.eq(text, table.concat(H.read(dir .. "/" .. t.id .. ".md"), "\n") .. "\n")
            Store.update(dir, t.id, function(thread, now)
                H.eq({ thread.reply, now }, { { "hi" }, text })
                thread.reply = { "changed" }
                return thread, { "x" }
            end)
            H.eq(Store.read(dir, t.id).reply, { "changed" })
            H.eq(files(dir), { t.id .. ".md" })
        end,
    },
    {
        "update writes nothing when change gives nil, and passes on why",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-0008")
            local before = assert(Store.save(dir, t))
            local refuse = function()
                return nil, "no"
            end
            H.eq({ Store.update(dir, t.id, refuse) }, { nil, "no" })
            H.eq({ Store.update(dir, t.id, function() end) }, {})
            H.eq(table.concat(H.read(dir .. "/" .. t.id .. ".md"), "\n") .. "\n", before)
            H.eq(files(dir), { t.id .. ".md" })
        end,
    },
    {
        "update runs again from a new read when the file is written before its own write lands",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-0009")
            Store.save(dir, t)
            local runs = 0
            local text = Store.update(dir, t.id, function(thread)
                runs = runs + 1
                if runs == 1 then
                    local other = vim.deepcopy(thread)
                    table.insert(other.comments, { author = "Claude", time = "2026-01-01T00:00:00Z", lines = { "a" } })
                    assert(Store.save(dir, other))
                end
                thread.reply = { "mine" }
                return thread
            end)
            H.eq(runs, 2)
            local saved = Store.read(dir, t.id)
            H.eq({ #saved.comments, saved.reply }, { 1, { "mine" } })
            H.eq(text, saved.rt.disk)
            H.eq(files(dir), { t.id .. ".md" })
        end,
    },
    {
        "update gives up when the file is written before each of its own writes",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-000a")
            local runs = 0
            local text, err = Store.update(dir, t.id, function()
                runs = runs + 1
                t.reply = { tostring(runs) }
                assert(Store.save(dir, t))
                return t
            end)
            H.eq({ text, runs }, { nil, 5 })
            H.has(err, "could not write " .. dir .. "/" .. t.id .. ".md")
            H.eq(Store.read(dir, t.id).reply, { "5" })
            H.eq(files(dir), { t.id .. ".md" })
        end,
    },
    {
        "update tries again when the file is held open as its write is renamed over it",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-000b")
            Store.save(dir, t)
            local rename, calls = vim.uv.fs_rename, 0
            vim.uv.fs_rename = function(...)
                calls = calls + 1
                if calls <= 2 then
                    return nil, "EPERM: operation not permitted", "EPERM"
                end
                return rename(...)
            end
            local ok, text, err = pcall(Store.update, dir, t.id, function(thread)
                thread.reply = { "mine" }
                return thread
            end)
            vim.uv.fs_rename = rename
            assert(ok, text)
            H.eq({ type(text), err, calls }, { "string", nil, 3 })
            H.eq(Store.read(dir, t.id).reply, { "mine" })
            H.eq(files(dir), { t.id .. ".md" })
        end,
    },
    {
        "update gives the rename's error when the file stays held open",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-000c")
            Store.save(dir, t)
            local rename, calls = vim.uv.fs_rename, 0
            vim.uv.fs_rename = function()
                calls = calls + 1
                return nil, "EBUSY: resource busy or locked", "EBUSY"
            end
            local ok, text, err = pcall(Store.update, dir, t.id, function(thread)
                thread.reply = { "mine" }
                return thread
            end)
            vim.uv.fs_rename = rename
            assert(ok, text)
            H.eq({ text, calls }, { nil, 5 })
            H.has(err, "could not write " .. dir .. "/" .. t.id .. ".md: EBUSY")
            H.eq(Store.read(dir, t.id).reply, { "hi" })
            H.eq(files(dir), { t.id .. ".md" })
        end,
    },
    {
        "on Windows, a file another program holds open is written once it lets go",
        function()
            if not win then
                return
            end
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-000d")
            Store.save(dir, t)
            local held = assert(io.open(dir .. "/" .. t.id .. ".md", "rb"))
            local function change(thread)
                thread.reply = { "mine" }
                return thread
            end
            local text, err = Store.update(dir, t.id, change)
            H.eq(text, nil)
            H.ok(err:match(": EPERM") or err:match(": EACCES") or err:match(": EBUSY"), err)
            held:close()
            H.ok(Store.update(dir, t.id, change))
            H.eq(Store.read(dir, t.id).reply, { "mine" })
        end,
    },
    {
        "update keeps a missing file's place only while it is missing",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-000b")
            local runs = 0
            Store.update(dir, t.id, function(thread, now)
                runs = runs + 1
                if runs == 1 then
                    H.eq({ thread, now }, { nil, nil })
                    assert(Store.save(dir, sample(t.id)))
                    t.reply = { "first" }
                    return t
                end
                return nil, "there already"
            end)
            H.eq(runs, 2)
            H.eq(Store.read(dir, t.id).reply, { "hi" })
        end,
    },
    {
        "a file whose name is not its thread's id is reported and not loaded",
        function()
            local dir = H.tmpdir()
            local t = sample("20261202T164700Z-0005")
            Store.save(dir, t)
            vim.uv.fs_copyfile(dir .. "/" .. t.id .. ".md", dir .. "/other.md")
            local loaded, problems = Store.load(dir)
            H.eq(#loaded, 1)
            H.eq(loaded[1].id, t.id)
            H.eq(#problems, 1)
            H.has(problems[1].err, "other")
            H.has(problems[1].err, t.id)
        end,
    },
    {
        "Store.quote gives lines first..last of the thread's snapshot, or nil without one",
        function()
            local dir = H.tmpdir()
            local t = sample()
            t.base = { snapshot = Store.put_snapshot(dir, "a\nb\nc\nd\n") }
            t.first, t.last = 2, 3
            H.eq(Store.quote(dir, t), { "b", "c" })
            t.base = { snapshot = "missing" }
            H.eq(Store.quote(dir, t), nil)
        end,
    },
    {
        "base_text reads a snapshot, or a commit's file in the checkout of a located folder",
        function()
            local _, repo, first = two_commits()
            H.eq(Store.base_text(repo.dir, { commit = first, path = "a.lua" }), "x\n")
            H.eq(Store.base_text(repo.dir, { commit = ("0"):rep(40), path = "a.lua" }), nil)
            H.eq(Store.base_text(repo.dir, { commit = first, path = "nope.lua" }), nil)
            local sha = Store.put_snapshot(repo.dir, "snap\n")
            H.eq(Store.base_text(repo.dir, { snapshot = sha }), "snap\n")
            H.eq(Store.base_text(H.tmpdir(), { commit = first, path = "a.lua" }), nil)
            Store.forget()
            H.eq(Store.base_text(repo.dir, { commit = first, path = "a.lua" }), nil, "forget forgets the checkout")
        end,
    },
    {
        "base_text reads a file committed with CRLF line ends with LF, and gives it a final newline",
        function()
            local p = H.project({})
            local f = assert(io.open(p.root .. "/a.lua", "wb"))
            f:write("l1\r\nl2\r\nl3")
            f:close()
            H.commit(p.root)
            Config.setup({ dir = p.base })
            local repo = assert(Store.locate(p.root))
            local head = H.git(p.root, "rev-parse", "HEAD")
            H.eq(Store.base_text(repo.dir, { commit = head, path = "a.lua" }), "l1\nl2\nl3\n")
        end,
    },
    {
        "a commit found missing stays missing until forget_commits",
        function()
            local p, repo = two_commits()
            local other = H.git_repo({ ["b.lua"] = { "far" } })
            local sha = H.git(other, "rev-parse", "HEAD")
            local base = { commit = sha, path = "b.lua" }
            H.eq(Store.base_text(repo.dir, base), nil)
            H.git(p.root, "fetch", "-q", other, "main")
            H.eq(Store.base_text(repo.dir, base), nil)
            Store.forget_commits()
            H.eq(Store.base_text(repo.dir, base), "far\n")
        end,
    },
    {
        "base_text runs git once for each commit and path",
        function()
            local _, repo, first = two_commits()
            local system, runs = vim.system, 0
            vim.system = function(cmd, ...)
                runs = runs + 1
                return system(cmd, ...)
            end
            local ok, err = pcall(function()
                for _ = 1, 3 do
                    H.eq(Store.base_text(repo.dir, { commit = first, path = "a.lua" }), "x\n")
                    H.eq(Store.base_text(repo.dir, { commit = first, path = "nope.lua" }), nil)
                    H.eq(Store.base_text(repo.dir, { commit = "--version", path = "a.lua" }), nil)
                end
            end)
            vim.system = system
            assert(ok, err)
            H.eq(runs, 2, "git is not run for a commit that is not hex")
        end,
    },
    {
        "after prime, base_text gives what it gives without it, and starts no git for the names primed",
        function()
            local p = primed_repo()
            local found = {}
            for i, base in ipairs(p.bases) do
                found[i] = Store.base_text(p.dir, base) or false
            end
            H.eq(found[1], "a\nb\n")
            H.eq(found[2], "no final\n")
            H.eq(found[3], "")
            H.eq(found[4], "c1\nc2\n\r\n")
            H.eq({ found[5], found[6] }, { false, false })
            H.ok(type(found[7]) == "string", "a folder's listing")
            H.eq({ found[8], found[9] }, { false, "snap\n" })

            relocate(p)
            local calls = commands_run(function()
                Store.prime(p.dir, p.bases)
            end)
            H.eq(#calls, 1)
            H.eq(vim.list_slice(calls[1], 4), { "cat-file", "--batch" })
            calls = commands_run(function()
                for i = 1, 6 do
                    H.eq(Store.base_text(p.dir, p.bases[i]) or false, found[i], "base " .. i)
                end
            end)
            H.eq(calls, {})
            -- A folder is no file: base_text asks git for it itself, as without prime.
            calls = commands_run(function()
                for i = 7, 9 do
                    H.eq(Store.base_text(p.dir, p.bases[i]) or false, found[i], "base " .. i)
                end
            end)
            H.eq(#calls, 1)
            H.eq(calls[1][4], "show")
            -- What is kept is not asked again.
            H.eq(
                commands_run(function()
                    Store.prime(p.dir, p.bases)
                end),
                {}
            )
        end,
    },
    {
        "a batch call that fails, or whose answer cannot be read, leaves base_text as it was",
        function()
            local p = primed_repo()
            local found = {}
            for i, base in ipairs(p.bases) do
                found[i] = Store.base_text(p.dir, base) or false
            end
            local system = vim.system
            -- Each changes what the real batch call gave, or does not start it.
            local breaks = {
                function()
                    error("cannot start")
                end,
                function(res)
                    res.code = 128
                end,
                function(res)
                    res.stdout = res.stdout:sub(1, #res.stdout - 30)
                end,
                function(res)
                    res.stdout = res.stdout .. "more\n"
                end,
            }
            for n, broken in ipairs(breaks) do
                relocate(p)
                vim.system = function(cmd, opts)
                    if not vim.tbl_contains(cmd, "cat-file") then
                        return system(cmd, opts)
                    end
                    local res = system(cmd, opts):wait()
                    broken(res)
                    return {
                        wait = function()
                            return res
                        end,
                    }
                end
                local ok, err = pcall(Store.prime, p.dir, p.bases)
                vim.system = system
                H.ok(ok, err)
                local calls = commands_run(function()
                    for i, base in ipairs(p.bases) do
                        H.eq(Store.base_text(p.dir, base) or false, found[i], ("break %d, base %d"):format(n, i))
                    end
                end)
                H.eq(#calls, 7, "break " .. n .. ": git show for every commit and path")
            end
        end,
    },
    {
        "Store.quote of a thread with a commit base gives that commit's lines first..last",
        function()
            local p = H.project({ ["a.lua"] = { "one", "two", "three", "four" } })
            H.write(p.root .. "/a.lua", { "changed" })
            H.commit(p.root)
            Config.setup({ dir = p.base })
            local repo = assert(Store.locate(p.root))
            local t = sample()
            t.base = { commit = H.git(p.root, "rev-parse", "HEAD~1"), path = "a.lua" }
            t.first, t.last = 2, 3
            H.eq(Store.quote(repo.dir, t), { "two", "three" })
        end,
    },
    {
        "an unreadable file is reported and left alone",
        function()
            local dir = H.tmpdir()
            H.write(dir .. "/bad.md", { "not a thread" })
            Store.save(dir, sample("20261202T164700Z-0002"))
            local loaded, problems = Store.load(dir)
            H.eq(#loaded, 1)
            H.eq(#problems, 1)
            H.ok(vim.endswith(problems[1].file, "bad.md"))
            H.eq(H.read(dir .. "/bad.md"), { "not a thread" })
        end,
    },
    {
        "a folder that does not exist loads as empty",
        function()
            H.eq({ Store.load(H.tmpdir() .. "/none") }, { {}, {} })
        end,
    },
    {
        "remove",
        function()
            local dir = H.tmpdir()
            Store.save(dir, sample("20261202T164700Z-0003"))
            Store.remove(dir, "20261202T164700Z-0003")
            H.eq(files(dir), {})
        end,
    },
    {
        "snapshots are stored once and collected when unused",
        function()
            local dir = H.tmpdir()
            local a = Store.put_snapshot(dir, "one\n")
            H.eq(Store.put_snapshot(dir, "one\n"), a)
            local b = Store.put_snapshot(dir, "two\n")
            H.eq(a, vim.fn.sha256("one\n"))
            H.eq(Store.get_snapshot(dir, a), "one\n")
            H.eq(Store.get_snapshot(dir, "missing"), nil)
            local t = sample()
            t.base = { snapshot = b }
            age(dir, a)
            Store.gc_snapshots(dir, { t })
            H.eq(files(dir .. "/snapshots"), { b .. ".txt" })
        end,
    },
    {
        "gc keeps a snapshot younger than the grace period",
        function()
            local dir = H.tmpdir()
            local a = Store.put_snapshot(dir, "one\n")
            Store.gc_snapshots(dir, {})
            H.eq(files(dir .. "/snapshots"), { a .. ".txt" })
            age(dir, a)
            H.eq(Store.put_snapshot(dir, "one\n"), a)
            Store.gc_snapshots(dir, {})
            H.eq(files(dir .. "/snapshots"), { a .. ".txt" })
            age(dir, a)
            Store.gc_snapshots(dir, {})
            H.eq(files(dir .. "/snapshots"), {})
        end,
    },
    {
        "collecting snapshots leaves files not named like one alone",
        function()
            local dir = H.tmpdir()
            local a = Store.put_snapshot(dir, "one\n")
            H.write(dir .. "/snapshots/notes.txt", { "mine" })
            H.write(dir .. "/snapshots/" .. ("a"):rep(63) .. ".txt", { "mine" })
            age(dir, a)
            Store.gc_snapshots(dir, {})
            H.eq(files(dir .. "/snapshots"), { ("a"):rep(63) .. ".txt", "notes.txt" })
            H.eq(vim.uv.fs_stat(dir .. "/snapshots/" .. a .. ".txt"), nil)
        end,
    },
    {
        "new ids have the documented shape and each sorts after the last",
        function()
            local last = Store.new_id()
            H.ok(last:match("^%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ%-%x%x%x%x$"))
            for _ = 1, 50 do
                local id = Store.new_id()
                H.ok(id > last)
                last = id
            end
        end,
    },
    {
        "new ids leave math.random's sequence alone",
        function()
            math.randomseed(42)
            local expected = { math.random(), math.random() }
            math.randomseed(42)
            local got = { math.random() }
            Store.new_id()
            got[2] = math.random()
            H.eq(got, expected)
        end,
    },
    {
        "a request file reads back as it was written, beside the threads and not one of them",
        function()
            local dir = H.tmpdir()
            Store.save(dir, sample("20261202T164700Z-0004"))
            local request = {
                forge = "fake",
                host = "forge.example",
                project = "group/repo",
                number = 7,
                title = "First",
                url = "https://forge.example/group/repo/7",
                state = "open",
                refs = { head = "h7", base = "b7" },
                fetched = "2026-12-02T16:47:00Z",
            }
            H.eq(Store.write_request(dir, request), true)
            H.eq(Store.read_request(dir), request)
            H.eq(files(dir), { "20261202T164700Z-0004.md", "request.json" })
            local loaded, problems = Store.load(dir)
            H.eq({ #loaded, #problems }, { 1, 0 })
        end,
    },
    {
        "a folder without a request file, or with one that is not JSON, has no request",
        function()
            local dir = H.tmpdir()
            H.eq(Store.read_request(dir), nil)
            H.write(dir .. "/request.json", { "not json" })
            H.eq(Store.read_request(dir), nil)
        end,
    },
    {
        "seed writes a thread the store can load",
        function()
            local p = H.project({ ["a.lua"] = { "one", "two", "three" } })
            local t = H.seed(p, { path = "a.lua", first = 2, comments = { { "Claude", "look" } } })
            local loaded = Store.load(t.rt.dir)
            H.eq({ loaded[1].first, loaded[1].last, loaded[1].comments[1].lines }, { 2, 2, { "look" } })
            H.eq(Store.get_snapshot(t.rt.dir, loaded[1].base.snapshot), "one\ntwo\nthree\n")
        end,
    },
}
