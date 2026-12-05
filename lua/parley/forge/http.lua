-- Adapted from atlas.nvim's lua/atlas/core/http.lua, under the MIT licence in ATLAS-LICENSE.
local M = {}

---@class parley.HttpRequest
---@field method "GET"
---@field url string
---@field headers table<string, string> the token is in one of these, as the forge wants it

---@class parley.HttpResult
---@field status? integer
---@field json? any the decoded body, JSON null read as nil
---@field err? string set for a curl failure, a body that is not JSON, or a status outside 200-299

--- The program run for a request, given `--config -` and the request on standard input.
---@type string[]
M.cmd = { "curl" }

-- Follows the body in curl's output, so the status can be told apart from it.
local STATUS_MARK = "__PARLEY_HTTP_STATUS:"

--- A value quoted as curl's config file reads it.
---@param value string
---@return string
local function quote(value)
    local escaped = value
        :gsub("\\", "\\\\")
        :gsub('"', '\\"')
        :gsub("\t", "\\t")
        :gsub("\n", "\\n")
        :gsub("\r", "\\r")
        :gsub("\v", "\\v")
    return '"' .. escaped .. '"'
end

--- The text given to `curl --config -`: the whole request, headers included.
---@param req parley.HttpRequest
---@return string
function M.config(req)
    local config = {
        "silent",
        "show-error",
        "globoff",
        "connect-timeout = 10",
        "max-time = 60",
        "request = " .. quote(req.method),
    }
    for name, value in pairs(req.headers or {}) do
        table.insert(config, "header = " .. quote(("%s: %s"):format(name, value)))
    end
    table.insert(config, "write-out = " .. quote(STATUS_MARK .. "%{http_code}"))
    table.insert(config, "url = " .. quote(req.url))
    return table.concat(config, "\n") .. "\n"
end

--- `text`, such as curl's stderr, on one line, without any line that holds a header's value: a value may be a token.
---@param text string
---@param headers table<string, string>
---@return string
local function safe_text(text, headers)
    local kept = {}
    for line in text:gmatch("[^\r\n]+") do
        local secret = vim.iter(pairs(headers)):any(function(_, value)
            return value ~= "" and line:find(value, 1, true) ~= nil
        end)
        if not secret and vim.trim(line) ~= "" then
            table.insert(kept, vim.trim(line))
        end
    end
    return table.concat(kept, " | ")
end

--- What curl's exit gives as a result.
---@param out vim.SystemCompleted
---@param headers table<string, string>
---@return parley.HttpResult
local function result(out, headers)
    if out.code ~= 0 then
        local text = safe_text(out.stderr or "", headers)
        return { err = ("curl failed (%d)"):format(out.code) .. (text ~= "" and (": " .. text) or "") }
    end

    local stdout = out.stdout or ""
    local at, _, code = stdout:find(STATUS_MARK .. "(%d+)%s*$")
    local status = tonumber(code)
    if not at or not status then
        return { err = "curl gave no HTTP status" }
    end

    local ok, json = pcall(vim.json.decode, stdout:sub(1, at - 1), { luanil = { object = true, array = true } })
    if status < 200 or status > 299 then
        local message = ok and type(json) == "table" and json.message
        message = type(message) == "string" and safe_text(message, headers) or ""
        if message ~= "" then
            return { status = status, err = ("HTTP %d: %s"):format(status, message) }
        end
        return { status = status, err = ("HTTP %d"):format(status) }
    elseif not ok then
        return { status = status, err = "the answer was not JSON" }
    end
    return { status = status, json = json }
end

--- Makes the request with curl, giving it the whole request on standard input so no header reaches its arguments.
--- `cb` runs once, on the main loop. Notifies nothing.
---@param req parley.HttpRequest
---@param cb fun(res: parley.HttpResult)
function M.request(req, cb)
    local headers = req.headers or {}
    local function answer(res)
        vim.schedule(function()
            cb(res)
        end)
    end

    local cmd = vim.list_extend(vim.deepcopy(M.cmd), { "--config", "-" })
    local ok = pcall(vim.system, cmd, { stdin = M.config(req), text = true }, function(out)
        answer(result(out, headers))
    end)
    if not ok then
        answer({ err = ("could not start %s"):format(M.cmd[1]) })
    end
end

return M
