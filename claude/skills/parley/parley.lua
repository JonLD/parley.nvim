-- parley's command-line tool: nvim -l parley.lua <command> [args] [--dir <base folder>]
-- It runs the modules of the checkout it sits in, found by walking up from this file.

local source = debug.getinfo(1, "S").source:sub(2)
local here = vim.fs.normalize(assert(vim.uv.fs_realpath(source)))

local root
for dir in vim.fs.parents(here) do
    if vim.uv.fs_stat(vim.fs.joinpath(dir, "lua", "parley", "cli.lua")) then
        root = dir
        break
    end
end
if not root then
    io.stderr:write("parley: could not find the parley.nvim checkout above " .. here .. "\n")
    os.exit(1)
end

package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
vim.opt.rtp:prepend(root)

-- Anything that goes wrong is one "parley: " line and exit 1, never a traceback.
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
