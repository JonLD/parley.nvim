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
