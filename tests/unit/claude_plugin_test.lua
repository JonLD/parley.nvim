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

return {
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
            for word in read("claude/skills/parley/SKILL.md"):gmatch("parley%.lua (%S+)") do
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
