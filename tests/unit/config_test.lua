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
        "the README and the vimdoc list every subcommand and every function of the Lua API",
        function()
            local readme, vimdoc = read("README.md"), read("doc/parley.txt")
            local missing = {}
            local names = vim.tbl_keys(require("parley.command").commands)
            table.sort(names)
            for _, name in ipairs(names) do
                if
                    not readme:find("| `:Parley " .. name, 1, true) and not readme:find("/ `:Parley " .. name, 1, true)
                then
                    table.insert(missing, "README.md: :Parley " .. name)
                end
                if not vimdoc:find("*:Parley-" .. name .. "*", 1, true) then
                    table.insert(missing, "doc/parley.txt: :Parley-" .. name)
                end
            end
            local api = vim.tbl_keys(require("parley.actions"))
            table.sort(api)
            for _, name in ipairs(api) do
                if not readme:find("\nparley." .. name .. "(", 1, true) then
                    table.insert(missing, "README.md: parley." .. name)
                end
                if not vimdoc:find("*parley." .. name .. "()*", 1, true) then
                    table.insert(missing, "doc/parley.txt: parley." .. name .. "()")
                end
            end
            H.eq(missing, {})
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
        "nothing outside the GitLab provider's folder is GitLab-shaped",
        function()
            -- The name in any capitalisation, so environment variables such as GITLAB_TOKEN are caught too.
            local gitlab = "[Gg][Ii][Tt][Ll][Aa][Bb]"
            H.ok(("local url = vim.env.GITLAB_URL"):find(gitlab), "the pattern misses an environment variable")
            -- GitLab's words for its requests and its short name, as whole words. The two words are caught on one line,
            -- with a hyphen or any run of spaces between them.
            local mr = "%f[%w]MRs?%f[^%w]"
            local merge_request = "%f[%w][Mm]erge[ %-]+[Rr]equest"
            local gl = "%f[%w]GL%f[^%w]"
            for _, case in ipairs({
                { mr, "MR", "an MR's", "two MRs" },
                {
                    merge_request,
                    "a merge request",
                    "a Merge Request",
                    "merge requests",
                    "a merge-request",
                    "Merge-Requests",
                    "merge   request",
                },
                { gl, "GL" },
            }) do
                for i = 2, #case do
                    H.ok(case[i]:find(case[1]), ("%s misses %q"):format(case[1], case[i]))
                end
                for _, text in ipairs({ "GLOBAL", "MRO", "mr" }) do
                    H.ok(not text:find(case[1]), ("%s catches %q"):format(case[1], text))
                end
            end
            local patterns =
                { gitlab, "PRIVATE%-TOKEN", "api/v4", "%f[%w_]iid%f[^%w_]", "merge_request", mr, merge_request, gl }
            -- What may match, by file and pattern: lines matching `line` and, when `from` is given, inside a block that
            -- opens on a line matching `from` and closes on one matching `to`.
            local allowed = {
                ["lua/parley/forge/init.lua"] = {
                    { pattern = gitlab, line = '^local builtin = { "gitlab" }$' },
                },
                ["lua/parley/config.lua"] = {
                    { pattern = gitlab, line = "^%s*%-%- ", from = "^    forge = {$", to = "^    },$" },
                    { pattern = merge_request, line = "^%s*%-%- ", from = "^    forge = {$", to = "^    },$" },
                },
            }
            local function within(lines, i, from, to)
                for j = i - 1, 1, -1 do
                    if lines[j]:find(to) then
                        return false
                    elseif lines[j]:find(from) then
                        return true
                    end
                end
                return false
            end
            local function allows(rel, pattern, lines, i)
                for _, allow in ipairs(allowed[rel] or {}) do
                    if
                        allow.pattern == pattern
                        and lines[i]:find(allow.line)
                        and (not allow.from or within(lines, i, allow.from, allow.to))
                    then
                        return true
                    end
                end
                return false
            end
            local found = {}
            local files = {}
            for _, top in ipairs({ "lua", "claude" }) do
                for name, kind in vim.fs.dir(H.root .. "/" .. top, { depth = math.huge }) do
                    local rel = top .. "/" .. name
                    if kind == "file" and not vim.startswith(rel, "lua/parley/forge/gitlab/") then
                        table.insert(files, rel)
                    end
                end
            end
            H.ok(vim.tbl_contains(files, "claude/.claude-plugin/plugin.json"), "the plugin's files are not read")
            for _, rel in ipairs(files) do
                local lines = vim.split(read(rel), "\n", { plain = true })
                for i, line in ipairs(lines) do
                    for _, pattern in ipairs(patterns) do
                        if line:find(pattern) and not allows(rel, pattern, lines, i) then
                            table.insert(found, ("%s:%d: %s"):format(rel, i, pattern))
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
                H.eq(Fresh.forge.post, "pending")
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
                { { forge = 3 }, "forge", { hosts = {}, auto_fetch = true, post = "pending", review_list = "auto" } },
                { { forge = { token = 3 } }, "forge.token", nil },
                { { forge = { token = "t" } }, "forge.token", nil },
                { { forge = { token = { "cmd", "--host" } } }, "forge.token", nil },
                { { forge = { token = { 1, 2 } } }, "forge.token", nil },
                { { forge = { token = { ["h"] = 3 } } }, "forge.token", nil },
                { { forge = { hosts = { h = 3 } } }, "forge.hosts", {} },
                { { forge = { auto_fetch = "yes" } }, "forge.auto_fetch", true },
                { { forge = { post = "live" } }, "forge.post", "pending" },
                { { forge = { post = true } }, "forge.post", "pending" },
                { { forge = { review_list = "menu" } }, "forge.review_list", "auto" },
                { { forge = { review_list = false } }, "forge.review_list", "auto" },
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
                -- A token or a command not tied to a host is refused, and the issue says to name the host.
                local forms = "a function, a command with {host} in it, or a table of hosts to a token, a function "
                    .. "or a command"
                for _, token in ipairs({ "s3cret", { "s3cret-cmd", "--host" } }) do
                    notes = {}
                    Config.setup({ forge = { token = token } })
                    H.eq(#notes, 1)
                    H.has(notes[1], ("opts.forge.token: expected %s, got a %s"):format(forms, type(token)))
                    H.eq(notes[1]:find("s3cret", 1, true), nil)
                    H.eq(Config.forge.token, nil)
                end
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
                    fn,
                    { "cmd", "{host}" },
                    { "cmd", "--host={host}", "x" },
                    {},
                    {
                        ["a.example"] = "t",
                        ["b.example"] = fn,
                        ["c.example"] = { "cmd", "{host}" },
                        ["d.example"] = { "cmd" },
                    },
                }) do
                    local forge =
                        { token = token, hosts = { ["x.example"] = "fake" }, auto_fetch = false, post = "comment" }
                    Config.setup({ forge = forge })
                    H.eq(notes, {})
                    H.eq(Config.forge.token, token)
                    H.eq(Config.forge.auto_fetch, false)
                    H.eq(Config.forge.post, "comment")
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
