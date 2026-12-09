local H = {}

local source = debug.getinfo(1, "S").source:sub(2)
H.root = vim.fs.normalize(vim.uv.fs_realpath(vim.fn.fnamemodify(source, ":p:h:h")))
H.key_delay = 15

local is_windows = vim.fn.has("win32") == 1

function H.eq(actual, expected, msg)
    if not vim.deep_equal(actual, expected) then
        error(
            ("%sexpected %s, got %s"):format(msg and (msg .. ": ") or "", vim.inspect(expected), vim.inspect(actual)),
            2
        )
    end
end

function H.ok(value, msg)
    if not value then
        error(msg or ("expected a truthy value, got " .. vim.inspect(value)), 2)
    end
end

function H.has(str, plain)
    if type(str) ~= "string" or not str:find(plain, 1, true) then
        error(("expected %s to contain %s"):format(vim.inspect(str), vim.inspect(plain)), 2)
    end
end

--- Calls `fn` with `...` and a callback, waits for its answer, which must come once and on the main loop, and returns
--- what the callback was given, a trailing nil included.
---@param fn function
---@return any ...
function H.await(fn, ...)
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

function H.tmpdir(raw)
    local path = vim.fn.tempname()
    vim.fn.mkdir(path, "p")
    if raw then
        return path
    end
    return vim.fs.normalize(assert(vim.uv.fs_realpath(path)))
end

function H.write(path, lines)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    f:write(#lines > 0 and (table.concat(lines, "\n") .. "\n") or "")
    f:close()
end

function H.read(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    local lines = vim.split(text, "\n", { plain = true })
    if lines[#lines] == "" then
        table.remove(lines)
    end
    return lines
end

--- Copies the repo's `claude/` folder into a new temporary folder outside the repo, like the copy of a plugin that
--- Claude Code may keep in its plugin cache, and returns the copy's path.
---@return string
function H.install_claude_plugin()
    local to = H.tmpdir() .. "/parley"
    local from = H.root .. "/claude"
    vim.fn.mkdir(to, "p")
    for name, type in vim.fs.dir(from, { depth = math.huge }) do
        if type == "directory" then
            vim.fn.mkdir(to .. "/" .. name, "p")
        else
            assert(vim.uv.fs_copyfile(from .. "/" .. name, to .. "/" .. name))
        end
    end
    return to
end

function H.git(root, ...)
    local res = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
    if res.code ~= 0 then
        error(("git %s failed (%d): %s"):format(table.concat({ ... }, " "), res.code, res.stderr or ""), 2)
    end
    return vim.trim(res.stdout or "")
end

--- Commits everything in the checkout at `dir`.
function H.commit(dir, msg)
    H.git(dir, "add", "-A")
    H.git(
        dir,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "-c",
        "commit.gpgsign=false",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        msg or "commit"
    )
end

function H.git_repo(files, dir)
    dir = dir or H.tmpdir()
    H.git(dir, "init", "-q", "-b", "main")
    H.git(dir, "config", "core.autocrlf", "false")
    for rel, lines in pairs(files) do
        H.write(dir .. "/" .. rel, lines)
    end
    H.commit(dir, "init")
    return dir
end

function H.project(files)
    return { root = H.git_repo(files), base = H.tmpdir() }
end

local seed_count = 0

--- Stores a thread for `project` and returns it with rt set. Seeded ids sort before any id the plugin makes. Its base
--- is a snapshot of `text` (the file as it is, when nil), or `base` when given. Each comment is `{ author, text }`, or
--- `{ author, text, fields }` with more of its fields.
---@param spec { path: string, first: integer, last?: integer, kind?: string, side?: string,
---    comments?: table[], reply?: string[], resolved?: boolean, text?: string[], base?: parley.Base,
---    forge?: parley.ForgeRef, outdated?: string }
function H.seed(project, spec)
    local Config = require("parley.config")
    local Store = require("parley.store")
    Config.setup({ dir = project.base })
    local info = assert(Store.locate(project.root))

    local text
    if spec.text then
        text = #spec.text > 0 and (table.concat(spec.text, "\n") .. "\n") or ""
    else
        local f = assert(io.open(project.root .. "/" .. spec.path, "rb"))
        text = f:read("*a")
        f:close()
    end

    seed_count = seed_count + 1
    local comments = {}
    for _, c in ipairs(spec.comments or {}) do
        table.insert(
            comments,
            vim.tbl_extend("force", {
                author = c[1],
                time = "2026-01-01T00:00:00Z",
                lines = vim.split(c[2], "\n", { plain = true }),
            }, c[3] or {})
        )
    end
    local thread = {
        id = ("20260101T000000Z-%04d"):format(seed_count),
        kind = spec.kind or "ai",
        path = spec.path,
        side = spec.side or "new",
        first = spec.first,
        last = spec.last or spec.first,
        base = spec.base or { snapshot = assert(Store.put_snapshot(info.dir, text)) },
        resolved = spec.resolved or false,
        outdated = spec.outdated or false,
        comments = comments,
        reply = spec.reply,
        forge = spec.forge,
    }
    local lines = vim.split(text, "\n", { plain = true })
    assert(Store.save(info.dir, thread, vim.list_slice(lines, thread.first, thread.last)))
    thread.rt = { dir = info.dir, collapsed = thread.resolved }
    return thread
end

local children = {}
local child_count = 0

---@class Child
---@field opts table
---@field job integer|nil
---@field chan integer|nil
---@field addr string|nil
local Child = {}
Child.__index = Child

local function new_addr()
    child_count = child_count + 1
    if is_windows then
        return ("\\\\.\\pipe\\parley-test-%d-%d"):format(vim.fn.getpid(), child_count)
    end
    return vim.fn.tempname() .. ".sock"
end

function Child:start()
    local o = self.opts
    self.addr = new_addr()
    local size = ("set lines=%d columns=%d"):format(o.lines, o.columns)
    local cmd
    if o.init == "real" then
        cmd = { vim.v.progpath, "--headless", "--listen", self.addr, "--cmd", size }
    else
        cmd = {
            vim.v.progpath,
            "--clean",
            "--headless",
            "--listen",
            self.addr,
            "-u",
            H.root .. "/tests/minimal_init.lua",
            "--cmd",
            size,
        }
    end
    self.job = vim.fn.jobstart(cmd, { stdin = "null" })
    if self.job <= 0 then
        error("could not start child nvim: " .. vim.inspect(cmd))
    end
    children[self] = true

    local limit = o.init == "real" and 30000 or 5000
    local deadline = vim.uv.hrtime() + limit * 1e6
    while true do
        local ok, chan = pcall(vim.fn.sockconnect, "pipe", self.addr, { rpc = true })
        if ok and chan > 0 then
            self.chan = chan
            break
        end
        if vim.uv.hrtime() > deadline then
            self:stop()
            error(("could not connect to child nvim at %s within %d ms"):format(self.addr, limit))
        end
        vim.wait(20)
    end
    if o.init == "real" then
        -- The user's config may load parley itself, from its own checkout, and set it up when the first file is read,
        -- over whatever a test set up. It is loaded now, from this checkout, so that setup comes first.
        self:lua(
            [[
                local ok, LazyConfig = pcall(require, "lazy.core.config")
                local plugin = ok and LazyConfig.plugins["parley.nvim"]
                if plugin and not plugin._.loaded then
                    plugin.dir = ...
                    require("lazy").load({ plugins = { plugin } })
                end
            ]],
            H.root
        )
    end
    self:lua("vim.opt.rtp:prepend(...)", H.root)
    -- The runtime path is set after startup, so the plugin file is sourced here, as startup would.
    self:cmd("runtime plugin/parley.lua")
end

function Child:lua(code, ...)
    return vim.rpcrequest(self.chan, "nvim_exec_lua", code, { ... })
end

function Child:cmd(ex)
    return vim.rpcrequest(self.chan, "nvim_command", ex)
end

--- Points the child's parley at `project`'s thread folder, with a short save delay.
function Child:parley(project, opts)
    self:lua(
        [[
            local base, opts = ...
            require("parley.config").setup(vim.tbl_extend("force", { dir = base, save_delay_ms = 20 }, opts or {}))
        ]],
        project.base,
        opts
    )
end

--- Maps the action keys the README suggests for a lazy.nvim `keys` spec.
function H.map_action_keys(child)
    child:lua([[
        vim.keymap.set({ "n", "x" }, "<leader>in", "<Cmd>Parley new<CR>")
        vim.keymap.set("n", "<leader>ir", "<Cmd>Parley reply<CR>")
        vim.keymap.set("n", "<leader>id", "<Cmd>Parley resolve<CR>")
        vim.keymap.set("n", "<leader>ix", "<Cmd>Parley delete<CR>")
        vim.keymap.set("n", "]r", "<Cmd>Parley next<CR>")
        vim.keymap.set("n", "[r", "<Cmd>Parley prev<CR>")
    ]])
end

local function split_keys(str)
    local keys = {}
    local i = 1
    while i <= #str do
        local name = str:match("^<[^<>%s]+>", i)
        if name then
            if name:lower() == "<leader>" then
                name = "<Space>"
            end
            table.insert(keys, name)
            i = i + #str:match("^<[^<>%s]+>", i)
        else
            local ch = str:match("^[%z\1-\127\194-\244][\128-\191]*", i)
            table.insert(keys, ch == "<" and "<lt>" or ch)
            i = i + #ch
        end
    end
    return keys
end

function Child:keys(str)
    for _, key in ipairs(split_keys(str)) do
        vim.rpcrequest(self.chan, "nvim_input", key)
        vim.wait(H.key_delay)
    end
end

--- Like `keys`, but each key does what Neovim itself does with it, whatever a config has mapped it to. Each key must
--- be a whole command: a key that waits for another, such as CTRL-W, leaves the child unable to answer.
function Child:keys_builtin(str)
    for _, key in ipairs(split_keys(str)) do
        self:lua([[vim.api.nvim_feedkeys(vim.keycode(...), "nt", false)]], key)
        vim.wait(H.key_delay)
    end
end

function Child:settle(ms)
    vim.wait(ms or 60)
    self:cmd("redraw")
end

function Child:screen()
    return self:lua([[
        vim.cmd("redraw")
        local rows = {}
        for r = 1, vim.o.lines do
            local cells = {}
            for c = 1, vim.o.columns do
                cells[#cells + 1] = vim.fn.screenstring(r, c)
            end
            rows[r] = (table.concat(cells):gsub("%s+$", ""))
        end
        return rows
    ]])
end

function Child:row(plain)
    for r, line in ipairs(self:screen()) do
        if line:find(plain, 1, true) then
            return r
        end
    end
    return nil
end

function Child:stop()
    if self.chan then
        pcall(vim.fn.chanclose, self.chan)
        self.chan = nil
    end
    if self.job then
        pcall(vim.fn.jobstop, self.job)
        vim.fn.jobwait({ self.job }, 2000)
        self.job = nil
    end
    children[self] = nil
end

function Child:restart()
    self:stop()
    self:start()
end

function H.child(opts)
    opts = vim.tbl_extend("force", { lines = 24, columns = 80 }, opts or {})
    if not opts.init then
        opts.init = vim.env.PARLEY_TEST_INIT == "real" and "real" or "minimal"
    end
    local child = setmetatable({ opts = opts }, Child)
    child:start()
    return child
end

function H.stop_all()
    for child in pairs(children) do
        child:stop()
    end
end

return H
