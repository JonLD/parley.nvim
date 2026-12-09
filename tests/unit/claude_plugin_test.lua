local H = require("tests.harness")

local function read(rel)
    local f = assert(io.open(H.root .. "/" .. rel, "rb"))
    local text = f:read("*a"):gsub("\r\n", "\n")
    f:close()
    return text
end

local function exists(rel)
    return vim.uv.fs_stat(H.root .. "/" .. rel) ~= nil
end

--- Runs `parley.lua` from a copy of `claude/` outside the repo, as Claude Code's plugin cache may hold it, with
--- environment variables `env`.
---@return vim.SystemCompleted
local function installed_tool(cwd, env, ...)
    local plugin = H.install_claude_plugin()
    local cmd = { vim.v.progpath, "--clean", "-l", plugin .. "/skills/parley/parley.lua", ... }
    return vim.system(cmd, { cwd = cwd, text = true, env = env }):wait()
end

--- Environment in which nothing points the installed tool at parley: no $PARLEY_NVIM, no $NVIM, and a data folder
--- with no lazy.nvim plugins in it.
local function nowhere()
    local data = H.tmpdir()
    return { PARLEY_NVIM = "", NVIM = "", XDG_DATA_HOME = data, LOCALAPPDATA = data }
end

return {
    {
        "the installed tool finds parley through PARLEY_NVIM",
        function()
            local p = H.project({ ["a.lua"] = { "one", "two" } })
            local thread = H.seed(p, { path = "a.lua", first = 1, comments = { { "You", "why?" } } })
            -- With an empty data folder, lazy.nvim's folder cannot be where it was found.
            local env = vim.tbl_extend("force", nowhere(), { PARLEY_NVIM = H.root })
            local res = installed_tool(p.root, env, "list", "--dir", p.base)
            H.eq({ res.code, res.stderr }, { 0, "" })
            H.has(res.stdout, thread.id)
        end,
    },
    {
        "the installed tool says where to point it",
        function()
            local res = installed_tool(H.tmpdir(), nowhere(), "list")
            H.eq(
                { res.code, res.stderr },
                { 1, "parley: could not find parley.nvim; set $PARLEY_NVIM to its folder\n" }
            )
        end,
    },
    {
        "the installed hook stays quiet without parley",
        function()
            local res = installed_tool(H.tmpdir(), nowhere(), "stop")
            H.eq({ res.code, res.stdout, res.stderr }, { 0, "", "" })
        end,
    },
    {
        "the marketplace, plugin and hooks files are valid JSON",
        function()
            local market = vim.json.decode(read(".claude-plugin/marketplace.json"))
            vim.json.decode(read("claude/.claude-plugin/plugin.json"))
            vim.json.decode(read("claude/hooks/hooks.json"))
            H.eq(#market.plugins, 1)
            local source = market.plugins[1].source:gsub("^%./", "")
            H.ok(exists(source .. "/.claude-plugin/plugin.json"), "no plugin.json in " .. source)
        end,
    },
    {
        "the plugin version is 0.4.0",
        function()
            H.eq(vim.json.decode(read("claude/.claude-plugin/plugin.json")).version, "0.4.0")
        end,
    },
    {
        "the Stop hook runs the tool that ships with the skill",
        function()
            local hooks = vim.json.decode(read("claude/hooks/hooks.json")).hooks
            H.ok(hooks.Stop, "no Stop hook")
            local command = hooks.Stop[1].hooks[1].command
            local script = "${CLAUDE_PLUGIN_ROOT}/skills/parley/parley.lua"
            H.ok(command:find(script, 1, true), "the Stop hook does not run " .. script .. ": " .. command)
            H.ok(exists("claude/skills/parley/parley.lua"), "no claude/skills/parley/parley.lua")
        end,
    },
    {
        "the skill names only commands the tool has",
        function()
            local allowed = { list = true, show = true, reply = true, new = true, draft = true }
            local named, unknown = 0, {}
            local skill = read("claude/skills/parley/SKILL.md")
            -- Unquoted, a Windows path loses its backslashes in Git Bash.
            H.eq(skill:match('nvim %-l [^"][^\n]*'), nil)
            for word in skill:gmatch('parley%.lua"? (%S+)') do
                named = named + 1
                word = word:gsub("[^%w%-]+$", "")
                if not allowed[word] then
                    table.insert(unknown, word)
                end
            end
            H.ok(named > 0, "SKILL.md never runs parley.lua")
            H.eq(unknown, {})
        end,
    },
}
