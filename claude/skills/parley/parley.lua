-- parley's command-line tool: nvim -l parley.lua <command> [args] [--dir <base folder>]
-- It runs parley.nvim's Lua code from the first of these folders that holds it: the checkout this file sits in;
-- $PARLEY_NVIM; the parley that the Neovim named by $NVIM runs; lazy.nvim's default install folder. Claude Code may run
-- this file from a copy in its plugin cache, outside any checkout; the later ones find parley from there.

local function has_parley(dir)
    return dir ~= nil and vim.uv.fs_stat(vim.fs.joinpath(dir, "lua", "parley", "cli.lua")) ~= nil
end

--- Each returns a folder that may hold parley.nvim, or nil.
local finders = {
    function()
        local source = debug.getinfo(1, "S").source:sub(2)
        local here = vim.uv.fs_realpath(source)
        for dir in vim.fs.parents(vim.fs.normalize(here or source)) do
            if has_parley(dir) then
                return dir
            end
        end
    end,
    function()
        local dir = vim.env.PARLEY_NVIM
        return dir ~= "" and dir or nil
    end,
    function()
        local addr = vim.env.NVIM
        if not addr or addr == "" then
            return nil
        end
        local ok, chan = pcall(vim.fn.sockconnect, "pipe", addr, { rpc = true })
        if not ok or chan <= 0 then
            return nil
        end
        local found, files = pcall(vim.rpcrequest, chan, "nvim_get_runtime_file", "lua/parley/cli.lua", false)
        pcall(vim.fn.chanclose, chan)
        if found and type(files) == "table" and type(files[1]) == "string" then
            -- lua/parley/cli.lua, three names up to the folder that holds lua/
            return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(files[1]))))
        end
    end,
    function()
        return vim.fs.joinpath(vim.fn.stdpath("data"), "lazy", "parley.nvim")
    end,
}

local root
for _, find in ipairs(finders) do
    local dir = find()
    if has_parley(dir) then
        root = vim.fs.normalize(dir)
        break
    end
end
if not root then
    -- The command is the first argument that is not --dir or its folder.
    local i = 1
    while arg[i] == "--dir" do
        i = i + 2
    end
    -- The Stop hook runs wherever Claude does; without parley there is nothing for it to do.
    if arg[i] == "stop" then
        os.exit(0)
    end
    io.stderr:write("parley: could not find parley.nvim; set $PARLEY_NVIM to its folder\n")
    os.exit(1)
end

package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
vim.opt.rtp:prepend(root)

-- Anything that goes wrong is one "parley: " line and exit 1, never a traceback. The tool prints every failure it
-- meets itself; what parley's modules would also notify in Neovim, such as git not running, would print it twice.
vim.notify = function() end
local ran, code = pcall(function()
    return require("parley.cli").main(arg, {
        stdin = function()
            return io.stdin:read("*a")
        end,
        out = function(s)
            io.stdout:write(s)
        end,
        err = function(s)
            io.stderr:write(s)
        end,
    })
end)
if not ran then
    io.stderr:write("parley: " .. (tostring(code):gsub("\n", " ")) .. "\n")
    code = 1
end
io.stdout:flush()
io.stderr:flush()
os.exit(code)
