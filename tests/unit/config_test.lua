local H = require("tests.harness")
local config = require("parley.config")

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
                    for _, pattern in ipairs({ "nvim__", "virtualedit", "vim%.v%.char" }) do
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
        "setup merges options over the defaults",
        function()
            config.setup({ save_delay_ms = 20, keys = { down = false } })
            H.eq(config.options.save_delay_ms, 20)
            H.eq(config.options.keys.down, false)
            H.eq(config.options.keys.up, "k")
            H.eq(config.options.bars, "kind")
        end,
    },
    {
        "changing the options does not change the defaults",
        function()
            config.setup()
            config.options.keys.down = "x"
            config.options.save_delay_ms = 1
            config.setup()
            H.eq(config.options.keys.down, "j")
            H.eq(config.options.save_delay_ms, 500)
        end,
    },
}
