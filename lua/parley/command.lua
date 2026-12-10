-- The subcommands of `:Parley`.
local Util = require("parley.util")

local M = {}

-- Where `:Parley post` may send a post once, whatever `forge.post` says.
local MODES = { pending = true, comment = true }
-- The kinds `:Parley list` lists one of.
local KINDS = { ai = true, review = true }

---@type table<string, fun(cmd: vim.api.keyset.create_user_command.command_args)>
M.commands = {
    new = function(cmd)
        local kind = cmd.fargs[2]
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
    edit = function()
        require("parley.actions").edit()
    end,
    next = function()
        require("parley.actions").jump(1)
    end,
    prev = function()
        require("parley.actions").jump(-1)
    end,
    list = function(cmd)
        local what = table.concat(vim.list_slice(cmd.fargs, 2), " ")
        if what == "" then
            require("parley.actions").list()
        elseif KINDS[what] then
            require("parley.actions").list(what)
        else
            Util.error(("unknown argument %q, use :Parley list, :Parley list ai or :Parley list review"):format(what))
        end
    end,
    send = function(cmd)
        local what = table.concat(vim.list_slice(cmd.fargs, 2), " ")
        if what == "" then
            require("parley.actions").send()
        elseif what == "all" then
            require("parley.actions").send_all()
        else
            Util.error(("unknown argument %q, use :Parley send or :Parley send all"):format(what))
        end
    end,
    post = function(cmd)
        local args = vim.list_slice(cmd.fargs, 2)
        local all = args[1] == "all"
        if all then
            table.remove(args, 1)
        end
        local mode = args[1]
        if #args > 1 or (mode and not MODES[mode]) then
            local what = table.concat(vim.list_slice(cmd.fargs, 2), " ")
            return Util.error(("unknown argument %q, use :Parley post [all] [pending|comment]"):format(what))
        end
        if all then
            require("parley.actions").post_all(mode)
        else
            require("parley.actions").post(mode)
        end
    end,
    submit = function()
        require("parley.actions").submit()
    end,
    fetch = function(cmd)
        local what = table.concat(vim.list_slice(cmd.fargs, 2), " ")
        if what == "" then
            require("parley.actions").fetch()
        elseif what:match("^[1-9]%d*$") then
            require("parley.actions").fetch(tonumber(what))
        else
            Util.error(("unknown argument %q, use :Parley fetch or :Parley fetch <number>"):format(what))
        end
    end,
    reload = function()
        require("parley.threads").reload({ report = true })
    end,
    bars = function()
        local Config = require("parley.config")
        Config.bars = Config.bars == "kind" and "author" or "kind"
        vim.cmd("redraw!")
    end,
}

---@return string[]
local function names()
    local list = vim.tbl_keys(M.commands)
    table.sort(list)
    return list
end

---@return string[]
local function modes()
    local list = vim.tbl_keys(MODES)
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
        Util.error(("unknown subcommand %q, use one of: %s"):format(name, table.concat(names(), ", ")))
        return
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
    elseif #args == 2 and (args[1] == "new" or args[1] == "list") then
        candidates = { "ai", "review" }
    elseif #args == 2 and args[1] == "send" then
        candidates = { "all" }
    elseif #args == 2 and args[1] == "post" then
        candidates = vim.list_extend({ "all" }, modes())
    elseif #args == 3 and args[1] == "post" and args[2] == "all" then
        candidates = modes()
    else
        return {}
    end
    return vim.tbl_filter(function(name)
        return name:sub(1, #lead) == lead
    end, candidates)
end

return M
