-- Usage: nvim --clean --headless -l tests/run.lua [-v] [-j <jobs>] [<filter> ...]
-- Runs the test files whose path contains any of the plain-text filters (every file without one), each file in its
-- own Neovim, up to <jobs> at once (default 4: more makes the screen tests' waits time out under load, worst with
-- PARLEY_TEST_INIT=real). Prints failures and a summary; -v also prints each test that passed.
local script = vim.fs.normalize(vim.fn.fnamemodify(arg[0], ":p"))
local root = vim.fs.dirname(vim.fs.dirname(script))
package.path = root .. "/?.lua;" .. root .. "/?/init.lua;" .. package.path
vim.opt.rtp:prepend(root)

local function out(line)
    io.stdout:write(line, "\n")
end

local function usage(msg)
    io.stderr:write(msg, "\nusage: nvim --clean --headless -l tests/run.lua [-v] [-j <jobs>] [<filter> ...]\n")
    os.exit(2)
end

local verbose, jobs, only = false, 4, nil
local filters = {}
local i = 1
while i <= #arg do
    local a = arg[i]
    if a == "-v" then
        verbose = true
    elseif a == "-j" then
        jobs = tonumber(arg[i + 1])
        if not jobs or jobs < 1 then
            usage("-j needs a number of jobs, 1 or more")
        end
        i = i + 1
    elseif a == "--file" then
        -- Internal: run one file in this Neovim, as each job does.
        only = arg[i + 1]
        i = i + 1
    elseif vim.startswith(a, "-") then
        usage("unknown option " .. a)
    else
        table.insert(filters, a)
    end
    i = i + 1
end

local SUMMARY = "^(%d+) passed, (%d+) failed$"

--- Runs the tests of one file in this Neovim and prints a line for each, then the summary line.
---@return integer failed
local function run_file(path)
    local H = require("tests.harness")
    local rel = path:sub(#root + 2)
    local passed, failed = 0, 0
    local function report_failure(label, err)
        failed = failed + 1
        out("FAIL " .. label)
        for _, line in ipairs(vim.split(tostring(err), "\n", { plain = true })) do
            out("    " .. line)
        end
    end
    local ok, tests = pcall(dofile, path)
    if not ok then
        report_failure(rel, tests)
    else
        for _, test in ipairs(tests) do
            local label = rel .. ": " .. test[1]
            local ran, err = xpcall(test[2], debug.traceback)
            H.stop_all()
            if ran then
                passed = passed + 1
                out("PASS " .. label)
            else
                report_failure(label, err)
            end
        end
    end
    out(("%d passed, %d failed"):format(passed, failed))
    return failed
end

if only then
    local failed = run_file(only)
    io.stdout:flush()
    os.exit(failed > 0 and 1 or 0)
end

local files = {}
for _, dir in ipairs({ "tests/unit", "tests/screen" }) do
    local found = vim.fn.glob(root .. "/" .. dir .. "/*_test.lua", false, true)
    table.sort(found)
    for _, path in ipairs(found) do
        path = vim.fs.normalize(path)
        local wanted = #filters == 0
        for _, filter in ipairs(filters) do
            wanted = wanted or path:find(filter, 1, true) ~= nil
        end
        if wanted then
            table.insert(files, path)
        end
    end
end

-- Each file's output, by its index in `files`, once its job has ended.
local results = {} ---@type table<integer, { code: integer, stdout: string, stderr: string }>
local next_file, running = 1, 0

local function start()
    while running < jobs and next_file <= #files do
        local index = next_file
        next_file = next_file + 1
        running = running + 1
        local cmd = { vim.v.progpath, "--clean", "--headless", "-l", script, "--file", files[index] }
        vim.system(cmd, { text = true }, function(res)
            results[index] = { code = res.code, stdout = res.stdout or "", stderr = res.stderr or "" }
            running = running - 1
        end)
    end
end

local passed, failed = 0, 0
-- Prints each file's output in the order of `files`, as soon as it and every file before it have ended.
local printed = 0
local function print_ready()
    while results[printed + 1] do
        printed = printed + 1
        local res, rel = results[printed], files[printed]:sub(#root + 2)
        local lines = vim.split(vim.trim(res.stdout:gsub("\r", "")), "\n", { plain = true })
        local p, f = (lines[#lines] or ""):match(SUMMARY)
        if p then
            table.remove(lines)
            passed, failed = passed + tonumber(p), failed + tonumber(f)
            for _, line in ipairs(lines) do
                if verbose or not vim.startswith(line, "PASS ") then
                    out(line)
                end
            end
        else
            failed = failed + 1
            out(("FAIL %s: its Neovim ended with code %d before finishing"):format(rel, res.code))
            local said = vim.trim(res.stdout .. "\n" .. res.stderr)
            if said ~= "" then
                for _, line in ipairs(vim.split(said, "\n", { plain = true })) do
                    out("    " .. line)
                end
            end
        end
        io.stdout:flush()
    end
end

start()
while printed < #files do
    -- Wakes when the next file to print has ended, or a job has ended and another file can start.
    vim.wait(50, function()
        return results[printed + 1] ~= nil or (running < jobs and next_file <= #files)
    end)
    print_ready()
    start()
end

out(("%d passed, %d failed"):format(passed, failed))
io.stdout:flush()
os.exit(failed > 0 and 1 or 0)
