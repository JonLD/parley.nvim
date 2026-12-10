-- Adapted from atlas.nvim's lua/atlas/core/http.lua, under the MIT licence in ATLAS-LICENSE.
local M = {}

---@alias parley.HttpMethod "GET"|"POST"|"PUT"|"PATCH"|"DELETE"

---@class parley.HttpRequest
---@field method parley.HttpMethod
---@field url string
---@field headers table<string, string> the token is in one of these, as the forge wants it
---@field body? table sent as JSON; an empty table as the object `{}`, never the array `[]`

---@class parley.HttpResult
---@field status? integer
---@field json? any the decoded body, JSON null read as nil, and nil for an empty one
---@field err? string set for a curl failure, a body that is not JSON, or a status outside 200-299
---@field unsent? true the request certainly never reached the forge; unset when answered or the outcome is unknown

--- The program run for a request, given `--config -` and the request on standard input.
---@private
---@type string[]
M.cmd = { "curl" }

-- Follows the body in curl's output, so the status can be told apart from it.
local STATUS_MARK = "__PARLEY_HTTP_STATUS:"

-- curl's exit codes for a request that never connected or never got past the TLS handshake, so never reached the
-- forge. Any other failure, such as a time out (28), an empty reply (52) or a reset (56), may come after the forge
-- had the request.
local UNSENT = {
    [1] = true, -- unsupported protocol
    [2] = true, -- failed to initialise
    [3] = true, -- malformed url
    [5] = true, -- could not resolve the proxy
    [6] = true, -- could not resolve the host
    [7] = true, -- could not connect
    [35] = true, -- TLS handshake failed
    [51] = true, -- the server's certificate failed verification (older curl)
    [53] = true, -- TLS engine not found
    [54] = true, -- could not set the TLS engine
    [58] = true, -- problem with the local certificate
    [59] = true, -- could not use the cipher
    [60] = true, -- the server's certificate failed verification
    [66] = true, -- could not initialise the TLS engine
    [77] = true, -- could not read the CA certificates
    [83] = true, -- the certificate's issuer check failed
    [90] = true, -- the pinned public key did not match
    [91] = true, -- the certificate's status was invalid
}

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

--- The text given to `curl --config -`: the whole request, headers and body included. A body is sent as JSON with
--- `data-raw`, which reads no leading `@` as a file name, and with a JSON `Content-Type` unless the request names one.
---@param req parley.HttpRequest
---@return string
function M.config(req)
    local headers = req.headers or {}
    local config = {
        "silent",
        "show-error",
        "globoff",
        "connect-timeout = 10",
        "max-time = 60",
        "request = " .. quote(req.method),
    }
    for name, value in pairs(headers) do
        table.insert(config, "header = " .. quote(("%s: %s"):format(name, value)))
    end
    if req.body ~= nil then
        local typed = vim.iter(pairs(headers)):any(function(name)
            return name:lower() == "content-type"
        end)
        if not typed then
            table.insert(config, "header = " .. quote("Content-Type: application/json"))
        end
        -- `vim.json.encode` gives `[]` for an empty table, which a forge wanting an object refuses.
        local json = next(req.body) == nil and "{}" or vim.json.encode(req.body)
        table.insert(config, "data-raw = " .. quote(json))
    end
    table.insert(config, "write-out = " .. quote(STATUS_MARK .. "%{http_code}"))
    table.insert(config, "url = " .. quote(req.url))
    return table.concat(config, "\n") .. "\n"
end

--- The parts of the headers' values that may be a token: each whole value, and the part after a scheme word, such
--- as `<token>` in `Bearer <token>`.
---@param headers table<string, string>
---@return string[]
local function secrets(headers)
    local out = {}
    for _, value in pairs(headers) do
        if value ~= "" then
            table.insert(out, value)
        end
        local part = value:match("^%S+%s+(%S.-)%s*$")
        if part then
            table.insert(out, part)
        end
    end
    return out
end

--- `text`, such as curl's stderr, on one line, without any line that holds a header's value or its token part.
---@param text string
---@param headers table<string, string>
---@return string
local function safe_text(text, headers)
    local kept = {}
    local hidden = secrets(headers)
    for line in text:gmatch("[^\r\n]+") do
        local secret = vim.iter(hidden):any(function(value)
            return line:find(value, 1, true) ~= nil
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
        return {
            err = ("curl failed (%d)"):format(out.code) .. (text ~= "" and (": " .. text) or ""),
            unsent = UNSENT[out.code],
        }
    end

    local stdout = out.stdout or ""
    local at, _, code = stdout:find(STATUS_MARK .. "(%d+)%s*$")
    local status = tonumber(code)
    if not at or not status then
        return { err = "curl gave no HTTP status" }
    end

    local body = stdout:sub(1, at - 1)
    local ok, json = pcall(vim.json.decode, body, { luanil = { object = true, array = true } })
    if status < 200 or status > 299 then
        local message = ok and type(json) == "table" and json.message
        message = type(message) == "string" and safe_text(message, headers) or ""
        if message ~= "" then
            return { status = status, err = ("HTTP %d: %s"):format(status, message) }
        end
        return { status = status, err = ("HTTP %d"):format(status) }
    elseif not body:find("%S") then
        return { status = status }
    elseif not ok then
        return { status = status, err = "the answer was not JSON" }
    end
    return { status = status, json = json }
end

--- Whether a failed request certainly wrote nothing: it never reached the forge (`unsent`), or the forge refused it
--- (`status` a 4xx). Any other failure, a 5xx (a proxy may answer one after the forge acted) or no status, may have
--- written.
---@param status integer|nil
---@param unsent boolean|nil
---@return boolean
function M.refused(status, unsent)
    return unsent == true or (status ~= nil and status >= 400 and status <= 499)
end

--- Makes the request with curl, giving it the whole request on standard input so no header or body reaches its
--- arguments. `cb` runs once, on the main loop. Notifies nothing.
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
        answer({ err = ("could not start %s"):format(M.cmd[1]), unsent = true })
    end
end

return M
