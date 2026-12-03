local H = require("tests.harness")

local LINES = { "l1", "l2", "l3", "l4", "l5", "l6" }

--- Runs the tool in `cwd` with the thread folders under `base`.
---@return vim.SystemCompleted
local function tool(cwd, base, ...)
    local cmd = { vim.v.progpath, "--clean", "-l", H.root .. "/claude/skills/parley/parley.lua", ... }
    vim.list_extend(cmd, { "--dir", base })
    return vim.system(cmd, { cwd = cwd, text = true }):wait()
end

--- Runs the tool in `p` and checks it succeeded.
local function ok_run(p, ...)
    local res = tool(p.root, p.base, ...)
    H.eq({ res.code, res.stderr }, { 0, "" })
    return res.stdout
end

--- The header lines of `list`'s output.
local function heads(out)
    local list = {}
    for _, line in ipairs(vim.split(out, "\n", { plain = true })) do
        if line ~= "" and not vim.startswith(line, "  ") then
            table.insert(list, line)
        end
    end
    return list
end

return {
    {
        "list shows each unresolved thread with its file",
        function()
            local p = H.project({ ["src/a.lua"] = LINES })
            local open = H.seed(p, { path = "src/a.lua", first = 2, last = 3, comments = { { "Claude", "hi" } } })
            local done = H.seed(p, { path = "src/a.lua", first = 5, resolved = true })

            local out = ok_run(p, "list")
            local lines = heads(out)
            H.eq(#lines, 1, out)
            H.has(lines[1], open.id .. " ai src/a.lua:2-3  -  hi")
            local file = out:match("\n  file: ([^\n]+)")
            H.ok(file, out)
            H.eq(vim.fs.normalize(file), vim.fs.joinpath(open.rt.dir, open.id .. ".md"))
            H.ok(vim.uv.fs_stat(file), "thread file exists: " .. file)

            local all = heads(ok_run(p, "list", "--all"))
            H.eq(#all, 2)
            H.has(all[2], done.id .. " ai src/a.lua:5  resolved")
        end,
    },
    {
        "list --waiting shows only AI threads waiting for Claude",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local mine = H.seed(p, { path = "a.lua", first = 1, comments = { { "Claude", "q" }, { "You", "a" } } })
            H.seed(p, { path = "a.lua", first = 2, comments = { { "You", "q" }, { "Claude", "a" } } })
            H.seed(p, { path = "a.lua", first = 3, kind = "gl", comments = { { "You", "q" } } })

            local lines = heads(ok_run(p, "list", "--waiting"))
            H.eq(#lines, 1, vim.inspect(lines))
            H.has(lines[1], mine.id .. " ai a.lua:1  waiting  q")
        end,
    },
    {
        "positions are carried to the file as it is now",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 2, last = 3, reply = { "unsent" } })
            H.write(p.root .. "/a.lua", vim.list_extend({ "new1", "new2" }, vim.deepcopy(LINES)))

            local lines = heads(ok_run(p, "list"))
            H.has(lines[1], t.id .. " ai a.lua:4-5  draft  unsent")
        end,
    },
    {
        "a missing file and a missing snapshot are flagged",
        function()
            local p = H.project({ ["a.lua"] = LINES, ["b.lua"] = { "b1", "b2", "b3", "b4" } })
            local gone = H.seed(p, { path = "a.lua", first = 2, last = 3 })
            local unsure = H.seed(p, { path = "b.lua", first = 4 })
            assert(os.remove(p.root .. "/a.lua"))
            assert(os.remove(unsure.rt.dir .. "/snapshots/" .. unsure.base.snapshot .. ".txt"))
            H.write(p.root .. "/b.lua", { "new1", "b1", "b2", "b3", "b4" })

            local lines = heads(ok_run(p, "list"))
            H.has(lines[1], gone.id .. " ai a.lua:2-3  file missing")
            H.has(lines[2], unsure.id .. " ai b.lua:4  position unsure")
            local shown = ok_run(p, "show", gone.id)
            H.has(shown, "    2 | l2\n    3 | l3\n")
        end,
    },
    {
        "a CRLF file with a BOM gives the same lines as the plugin",
        function()
            local p = H.project({ ["a.lua"] = {} })
            local f = assert(io.open(p.root .. "/a.lua", "wb"))
            f:write("\239\187\191l1\r\nl2\r\nl3\r\nl4\r\n")
            f:close()
            local child = H.child()
            child:parley(p)
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            local id = child:lua([[return require("parley.threads").create(0, "ai", 2, 3).id]])
            child:stop()

            local lines = heads(ok_run(p, "list"))
            H.has(lines[1], id .. " ai a.lua:2-3  -")
            H.ok(not lines[1]:find("lines removed", 1, true), lines[1])
            local shown = ok_run(p, "show", id)
            H.has(shown, "    2 | l2\n    3 | l3\n")
            H.ok(not shown:find("\r", 1, true), vim.inspect(shown))
        end,
    },
    {
        "a modeline in a code file is not run",
        function()
            local lines = { "l1", "l2", "l3", "-- vim: set nosuchopt:" }
            local p = H.project({ ["a.lua"] = lines })
            local t = H.seed(p, { path = "a.lua", first = 2 })

            H.has(heads(ok_run(p, "list"))[1], t.id .. " ai a.lua:2  -")
            H.has(ok_run(p, "show", t.id), "    2 | l2\n")
        end,
    },
    {
        "show prints the code lines and the comments",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, {
                path = "a.lua",
                first = 2,
                last = 3,
                comments = { { "Claude", "look here\nand here" }, { "You", "why" } },
                reply = { "half", "done" },
            })
            local out = ok_run(p, "show", t.id)
            local expected = table.concat({
                ("thread %s (ai) a.lua lines 2-3  waiting, draft"):format(t.id),
                "file: " .. vim.fs.joinpath(t.rt.dir, t.id .. ".md"),
                "",
                "    2 | l2",
                "    3 | l3",
                "",
                "Claude (2026-01-01T00:00:00Z):",
                "look here",
                "and here",
                "",
                "You (2026-01-01T00:00:00Z):",
                "why",
                "",
                "unsent (draft):",
                "half",
                "done",
                "",
            }, "\n")
            H.eq(out, expected)
        end,
    },
    {
        "show gives the title and severity when set",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local t = H.seed(p, { path = "a.lua", first = 1 })
            local Format = require("parley.format")
            local file = vim.fs.joinpath(t.rt.dir, t.id .. ".md")
            local thread = assert(Format.parse(table.concat(H.read(file), "\n")))
            thread.title, thread.severity = "A long title", "major"
            assert(require("parley.store").save(t.rt.dir, thread, { "l1" }))

            H.has(ok_run(p, "show", t.id), "title: A long title\nseverity: major\nfile: ")
            H.has(ok_run(p, "list"), t.id .. " ai a.lua:1  -  A long title")
        end,
    },
    {
        "an id with a path in it is refused",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local res = tool(p.root, p.base, "show", "../x")
            H.eq(res.code, 1)
            H.has(res.stderr, "parley: not a thread id: ../x")
        end,
    },
    {
        "an unknown id is reported",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local res = tool(p.root, p.base, "show", "20260101T000000Z-ffff")
            H.eq(res.code, 1)
            H.has(res.stderr, "parley: ")
        end,
    },
    {
        "outside a repo the tool says so",
        function()
            local res = tool(H.tmpdir(), H.tmpdir(), "list")
            H.eq(res.code, 1)
            H.ok(vim.startswith(res.stderr, "parley: not in a git repository"), res.stderr)
        end,
    },
    {
        "unknown command",
        function()
            local p = H.project({ ["a.lua"] = LINES })
            local res = tool(p.root, p.base, "resolve", "20260101T000000Z-0001")
            H.eq(res.code, 1)
            H.has(res.stderr, "parley: unknown command resolve, use one of: list, show, reply, new, draft, stop")
        end,
    },
    {
        "stop does nothing outside Neovim",
        function()
            local res = tool(H.tmpdir(), H.tmpdir(), "stop")
            H.eq({ res.code, res.stdout, res.stderr }, { 0, "", "" })
        end,
    },
}
