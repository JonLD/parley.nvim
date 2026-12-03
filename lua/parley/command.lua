-- The subcommands of `:Parley`.
local M = {}

local KINDS = { ai = true, gl = true }

---@type table<string, fun(cmd: vim.api.keyset.create_user_command.command_args)>
M.commands = {
    new = function(cmd)
        local kind = cmd.fargs[2]
        if kind and not KINDS[kind] then
            error(("parley: unknown kind %q, use ai or gl"):format(kind), 0)
        end
        if cmd.range > 0 then
            require("parley.actions").new_thread(kind, cmd.line1, cmd.line2)
        else
            require("parley.actions").new_thread(kind)
        end
    end,
    reply = function()
        require("parley.actions").reply()
    end,
    resolve = function()
        require("parley.actions").resolve()
    end,
    delete = function()
        require("parley.actions").delete()
    end,
    next = function()
        require("parley.actions").jump(1)
    end,
    prev = function()
        require("parley.actions").jump(-1)
    end,
    reload = function()
        require("parley.threads").reload()
    end,
    bars = function()
        local options = require("parley.config").options
        options.bars = options.bars == "kind" and "author" or "kind"
        vim.cmd("redraw!")
    end,
}

---@return string[]
local function names()
    local list = vim.tbl_keys(M.commands)
    table.sort(list)
    return list
end

---@param cmd vim.api.keyset.create_user_command.command_args
function M.run(cmd)
    local name = cmd.fargs[1]
    if not name then
        vim.ui.select(names(), { prompt = "Parley" }, function(choice)
            if choice then
                M.commands[choice](vim.tbl_extend("force", cmd, { fargs = { choice } }))
            end
        end)
        return
    end
    local sub = M.commands[name]
    if not sub then
        error(("parley: unknown subcommand %q, use one of: %s"):format(name, table.concat(names(), ", ")), 0)
    end
    sub(cmd)
end

---@param lead string the argument being typed
---@param line string the whole command line
---@return string[]
function M.complete(lead, line)
    local args = vim.split((line:gsub("^.-Parley!?%s*", "")), "%s+")
    local candidates
    if #args == 1 then
        candidates = names()
    elseif #args == 2 and args[1] == "new" then
        candidates = { "ai", "gl" }
    else
        return {}
    end
    return vim.tbl_filter(function(name)
        return name:sub(1, #lead) == lead
    end, candidates)
end

return M
