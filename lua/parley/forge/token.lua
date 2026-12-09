local Config = require("parley.config")

local M = {}

-- The token each host's function or command gave, by lower-cased host, with the function or command it came from:
-- a token is used again while `forge.token` still holds the same function or table.
---@type table<string, { from: function|string[], token: string }>
local found = {}

--- Milliseconds a token command may take before it is stopped.
---@private
M.timeout_ms = 30000

---@param value any
---@return boolean
local function is_command(value)
    return type(value) == "table" and #value > 0 and vim.islist(value)
end

--- What `forge.token` gives for `host`: a string, a function, a command, or nil. At the top, only a function or a
--- command with `{host}` in it counts, so a token is always tied to a host; any other table maps hosts to a token, a
--- function or a command.
---@param host string lower case
---@return string|function|string[]|nil
local function option(host)
    local token = Config.forge.token
    if type(token) == "function" then
        return token
    elseif is_command(token) then
        local for_host = vim.iter(token):any(function(item)
            return type(item) == "string" and item:find("{host}", 1, true) ~= nil
        end)
        return for_host and token or nil
    elseif type(token) ~= "table" then
        return nil
    end
    for named, value in pairs(token) do
        if named:lower() == host then
            return value
        end
    end
end

--- Stops `proc` and every process it started, such as a shell wrapper's child: with `taskkill /T` on Windows, and
--- elsewhere by its process group, which it leads as it was started detached. Once `proc` has ended, its pid may be
--- another process's, so on Windows nothing is killed, and elsewhere only its group, whose id no new process can take
--- while any of the group lives.
---@param proc vim.SystemObj
local function stop_tree(proc)
    local function stop_root()
        if not proc:is_closing() then
            pcall(proc.kill, proc, "sigkill")
        end
    end
    if vim.fn.has("win32") == 1 then
        if proc:is_closing() then
            return
        end
        local taskkill = vim.fs.joinpath(os.getenv("SystemRoot") or "C:\\Windows", "System32", "taskkill.exe")
        local cmd = { taskkill, "/T", "/F", "/PID", tostring(proc.pid) }
        if not pcall(vim.system, cmd, { text = true }, stop_root) then
            stop_root()
        end
    elseif not vim.uv.kill(-proc.pid, "sigkill") then
        stop_root()
    end
end

--- Runs the command, with each `{host}` in it replaced by the host, and gives `answer` its trimmed output; one that
--- takes longer than `M.timeout_ms` is answered as timed out then, and stopped with every process it started. Neither
--- the output nor the arguments go in an error.
---@param cmd string[]
---@param host string
---@param answer fun(token: string|nil, err: string|nil)
local function run(cmd, host, answer)
    local argv = vim.tbl_map(function(item)
        return (item:gsub("{host}", function()
            return host
        end))
    end, cmd)
    local limit, stopped = M.timeout_ms, false
    local timer = assert(vim.uv.new_timer())
    local function close_timer()
        if not timer:is_closing() then
            timer:stop()
            timer:close()
        end
    end
    local detach = vim.fn.has("win32") == 0
    local ok, proc = pcall(vim.system, argv, { text = true, detach = detach }, function(res)
        close_timer()
        if stopped then
            return
        elseif res.code ~= 0 then
            return answer(nil, ("the forge.token command failed for %s (exit %d)"):format(host, res.code))
        end
        local token = vim.trim(res.stdout or "")
        if token == "" then
            return answer(nil, ("the forge.token command gave no token for %s"):format(host))
        end
        answer(token)
    end)
    if not ok then
        close_timer()
        return answer(nil, ("could not start the forge.token command for %s: %s did not run"):format(host, argv[1]))
    end
    ---@cast proc vim.SystemObj
    timer:start(
        limit,
        0,
        vim.schedule_wrap(function()
            -- The command may have ended while this waited to run.
            if timer:is_closing() then
                return
            end
            stopped = true
            close_timer()
            -- Answered now: a child still holding the command's output would hold back its exit until it ends.
            local msg = "the forge.token command gave no answer for %s in %g seconds"
            answer(nil, msg:format(host, limit / 1000))
            stop_tree(proc)
        end)
    )
end

--- What would supply a token for `host`: the `forge.token` option, the forge's environment, or nothing. Runs no
--- command and calls no function of the option.
---@param host string
---@param forge parley.Forge
---@return "option"|"env"|nil
function M.source(host, forge)
    host = host:lower()
    if option(host) ~= nil then
        return "option"
    elseif forge.env_token(host) then
        return "env"
    end
end

--- Finds the token for `host` and gives it to `cb` on the main loop, or nil and why not. A function's or a
--- command's token is kept for the host until `forget`.
---@param host string
---@param forge parley.Forge
---@param cb fun(token: string|nil, err: string|nil)
function M.get(host, forge, cb)
    host = host:lower()
    local value = option(host)

    local function answer(token, err)
        if token and (type(value) == "function" or type(value) == "table") then
            found[host] = { from = value, token = token }
        end
        vim.schedule(function()
            cb(token, err)
        end)
    end

    local kept = found[host]
    if kept and kept.from == value then
        return answer(kept.token)
    end

    if value == nil then
        local token = forge.env_token(host)
        if token then
            return answer(token)
        end
        return answer(nil, ("no token for %s: set forge.token"):format(host))
    elseif type(value) == "string" then
        return answer(value)
    elseif type(value) == "function" then
        local ok, token = pcall(value, host)
        if ok and type(token) == "string" and token ~= "" then
            return answer(token)
        end
        return answer(nil, ("the forge.token function gave no token for %s"):format(host))
    end
    run(value, host, answer)
end

--- Forgets the token kept for `host`, so the next `get` asks for it again.
---@param host string
function M.forget(host)
    found[host:lower()] = nil
end

return M
