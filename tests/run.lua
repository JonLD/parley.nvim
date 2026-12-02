-- Usage: nvim --clean --headless -l tests/run.lua [plain substring of a test file path]
local root = vim.fs.normalize(vim.fn.fnamemodify(arg[0], ":p:h:h"))
package.path = root .. "/?.lua;" .. root .. "/?/init.lua;" .. package.path
vim.opt.rtp:prepend(root)

local H = require("tests.harness")
local filter = arg[1]

local function out(line)
    io.stdout:write(line, "\n")
end

local files = {}
for _, dir in ipairs({ "tests/unit", "tests/screen" }) do
    local found = vim.fn.glob(root .. "/" .. dir .. "/*_test.lua", false, true)
    table.sort(found)
    for _, path in ipairs(found) do
        path = vim.fs.normalize(path)
        if not filter or path:find(filter, 1, true) then
            table.insert(files, path)
        end
    end
end

local passed, failed = 0, 0

local function report_failure(label, err)
    failed = failed + 1
    out("FAIL " .. label)
    for _, line in ipairs(vim.split(tostring(err), "\n", { plain = true })) do
        out("    " .. line)
    end
end

for _, path in ipairs(files) do
    local rel = path:sub(#root + 2)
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
end

out(("%d passed, %d failed"):format(passed, failed))
io.stdout:flush()
os.exit(failed > 0 and 1 or 0)
