local H = require("tests.harness")
local Http = require("parley.forge.http")

local TOKEN = "s3cret-TOKEN"
local FAKE = { vim.v.progpath, "--clean", "--headless", "-l", H.root .. "/tests/fake_curl.lua" }
local VARS = { "ARGS", "STDIN", "BODY", "STATUS", "STDERR", "EXIT" }

---@param url? string
---@return parley.HttpRequest
local function req(url)
    return { method = "GET", url = url or "https://h.example/api/thing?x=1", headers = { ["X-Token"] = TOKEN } }
end

--- A POST of `body`, with `headers` besides the token's.
---@param body table
---@param headers? table<string, string>
---@return parley.HttpRequest
local function post(body, headers)
    local request = req()
    request.method = "POST"
    request.body = body
    request.headers = vim.tbl_extend("force", request.headers, headers or {})
    return request
end

--- The value of the config line `<name> = "..."`, read back as curl reads it, or nil when there is none.
---@param stdin string
---@param name string
---@return string|nil
local function config_value(stdin, name)
    for _, line in ipairs(vim.split(stdin, "\n", { plain = true })) do
        local value = line:match("^" .. vim.pesc(name) .. ' = "(.*)"$')
        if value then
            return (value:gsub("\\(.)", "%1"))
        end
    end
end

--- Runs `request` against the made-up curl answering as `answer` says (its keys are the fake's variables without
--- their prefix), and returns the result, what curl was given on standard input and its arguments. The result must
--- come once, on the main loop, and never hold the token.
---@param answer table<string, string>
---@param request? parley.HttpRequest
---@param cmd? string[]
---@return parley.HttpResult, string|nil stdin, string[]|nil args
local function fetch(answer, request, cmd)
    local dir = H.tmpdir()
    answer = vim.tbl_extend("keep", answer, { ARGS = dir .. "/args", STDIN = dir .. "/stdin" })
    for _, name in ipairs(VARS) do
        vim.env["PARLEY_FAKE_CURL_" .. name] = answer[name]
    end
    Http.cmd = cmd or FAKE

    local results, fast = {}, nil
    local ok, err = pcall(Http.request, request or req(), function(res)
        table.insert(results, res)
        fast = vim.in_fast_event()
    end)
    vim.wait(10000, function()
        return #results > 0
    end)
    vim.wait(50)
    Http.cmd = { "curl" }
    for _, name in ipairs(VARS) do
        vim.env["PARLEY_FAKE_CURL_" .. name] = nil
    end

    assert(ok, err)
    H.eq(#results, 1, "the callback ran " .. #results .. " times")
    H.eq(fast, false, "the callback ran in a fast event")
    local res = results[1]
    H.ok(not vim.inspect(res):find(TOKEN, 1, true), "the result holds the token: " .. vim.inspect(res))

    local stdin = H.read(answer.STDIN)
    return res, stdin and table.concat(stdin, "\n"), H.read(answer.ARGS)
end

return {
    {
        "a 200 is decoded, with JSON null read as nil, and the request goes on standard input",
        function()
            local res, stdin, args = fetch({ BODY = '{"a":1,"b":null}', STATUS = "200" })
            H.eq(res, { status = 200, json = { a = 1 } })
            H.eq(args, { "--config -" })
            H.has(stdin, "X-Token: " .. TOKEN)
            H.has(stdin, 'url = "https://h.example/api/thing?x=1"')
            H.has(stdin, 'request = "GET"')
            H.has(stdin, "connect-timeout = 10")
            H.has(stdin, "max-time = 60")
            H.ok(not stdin:find("data-raw", 1, true), "a GET with no body sent one")
            H.ok(not stdin:lower():find("content-type", 1, true), "a GET with no body sent a content type")
        end,
    },
    {
        "a POST's body goes in the config text as JSON, with a JSON content type, and never in the arguments",
        function()
            local body = { body = 'a "note"\nover two lines\\', position = { new_line = 3 } }
            local res, stdin, args = fetch({ BODY = '{"id":7}', STATUS = "201" }, post(body))
            H.eq(res, { status = 201, json = { id = 7 } })
            H.eq(args, { "--config -" })
            H.has(stdin, 'request = "POST"')
            H.has(stdin, 'header = "Content-Type: application/json"')
            H.eq(vim.json.decode(config_value(stdin, "data-raw")), body)
        end,
    },
    {
        "a body keeps the content type the request gives, whatever its capitals",
        function()
            local _, stdin = fetch(
                { BODY = "{}", STATUS = "200" },
                post({ a = 1 }, { ["content-type"] = "application/merge-patch+json" })
            )
            H.has(stdin, 'header = "content-type: application/merge-patch+json"')
            H.ok(not stdin:find("application/json", 1, true), "a second content type was sent")
        end,
    },
    {
        "an empty body table is sent as the JSON object {}, not the array []",
        function()
            for _, body in ipairs({ {}, vim.empty_dict() }) do
                local stdin = Http.config(post(body))
                H.eq(config_value(stdin, "data-raw"), "{}")
                H.has(stdin, 'header = "Content-Type: application/json"')
            end
        end,
    },
    {
        "a body string starting with @ is sent as text, never read as a file name",
        function()
            local body = { body = "@notes.txt" }
            local _, stdin = fetch({ BODY = "{}", STATUS = "200" }, post(body))
            H.eq(vim.json.decode(config_value(stdin, "data-raw")), body)
            for _, line in ipairs(vim.split(stdin, "\n", { plain = true })) do
                local option = line:match("^(data[%w%-]*) =")
                H.ok(not option or option == "data-raw", "the body was sent with " .. tostring(option))
            end
        end,
    },
    {
        "an empty or white-space body with a 2xx status is no data and no error",
        function()
            H.eq(fetch({ BODY = "", STATUS = "200" }), { status = 200 })
            H.eq(fetch({ BODY = " \t ", STATUS = "201" }), { status = 201 })
        end,
    },
    {
        "a 204 with no body is no data and no error",
        function()
            H.eq(fetch({ STATUS = "204" }), { status = 204 })
        end,
    },
    {
        "an empty body with a status outside 200-299 is still an error",
        function()
            H.eq(fetch({ BODY = "", STATUS = "500" }), { status = 500, err = "HTTP 500" })
            H.eq(fetch({ BODY = "  ", STATUS = "404" }), { status = 404, err = "HTTP 404" })
        end,
    },
    {
        "curl failing to resolve the host or to connect is unsent",
        function()
            local res = fetch({ EXIT = "6", STDERR = "curl: (6) Could not resolve host: h.example\n" })
            H.eq(res, { err = "curl failed (6): curl: (6) Could not resolve host: h.example", unsent = true })
            res = fetch({ EXIT = "7", STDERR = "curl: (7) Failed to connect to h.example port 443\n" })
            H.eq(res, { err = "curl failed (7): curl: (7) Failed to connect to h.example port 443", unsent = true })
        end,
    },
    {
        "curl timing out or getting an empty reply leaves unsent unset, as the forge may have had the request",
        function()
            H.eq(fetch({ EXIT = "28" }), { err = "curl failed (28)" })
            H.eq(fetch({ EXIT = "52", STDERR = "curl: (52) Empty reply from server\n" }), {
                err = "curl failed (52): curl: (52) Empty reply from server",
            })
        end,
    },
    {
        "a url holding a quote and a backslash is written escaped on one line",
        function()
            local url = [[https://h.example/a"b\c]]
            local _, stdin = fetch({ BODY = "{}", STATUS = "200" }, req(url))
            local lines = vim.tbl_filter(function(line)
                return vim.startswith(line, "url = ")
            end, vim.split(stdin, "\n", { plain = true }))
            H.eq(lines, { [[url = "https://h.example/a\"b\\c"]] })
            local read_back = lines[1]:match('^url = "(.*)"$'):gsub("\\(.)", "%1")
            H.eq(read_back, url)
        end,
    },
    {
        "a status outside 200-299 is an error with the body's message when it has one",
        function()
            local res = fetch({ BODY = '{"message":"404 Project Not Found"}', STATUS = "404" })
            H.eq(res.status, 404)
            H.eq(res.err, "HTTP 404: 404 Project Not Found")
            res = fetch({ BODY = '{"error":"nope"}', STATUS = "404" })
            H.eq(res.err, "HTTP 404")
            res = fetch({ BODY = "not json", STATUS = "404" })
            H.eq(res.err, "HTTP 404")
            res = fetch({ BODY = '{"message":"401 Unauthorized"}', STATUS = "401" })
            H.eq(res.status, 401)
            H.ok(vim.startswith(res.err, "HTTP 401"), res.err)
        end,
    },
    {
        "a 200 whose body is not JSON is an error",
        function()
            local res = fetch({ BODY = "<html>", STATUS = "200" })
            H.eq(res.status, 200)
            H.eq(res.err, "the answer was not JSON")
            H.eq(res.json, nil)
        end,
    },
    {
        "curl failing gives its exit code and stderr, and no status",
        function()
            local res = fetch({ EXIT = "28", STDERR = "curl: (28) Operation timed out\n" })
            H.eq(res, { err = "curl failed (28): curl: (28) Operation timed out" })
        end,
    },
    {
        "curl that cannot be started says so, is unsent, and the callback still runs once",
        function()
            local res = fetch({}, nil, { "no-such-program-xyz" })
            H.eq(res, { err = "could not start no-such-program-xyz", unsent = true })
        end,
    },
    {
        "an error body whose message echoes the token gives no message",
        function()
            local message = vim.json.encode({ message = "bad header X-Token: " .. TOKEN })
            local res = fetch({ BODY = message, STATUS = "401" })
            H.eq(res, { status = 401, err = "HTTP 401" })
            message = vim.json.encode({ message = "first line\nX-Token: " .. TOKEN })
            res = fetch({ BODY = message, STATUS = "401" })
            H.eq(res, { status = 401, err = "HTTP 401: first line" })
        end,
    },
    {
        "an error line holding a header's token part is dropped",
        function()
            local request = req()
            request.headers = { Authorization = "Bearer " .. TOKEN }
            local stderr = "curl: (28) Operation timed out\ntoken " .. TOKEN .. " refused\n"
            local res = fetch({ EXIT = "28", STDERR = stderr }, request)
            H.eq(res, { err = "curl failed (28): curl: (28) Operation timed out" })
            local message = vim.json.encode({ message = "first line\ntoken " .. TOKEN .. " refused" })
            res = fetch({ BODY = message, STATUS = "401" }, request)
            H.eq(res, { status = 401, err = "HTTP 401: first line" })
        end,
    },
    {
        "the token is in no result, even when curl's stderr echoes its input",
        function()
            local echo = Http.config(req())
            H.has(echo, TOKEN)
            local answers = {
                { BODY = '{"a":1}', STATUS = "200" },
                { BODY = '{"message":"404 Project Not Found"}', STATUS = "404" },
                { BODY = "<html>", STATUS = "200" },
                { BODY = "", STATUS = "401" },
                { EXIT = "28" },
            }
            for _, answer in ipairs(answers) do
                answer.STDERR = "curl: (28) Operation timed out\n" .. echo
                fetch(answer)
            end
            local res = fetch({ EXIT = "28", STDERR = echo .. "curl: (28) Operation timed out\n" })
            H.ok(vim.startswith(res.err, "curl failed (28): "), res.err)
            H.has(res.err, "curl: (28) Operation timed out")
            fetch({ STDERR = echo }, nil, { "no-such-program-xyz" })
        end,
    },
}
