local H = require("tests.harness")
local Store = require("parley.store")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end

-- A child showing `p`'s threads in a.lua, with every notification kept in _G.notes. Unless `custom` is false, a
-- stand-in sender keeps the prompt in _G.sent.
local function start(p, custom)
    local child = H.child()
    child:lua([[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
    ]])
    child:parley(p)
    if custom ~= false then
        child:lua([[require("parley.config").agent.send = function(p) _G.sent = p return true end]])
    end
    H.map_action_keys(child)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:lua([[
        require("parley.view").setup()
        require("parley.threads").attach(0)
        require("parley.view").refresh(true)
    ]])
    child:settle()
    return child
end

local WHY = { { "Claude", "why?" } }

local function file_of(t)
    return t.rt.dir .. "/" .. t.id .. ".md"
end
local function on_disk(t)
    return (assert(Store.read(t.rt.dir, t.id)))
end
-- The screen row that holds `plain`, as text, or nil.
local function line_with(child, plain)
    local row = child:row(plain)
    return row and child:screen()[row] or nil
end
local function header(child)
    return line_with(child, "AI you and Claude") or ""
end
local function with_claude(child)
    return header(child):find("with Claude", 1, true) ~= nil
end
-- Sends the thread on line `line` with `:Parley send`.
local function send_line(child, line)
    child:lua([[vim.api.nvim_win_set_cursor(0, { ..., 0 })]], line)
    child:cmd("Parley send")
    child:settle()
end
local function prompt(...)
    return ("Answer parley threads %s, using the parley skill."):format(table.concat({ ... }, " "))
end
local function warnings(child)
    local out = {}
    for _, note in ipairs(child:lua([[return _G.notes]])) do
        if note[2] == vim.log.levels.WARN then
            table.insert(out, note[1])
        end
    end
    return out
end
-- Stands in for claudecode.nvim's terminal module, with a terminal buffer as its Claude terminal (_G.term). It
-- keeps what it is given to type in _G.got.
local function stub_claudecode(child)
    child:lua([[
        _G.term = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_open_term(_G.term, {})
        _G.active = _G.term
        package.loaded["claudecode.terminal"] = {
            get_active_terminal_bufnr = function()
                return _G.active
            end,
            send_to_terminal = function(text)
                _G.got = text
                return true
            end,
        }
    ]])
end

return {
    {
        "send turns the reply into a sent comment and types the prompt",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = WHY, reply = { "please check" } })
            local child = start(p)
            send_line(child, 5)
            local saved = on_disk(t)
            local last = saved.comments[#saved.comments]
            H.eq({ #saved.comments, last.author, last.lines, saved.reply }, { 2, "You", { "please check" }, nil })
            H.eq(child:lua([[return _G.sent]]), prompt(t.id))
            H.has(header(child), "with Claude")
        end,
    },
    {
        "u after send does not bring the reply back",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = WHY })
            local child = start(p)
            child:keys("]r<leader>irhello<Esc>")
            -- Back to the code line, from where :Parley send finds the thread.
            child:keys("]r")
            child:keys(":Parley send<CR>")
            child:settle()
            child:keys("j")
            child:settle()
            H.ok(child:lua([[return require("parley.view").focused() ~= nil]]), "the cursor is not in the thread")
            child:keys("u")
            child:settle()
            H.eq(child:lua([[return #vim.fn.undotree().entries]]), 0, "the thread buffer kept its undo history")
            H.ok(not child:row("You (draft)"), "the float shows a draft again")
            H.eq(
                child:lua(
                    [[
                        local thread = require("parley.threads").get(...)
                        return thread.reply or vim.NIL
                    ]],
                    t.rt.dir,
                    t.id
                ),
                vim.NIL
            )
            H.eq(on_disk(t).reply, nil)
        end,
    },
    {
        "send all sends only waiting AI threads of the folder",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local replied = H.seed(p, { path = "a.lua", first = 3, comments = WHY, reply = { "one" } })
            local asked = H.seed(p, { path = "a.lua", first = 6, comments = { { "You", "two" } } })
            H.seed(p, { path = "a.lua", first = 9, comments = { { "You", "q" }, { "Claude", "a" } } })
            H.seed(p, { path = "a.lua", first = 12, kind = "gl", comments = { { "You", "q" } }, reply = { "draft" } })
            local away = H.seed(p, { path = "a.lua", first = 15, comments = WHY, reply = { "five" } })
            local child = start(p)
            -- Already with Claude: not waiting, so not sent again.
            child:lua([[require("parley.threads").get(...).rt.with_agent = true]], away.rt.dir, away.id)
            child:cmd("Parley send all")
            child:settle()
            H.eq(child:lua([[return _G.sent]]), prompt(replied.id, asked.id))
            H.eq(on_disk(away).reply, { "five" })
        end,
    },
    {
        "a reply from Claude clears with Claude",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = { { "You", "is this right?" } } })
            local child = start(p)
            send_line(child, 5)
            H.ok(with_claude(child), "the header does not say with Claude: " .. header(child))
            local thread = on_disk(t)
            table.insert(thread.comments, { author = "Claude", time = "2026-01-02T00:00:00Z", lines = { "yes" } })
            assert(Store.save(t.rt.dir, thread, Store.quote(t.rt.dir, thread)))
            child:lua([[require("parley.threads").sync_file(...)]], t.rt.dir, t.id)
            child:settle()
            H.has(header(child), "unread")
            H.ok(not with_claude(child), "the header still says with Claude: " .. header(child))
        end,
    },
    {
        "stopped clears with Claude",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = { { "You", "is this right?" } } })
            local child = start(p)
            send_line(child, 5)
            H.ok(with_claude(child), "the header does not say with Claude: " .. header(child))
            child:lua([[require("parley.agent").stopped()]])
            child:settle()
            H.ok(not with_claude(child), "the header still says with Claude: " .. header(child))
        end,
    },
    {
        "no session: send says so and changes nothing",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = WHY, reply = { "please check" } })
            local child = start(p, false)
            local before = H.read(file_of(t))
            send_line(child, 5)
            local warned = warnings(child)
            H.eq(#warned, 1, vim.inspect(warned))
            H.has(warned[1], "no Claude session")
            H.eq(H.read(file_of(t)), before)
            H.ok(child:row("You (draft)  please check"), "the float does not show the reply")
            H.ok(not with_claude(child), "the header says with Claude: " .. header(child))
        end,
    },
    {
        "the terminal sender hands the prompt to claudecode",
        function()
            local p = H.project({ ["a.lua"] = numbered(5) })
            local child = start(p, false)
            stub_claudecode(child)
            H.eq(
                child:lua([[return { { require("parley.agent").terminal_send("hello") }, _G.got }]]),
                { { true }, "hello" }
            )
            H.eq(
                child:lua([[
                    _G.active, _G.got = nil, nil
                    return { { require("parley.agent").terminal_send("hello") }, _G.got or vim.NIL }
                ]]),
                { { false, "no Claude session: start one with :ClaudeCode" }, vim.NIL }
            )
        end,
    },
    {
        "closing the Claude terminal clears with Claude",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = { { "You", "is this right?" } } })
            local child = start(p, false)
            stub_claudecode(child)
            send_line(child, 5)
            H.eq(child:lua([[return _G.got]]), prompt(t.id))
            H.ok(with_claude(child), "the header does not say with Claude: " .. header(child))
            child:lua([[
                local other = vim.api.nvim_create_buf(false, true)
                vim.api.nvim_open_term(other, {})
                vim.api.nvim_exec_autocmds("TermClose", { buffer = other })
            ]])
            child:settle()
            H.ok(with_claude(child), "another terminal closing cleared with Claude")
            child:lua([[vim.api.nvim_exec_autocmds("TermClose", { buffer = _G.term })]])
            child:settle()
            H.ok(not with_claude(child), "the header still says with Claude: " .. header(child))
        end,
    },
    {
        "the stop command clears with Claude in the Neovim it names",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = { { "You", "is this right?" } } })
            local child = start(p)
            send_line(child, 5)
            H.ok(with_claude(child), "the header does not say with Claude: " .. header(child))
            local cmd = { vim.v.progpath, "--clean", "-l", H.root .. "/claude/skills/parley/parley.lua", "stop" }
            local res = vim.system(cmd, { cwd = p.root, text = true, env = { NVIM = child.addr } }):wait()
            H.eq({ res.code, res.stdout, res.stderr }, { 0, "", "" })
            child:settle()
            H.ok(not with_claude(child), "the header still says with Claude: " .. header(child))
        end,
    },
    {
        "the installed tool finds parley through the Neovim it runs in",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            H.seed(p, { path = "a.lua", first = 5, comments = { { "You", "is this right?" } } })
            local child = start(p)
            send_line(child, 5)
            H.ok(with_claude(child), "the header does not say with Claude: " .. header(child))
            local tool = H.install_claude_plugin() .. "/skills/parley/parley.lua"
            local cmd = { vim.v.progpath, "--clean", "-l", tool, "stop" }
            -- A data folder without lazy.nvim's parley, so only the Neovim at $NVIM can supply it.
            local data = H.tmpdir()
            local env = { NVIM = child.addr, PARLEY_NVIM = "", XDG_DATA_HOME = data, LOCALAPPDATA = data }
            local res = vim.system(cmd, { cwd = p.root, text = true, env = env }):wait()
            H.eq({ res.code, res.stdout, res.stderr }, { 0, "", "" })
            child:settle()
            H.ok(not with_claude(child), "the header still says with Claude: " .. header(child))
        end,
    },
}
