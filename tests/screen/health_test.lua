local H = require("tests.harness")

-- snacks.nvim, for the health line of :Parley submit's picker.
local SNACKS = vim.env.PARLEY_TEST_SNACKS or (vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
local have_snacks = vim.fn.isdirectory(SNACKS) == 1
if vim.env.PARLEY_TEST_SNACKS and not have_snacks then
    error("PARLEY_TEST_SNACKS is not a folder: " .. SNACKS)
end

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end

local function start(p, opts)
    local child = H.child()
    if opts ~= false then
        child:lua(
            [[require("parley").setup(...)]],
            vim.tbl_extend("force", { dir = p.base, save_delay_ms = 20 }, opts or {})
        )
    end
    return child
end

local function edit(child, path)
    child:cmd("edit " .. vim.fn.fnameescape(path))
    child:settle()
end

-- The report of `:checkhealth parley`, as one string.
local function health(child)
    child:lua([[vim.notify = function() end]])
    child:cmd("checkhealth parley")
    child:settle()
    return table.concat(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), "\n")
end

-- The lines of `report` that contain `plain`.
local function lines_with(report, plain)
    local out = {}
    for _, line in ipairs(vim.split(report, "\n", { plain = true })) do
        if line:find(plain, 1, true) then
            table.insert(out, line)
        end
    end
    return out
end

return {
    {
        "reports setup, Neovim, git and the current buffer's thread folder",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.has(report, "OK setup() was called")
            H.has(report, "OK Neovim " .. tostring(vim.version()))
            H.ok(report:match("OK git %d+%.%d+"), "no git version in:\n" .. report)
            H.has(report, "OK repo: " .. p.root)
            H.has(report, "OK branch: main")
            H.has(report, "OK thread folder: " .. vim.fs.joinpath(p.base, require("parley.store").slug(p.root), "main"))
            H.has(report, "OK the thread folder can be written (a temporary probe file was made in " .. p.base)
            H.eq(lines_with(report, "WARNING"), {})
            H.eq(lines_with(report, "ERROR"), {})
        end,
    },
    {
        "the Claude section names the sender, or says that a send starts Claude",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.eq(lines_with(report, "claudecode.nvim is not loaded"), {
                "- claudecode.nvim is not loaded yet: a send loads it, if it is installed, and starts Claude",
            })
            H.ok(child:lua([[return package.loaded["claudecode"] == nil]]), "the health check loaded claudecode.nvim")
            H.eq(lines_with(report, "WARNING"), {})
            child:lua([[
                _G.buf = nil
                package.loaded["claudecode.terminal"] = {
                    get_active_terminal_bufnr = function() return _G.buf end,
                    send_to_terminal = function() return true end,
                }
                package.loaded["claudecode"] = { is_claude_connected = function() return false end }
            ]])
            child:cmd("bwipeout!")
            H.eq(lines_with(health(child), "Claude terminal"), { "- no Claude terminal is running: a send starts one" })
            local buf = child:lua([[
                _G.buf = vim.api.nvim_create_buf(false, true)
                return _G.buf
            ]])
            child:cmd("bwipeout!")
            H.has(health(child), ("OK threads are typed into claudecode.nvim's Claude terminal, buffer %d"):format(buf))
            child:lua([[require("parley.config").agent.send = function() return true end]])
            child:cmd("bwipeout!")
            H.has(health(child), "OK threads are sent through agent.send, a function of your own")
        end,
    },
    {
        "an invalid option is listed",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = H.child()
            child:lua([[vim.notify = function() end]])
            child:lua([[require("parley").setup(...)]], { dir = p.base, bars = "both" })
            local report = health(child)
            local found = lines_with(report, "opts.bars")
            H.ok(#found > 0 and found[1]:find("WARNING", 1, true), "no WARNING line for opts.bars in:\n" .. report)
        end,
    },
    {
        "setup and :checkhealth want Neovim 0.11",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p, false)
            local notes = child:lua(
                [[
                    local has = vim.fn.has
                    vim.fn.has = function(feature)
                        if feature == "nvim-0.11" then
                            return 0
                        end
                        return has(feature)
                    end
                    require("parley").did_setup = false
                    local notes = {}
                    vim.notify_once = function(msg) table.insert(notes, msg) end
                    require("parley").setup({ dir = ... })
                    return notes
                ]],
                p.base
            )
            H.eq(#notes, 1)
            H.has(notes[1], "0.11")
            H.eq(child:lua([[return require("parley").did_setup]]), false)
            H.has(health(child), "is older than 0.11")
        end,
    },
    {
        "warns when setup() was not called",
        function()
            local child = H.child({ init = "minimal" })
            local report = health(child)
            H.has(report, "WARNING setup() was not called")
        end,
    },
    {
        "says why a buffer has no thread folder",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            local outside = H.tmpdir()
            H.write(outside .. "/b.lua", { "x" })
            edit(child, outside .. "/b.lua")
            local report = health(child)
            H.has(report, "has no thread folder: not in a git repository")
        end,
    },
    {
        "lists thread files that could not be read",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local t = H.seed(p, { path = "a.lua", first = 2, comments = { { "Claude", "hi" } } })
            H.write(t.rt.dir .. "/broken.md", { "not a thread" })
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.eq(#lines_with(report, "WARNING could not read " .. t.rt.dir .. "/broken.md"), 1)
        end,
    },
    {
        "reports a default key a buffer-local map keeps parley from mapping",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            child:lua([[
                vim.api.nvim_create_autocmd("BufReadPre", {
                    callback = function(ev)
                        vim.keymap.set("n", "j", "gj", { buffer = ev.buf, desc = "mine" })
                    end,
                })
            ]])
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.eq(#lines_with(report, "WARNING `j` (down) is mapped in this buffer"), 1)
            H.eq(#lines_with(report, "`k` (up)"), 0)
        end,
    },
    {
        "health lists watched thread folders",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local t = H.seed(p, { path = "a.lua", first = 2, comments = { { "Claude", "hi" } } })
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.eq(#lines_with(report, "OK watching thread folder " .. t.rt.dir), 1)
        end,
    },
    {
        "the forge section names curl, the host, its forge, where the token comes from and the request fetched",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            H.git(p.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
            local Store = require("parley.store")
            require("parley.config").setup({ dir = p.base })
            assert(Store.write_request(assert(Store.locate(p.root)).dir, {
                forge = "fake",
                host = "forge.example",
                repo = "group/repo",
                number = 7,
                title = "First",
                url = "https://forge.example/group/repo/7",
                state = "open",
                fetched = "2026-12-02T16:47:00Z",
            }))
            local child = H.child()
            child:lua(
                [[
                    package.path = ... .. "/?.lua;" .. package.path
                    require("tests.forge_fake").install()
                ]],
                H.root
            )
            child:lua(
                [[require("parley").setup(...)]],
                { dir = p.base, forge = { token = { ["forge.example"] = "s3cret-TOKEN" }, auto_fetch = false } }
            )
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.has(report, "parley.nvim: forge")
            if vim.fn.executable("curl") == 1 then
                H.has(report, "OK curl is on PATH")
            else
                H.has(report, "WARNING curl is not on PATH")
            end
            H.has(report, "OK host: forge.example")
            H.has(report, "OK repo: group/repo")
            H.has(report, "OK Fake serves forge.example")
            H.has(report, "OK the token comes from forge.token")
            H.has(report, "OK #7 First (open), its review threads fetched 2026-12-02T16:47:00Z")
            H.eq(report:find("s3cret-TOKEN", 1, true), nil)

            -- A function or a command for the token is not run to say so.
            child:lua([[
                require("parley.config").forge.token = function()
                    _G.token_asked = true
                    return "s3cret-TOKEN"
                end
            ]])
            child:cmd("bwipeout!")
            report = health(child)
            H.has(report, "OK the token comes from forge.token")
            H.eq(child:lua([[return _G.token_asked]]), vim.NIL)

            child:lua([[
                require("parley.config").forge.token = nil
                require("tests.forge_fake").install({ env = function() return "s3cret-TOKEN" end })
            ]])
            child:cmd("bwipeout!")
            report = health(child)
            H.has(report, "OK the token comes from Fake's environment")
            H.eq(report:find("s3cret-TOKEN", 1, true), nil)

            child:lua([[require("tests.forge_fake").install()]])
            child:cmd("bwipeout!")
            report = health(child)
            H.eq(#lines_with(report, "WARNING no token for forge.example"), 1)
            H.eq(#lines_with(report, "Set forge.token"), 1)

            H.git(p.root, "remote", "set-url", "origin", "git@other.example:group/repo.git")
            child:cmd("bwipeout!")
            report = health(child)
            H.has(report, "OK host: other.example")
            local unknown = "WARNING no forge parley knows (fake, gitlab) serves other.example by its name: if one of"
            H.eq(#lines_with(report, unknown), 1)
            H.eq(#lines_with(report, 'Set forge.hosts to name its forge, as { ["other.example"] = "<forge name>" }'), 1)
        end,
    },
    {
        "health names an unknown forge in forge.hosts",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            H.git(p.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
            local forge = { hosts = { ["forge.example"] = "gitlub" }, auto_fetch = false }
            local child = start(p, { forge = forge })
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.has(report, "OK host: forge.example")
            local unknown = "WARNING forge.hosts names gitlub for forge.example, but parley knows no such forge"
            H.eq(#lines_with(report, unknown .. " (it knows gitlab)"), 1)
            H.eq(report:find("no forge is known to serve", 1, true), nil)
            H.eq(report:find("<forge name>", 1, true), nil)
        end,
    },
    {
        "a hand-edited request file's title and state that are not strings show as missing",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            H.git(p.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
            local Store = require("parley.store")
            require("parley.config").setup({ dir = p.base })
            local dir = assert(Store.locate(p.root)).dir
            vim.fn.mkdir(dir, "p")
            local request = {
                forge = "fake",
                host = "forge.example",
                repo = "group/repo",
                number = 7,
                title = { "not", "a", "title" },
                fetched = "2026-12-02T16:47:00Z",
            }
            H.write(dir .. "/request.json", { vim.json.encode(request) })
            local child = H.child()
            child:lua(
                [[
                    package.path = ... .. "/?.lua;" .. package.path
                    require("tests.forge_fake").install()
                ]],
                H.root
            )
            child:lua([[require("parley").setup(...)]], { dir = p.base, forge = { auto_fetch = false } })
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.has(report, "OK #7 [title missing] (state missing), its review threads fetched 2026-12-02T16:47:00Z")
        end,
    },
    {
        "the forge section says why there is none for a checkout without an origin",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            local report = health(child)
            H.has(report, "parley.nvim: forge")
            H.has(report, "this checkout has no origin remote")
            if vim.fn.executable("curl") == 1 then
                H.eq(lines_with(report, "WARNING"), {})
            end
        end,
    },
    {
        "reports git folders that could not be watched",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            local missing = H.tmpdir() .. "/missing"
            child:lua([[vim.notify = function() end; require("parley.watch").track(1001, ...)]], missing)
            local report = health(child)
            H.eq(#lines_with(report, "WARNING could not watch " .. missing), 1)
        end,
    },
    {
        "reports which list :Parley list shows the threads in" .. (have_snacks and "" or " (snacks part skipped)"),
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            child:lua([[
                _G.snacks = package.loaded.snacks
                package.loaded.snacks = nil
                package.preload.snacks = function()
                    error("no snacks")
                end
            ]])
            H.has(health(child), "OK :Parley list shows the threads in vim.ui.select, as snacks.nvim is not installed")
            if have_snacks then
                child:lua(
                    [[
                        package.preload.snacks = nil
                        package.loaded.snacks = _G.snacks
                        vim.opt.rtp:prepend(...)
                    ]],
                    SNACKS
                )
                child:cmd("bwipeout!")
                H.has(health(child), "OK :Parley list shows the threads in a snacks.nvim picker")
            end
        end,
    },
    {
        "reports which list :Parley submit shows the pending comments in",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p)
            -- snacks cannot be required, whatever the config the child runs loaded.
            child:lua([[
                _G.snacks = package.loaded.snacks
                package.loaded.snacks = nil
                package.preload.snacks = function()
                    error("no snacks")
                end
            ]])
            local report = health(child)
            H.has(report, "OK submit lists your pending comments in a question, as snacks.nvim is not installed")
            child:lua([[require("parley.config").forge.review_list = "question"]])
            child:cmd("bwipeout!")
            H.has(health(child), "OK submit lists your pending comments in a question\n")
            child:lua([[require("parley.config").forge.review_list = "picker"]])
            child:cmd("bwipeout!")
            report = health(child)
            H.has(
                report,
                'WARNING submit lists your pending comments in a question: forge.review_list is "picker", but '
                    .. "snacks.nvim cannot be loaded"
            )
            if have_snacks then
                child:lua(
                    [[
                        package.preload.snacks = nil
                        package.loaded.snacks = _G.snacks
                        vim.opt.rtp:prepend(...)
                    ]],
                    SNACKS
                )
                child:cmd("bwipeout!")
                H.has(health(child), "OK submit lists your pending comments in a snacks.nvim picker")
            end
        end,
    },
}
