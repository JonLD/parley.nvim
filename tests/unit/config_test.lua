local Config = require("parley.config")
local H = require("tests.harness")

local function read(rel)
    local f = assert(io.open(H.root .. "/" .. rel, "rb"))
    local text = f:read("*a"):gsub("\r\n", "\n")
    f:close()
    return text
end

return {
    {
        "the README's configuration block is config.lua's defaults",
        function()
            local defaults = read("lua/parley/config.lua"):match("\nlocal defaults = ({.-\n})\n")
            H.ok(defaults, "no defaults table in config.lua")
            local block =
                read("README.md"):match("<!%-%- config:start %-%->\n\n```lua\n(.-)\n```\n\n<!%-%- config:end %-%->")
            H.ok(block, "no configuration block between the config markers in README.md")
            H.eq(block, defaults)
        end,
    },
    {
        "the vimdoc's configuration block is config.lua's defaults",
        function()
            local defaults = read("lua/parley/config.lua"):match("\nlocal defaults = ({.-\n})\n")
            local block = read("doc/parley.txt"):match("%*parley%-configuration%*.-\n>lua\n(.-)\n<\n")
            H.ok(block, "no Lua block under *parley-configuration* in doc/parley.txt")
            local indented = defaults:gsub("\n", "\n    ")
            H.eq(block, "    " .. indented)
        end,
    },
    {
        "the vimdoc keeps to its 78 columns",
        function()
            local long = {}
            for i, line in ipairs(vim.split(read("doc/parley.txt"), "\n", { plain = true })) do
                if vim.fn.strdisplaywidth(line) > 78 then
                    table.insert(long, i)
                end
            end
            H.eq(long, {})
        end,
    },
    {
        "the known Neovim workarounds are only in view/workarounds.lua",
        function()
            local found = {}
            for _, path in ipairs(vim.fn.glob(H.root .. "/lua/parley/**/*.lua", false, true)) do
                local rel = vim.fs.normalize(path):sub(#H.root + 2)
                if rel ~= "lua/parley/view/workarounds.lua" then
                    local text = read(rel)
                    for _, pattern in ipairs({ "nvim__", "virtualedit", "vim%.v%.char", "undolevels" }) do
                        if text:find(pattern) then
                            table.insert(found, rel .. ": " .. pattern)
                        end
                    end
                end
            end
            H.eq(found, {})
        end,
    },
    {
        "the thread store requires nothing of the view",
        function()
            H.eq(read("lua/parley/threads.lua"):find("parley%.view"), nil)
            -- Nor do the modules it loads.
            local script = vim.fn.tempname() .. ".lua"
            vim.fn.writefile({
                ("vim.opt.rtp:prepend(%q)"):format(H.root),
                'require("parley.threads")',
                "local views = {}",
                "for name in pairs(package.loaded) do",
                '    if name:find("^parley%.view") then',
                "        table.insert(views, name)",
                "    end",
                "end",
                "table.sort(views)",
                'io.stdout:write(table.concat(views, " "))',
            }, script)
            local res = vim.system({ vim.v.progpath, "--clean", "--headless", "-l", script }, { text = true }):wait()
            os.remove(script)
            H.eq({ res.code, res.stderr, res.stdout }, { 0, "", "" })
        end,
    },
    {
        "setup merges options over the defaults",
        function()
            Config.setup({ save_delay_ms = 20, keys = { down = false } })
            H.eq(Config.save_delay_ms, 20)
            H.eq(Config.keys.down, false)
            H.eq(Config.keys.up, "k")
            H.eq(Config.bars, "kind")
        end,
    },
    {
        "changing the options does not change the defaults",
        function()
            Config.setup()
            Config.keys.down = "x"
            Config.save_delay_ms = 1
            Config.setup()
            H.eq(Config.keys.down, "j")
            H.eq(Config.save_delay_ms, 500)
        end,
    },
    {
        "options read before setup are the defaults",
        function()
            local original = package.loaded["parley.config"]
            package.loaded["parley.config"] = nil
            local ok, err = pcall(function()
                local Fresh = require("parley.config")
                H.eq(Fresh.save_delay_ms, 500)
                H.eq(Fresh.keys.down, "j")
                H.eq(Fresh.bars, "kind")
            end)
            package.loaded["parley.config"] = original
            assert(ok, err)
        end,
    },
    {
        "a wrong option is reported and its default used",
        function()
            local cases = {
                { { dir = 3 }, "dir", nil },
                { { save_delay_ms = "x" }, "save_delay_ms", 500 },
                { { save_delay_ms = -1 }, "save_delay_ms", 500 },
                { { bars = "both" }, "bars", "kind" },
                {
                    { keys = false },
                    "keys",
                    { down = "j", up = "k", fold_toggle = "za", fold_open = "zo", fold_close = "zc" },
                },
                { { keys = { down = 1 } }, "keys.down", "j" },
                { { keys = { down = "" } }, "keys.down", "j" },
                { { agent = 3 }, "agent", { focus = false } },
                { { agent = { focus = "yes" } }, "agent.focus", false },
                { { forge = 3 }, "forge", { hosts = {}, auto_fetch = true } },
                { { forge = { token = 3 } }, "forge.token", nil },
                { { forge = { token = { 1, 2 } } }, "forge.token", nil },
                { { forge = { token = { ["h"] = 3 } } }, "forge.token", nil },
                { { forge = { hosts = { h = 3 } } }, "forge.hosts", {} },
                { { forge = { auto_fetch = "yes" } }, "forge.auto_fetch", true },
            }
            for _, case in ipairs(cases) do
                local opts, key, default = case[1], case[2], case[3]
                local notes = {}
                local notify = vim.notify
                vim.notify = function(msg, level)
                    table.insert(notes, { msg = msg, level = level })
                end
                local ok, err = pcall(function()
                    Config.setup(opts)
                    H.eq(#notes, 1, key)
                    H.eq(notes[1].level, vim.log.levels.ERROR)
                    H.has(notes[1].msg, "invalid options, defaults used instead:")
                    H.has(notes[1].msg, "opts." .. key)
                    H.eq(Config.issues[1].key, key)
                    local value = Config
                    for part in key:gmatch("[^.]+") do
                        value = value[part]
                    end
                    H.eq(value, default)
                end)
                vim.notify = notify
                Config.setup()
                assert(ok, err)
            end
        end,
    },
    {
        "agent.send must be a function",
        function()
            local notes = {}
            local notify = vim.notify
            vim.notify = function(msg)
                table.insert(notes, msg)
            end
            local ok, err = pcall(function()
                Config.setup({ agent = { send = 3 } })
                H.eq(#notes, 1)
                H.has(notes[1], "opts.agent.send: expected a function, got 3")
                H.eq(Config.issues[1].key, "agent.send")
                H.eq(Config.agent.send, nil)
            end)
            vim.notify = notify
            Config.setup()
            assert(ok, err)
        end,
    },
    {
        "good options raise nothing",
        function()
            local notes = {}
            local notify = vim.notify
            vim.notify = function(msg)
                table.insert(notes, msg)
            end
            local ok, err = pcall(function()
                Config.setup({
                    dir = function()
                        return "x"
                    end,
                    save_delay_ms = 0,
                    bars = "author",
                    keys = { down = false, up = "K" },
                    agent = {
                        send = function()
                            return true
                        end,
                        focus = true,
                    },
                })
                H.eq(notes, {})
                H.eq(#Config.issues, 0)
            end)
            vim.notify = notify
            Config.setup()
            assert(ok, err)
        end,
    },
    {
        "a wrong forge.token is reported without its value",
        function()
            local notes = {}
            local notify = vim.notify
            vim.notify = function(msg)
                table.insert(notes, msg)
            end
            local ok, err = pcall(function()
                Config.setup({ forge = { token = { ["a.example"] = "s3cret", ["b.example"] = 3 } } })
                H.eq(#notes, 1)
                H.has(notes[1], "opts.forge.token: expected ")
                H.has(notes[1], ", got a table")
                H.eq(notes[1]:find("s3cret", 1, true), nil)
                Config.setup({ forge = "s3cret" })
                H.eq(#notes, 2)
                H.has(notes[2], "opts.forge: expected a table, got a string")
                H.eq(notes[2]:find("s3cret", 1, true), nil)
            end)
            vim.notify = notify
            Config.setup()
            assert(ok, err)
        end,
    },
    {
        "every form of forge.token is taken",
        function()
            local notes = {}
            local notify = vim.notify
            vim.notify = function(msg)
                table.insert(notes, msg)
            end
            local ok, err = pcall(function()
                local fn = function()
                    return "t"
                end
                for _, token in ipairs({
                    "t",
                    fn,
                    { "cmd", "{host}" },
                    {},
                    { ["a.example"] = "t", ["b.example"] = fn, ["c.example"] = { "cmd", "{host}" } },
                }) do
                    Config.setup({ forge = { token = token, hosts = { ["x.example"] = "fake" }, auto_fetch = false } })
                    H.eq(notes, {})
                    H.eq(Config.forge.token, token)
                    H.eq(Config.forge.auto_fetch, false)
                end
            end)
            vim.notify = notify
            Config.setup()
            assert(ok, err)
        end,
    },
    {
        "an option set on Config is read back",
        function()
            Config.setup()
            Config.bars = "author"
            H.eq(Config.bars, "author")
            Config.setup()
            H.eq(Config.bars, "kind")
        end,
    },
}
