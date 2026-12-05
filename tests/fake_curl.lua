-- A made-up curl for tests, run as `nvim --clean --headless -l tests/fake_curl.lua <args>`. It reads its standard
-- input whole, then answers from these environment variables, each prefixed `PARLEY_FAKE_CURL_`:
--   ARGS    a file its arguments are appended to, as one line
--   STDIN   a file its standard input is written to
--   BODY    printed first, then the `write-out` text its input asks for, `%{http_code}` replaced by STATUS
--   STDERR  printed on stderr
--   EXIT    its exit code, 0 when unset
local input = io.stdin:read("*a") or ""

local function env(name)
    return os.getenv("PARLEY_FAKE_CURL_" .. name)
end

local function save(path, mode, text)
    if path then
        local f = assert(io.open(path, mode))
        f:write(text)
        f:close()
    end
end

save(env("ARGS"), "ab", table.concat(arg, " ") .. "\n")
save(env("STDIN"), "wb", input)

local ESCAPES = { t = "\t", n = "\n", r = "\r", v = "\v" }

local write_out = ""
for line in input:gmatch("[^\n]+") do
    local value = line:match('^write%-out = "(.*)"$')
    if value then
        write_out = value:gsub("\\(.)", function(c)
            return ESCAPES[c] or c
        end)
    end
end

local status = env("STATUS") or "000"
io.stdout:write(env("BODY") or "", (write_out:gsub("%%{http_code}", function()
    return status
end)))
io.stdout:flush()
io.stderr:write(env("STDERR") or "")
io.stderr:flush()
os.exit(tonumber(env("EXIT") or "0"))
