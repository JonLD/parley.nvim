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
            H.eq(loaded[1].rt, { dir = dir, collapsed = false })
            H.eq(t.rt, nil)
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
            Store.gc_snapshots(dir, { t })
            H.eq(files(dir .. "/snapshots"), { b .. ".txt" })
        end,
    },
    {
        "collecting snapshots leaves files not named like one alone",
        function()
            local dir = H.tmpdir()
            local a = Store.put_snapshot(dir, "one\n")
            H.write(dir .. "/snapshots/notes.txt", { "mine" })
            H.write(dir .. "/snapshots/" .. ("a"):rep(63) .. ".txt", { "mine" })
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
