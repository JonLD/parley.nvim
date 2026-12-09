local Config = require("parley.config")
local Fake = require("tests.forge_fake")
local H = require("tests.harness")
local Token = require("parley.forge.token")

local HOSTS = { "h.example", "a.example", "b.example", "c.example", "forge.example", "other.example" }

--- Runs `body` with the token option `token` and the made-up forge installed with `spec`, given to `body`, then
--- forgets every token found and puts the options back.
local function with_token(token, spec, body)
    local fake = Fake.install(spec)
    Config.setup({ forge = { token = token } })
    local ok, err = pcall(body, fake)
    for _, host in ipairs(HOSTS) do
        Token.forget(host)
    end
    Fake.uninstall()
    Config.setup()
    assert(ok, err)
end

--- Waits for `Token.get`'s answer, which must come on the main loop.
local function get(host, forge)
    local done, token, err, fast
    Token.get(host, forge, function(t, e)
        done, token, err, fast = true, t, e, vim.in_fast_event()
    end)
    local answered = vim.wait(10000, function()
        return done
    end)
    H.ok(answered, "no answer from Token.get for " .. host)
    H.eq(fast, false, "the callback ran in a fast event")
    return token, err
end

--- A Lua script, run by `nvim -l`, that appends its first argument to `<script>.runs` and prints it with a newline.
local function echo_script()
    local script = H.tmpdir() .. "/echo.lua"
    H.write(script, {
        "local f = assert(io.open(arg[0] .. '.runs', 'ab'))",
        "f:write(arg[1], '\\n')",
        "f:close()",
        "io.stdout:write(arg[1], '\\n')",
    })
    return script
end

local function nvim_l(script, ...)
    return { vim.v.progpath, "--clean", "--headless", "-l", script, ... }
end

--- A token command that runs a shell script starting a child, as a wrapper around a password manager does: the script
--- waits for the child, or with `background` leaves it running and ends at once, the child holding its output open.
--- The child writes its pid, then sleeps longer than a test waits; the test stops it with `stop_child` if it is still
--- there. Returns the command and a function giving the child's pid once it is written.
---@param background boolean
---@return string[], fun(): integer|nil
local function wrapper(background)
    local dir = H.tmpdir()
    local child, pidfile = dir .. "/child.lua", dir .. "/child.pid"
    H.write(child, {
        "local f = assert(io.open(arg[1], 'wb'))",
        "f:write(tostring(vim.uv.os_getpid()))",
        "f:close()",
        "vim.uv.sleep(15000)",
    })
    local line = ('"%s" --clean --headless -l "%s" "%s"'):format(vim.v.progpath, child, pidfile)
    local cmd
    if vim.fn.has("win32") == 1 then
        local script = dir .. "/wrapper.cmd"
        H.write(script, { "@echo off", background and ('start "" /b ' .. line) or line })
        cmd = { "cmd.exe", "/c", script, "{host}" }
    else
        local script = dir .. "/wrapper.sh"
        H.write(script, { background and (line .. " &") or line })
        cmd = { "sh", script, "{host}" }
    end
    return cmd, function()
        local text = H.read(pidfile)
        return text and tonumber(text[1])
    end
end

--- Kills the process `pid` if it is still running.
---@param pid integer|nil
local function stop_child(pid)
    if pid and vim.api.nvim_get_proc(pid) then
        vim.uv.kill(pid, "sigkill")
    end
end

return {
    {
        "a string or a command without {host}, set straight into the options, is no token and the environment is asked",
        function()
            local spec = {
                env = function(host)
                    return host == "forge.example" and "env-t" or nil
                end,
            }
            local script = echo_script()
            for _, token in ipairs({ "s3cret-abc", nvim_l(script, "s3cret-abc") }) do
                with_token(nil, spec, function(fake)
                    Config.forge.token = token
                    H.eq(Token.source("h.example", fake), nil)
                    H.eq({ get("h.example", fake) }, { nil, "no token for h.example: set forge.token" })
                    H.eq(Token.source("forge.example", fake), "env")
                    H.eq({ get("forge.example", fake) }, { "env-t" })
                end)
            end
            H.eq(H.read(script .. ".runs"), nil)
        end,
    },
    {
        "a command with {host} in it is run for any host",
        function()
            local script = echo_script()
            with_token(nvim_l(script, "t-{host}"), nil, function(fake)
                H.eq(Token.source("h.example", fake), "option")
                H.eq({ get("h.example", fake) }, { "t-h.example" })
            end)
        end,
    },
    {
        "a function is asked for the host's token",
        function()
            local token = function(host)
                return host .. "-t"
            end
            with_token(token, nil, function(fake)
                H.eq({ get("h.example", fake) }, { "h.example-t" })
                H.eq(Token.source("h.example", fake), "option")
            end)
        end,
    },
    {
        "a function that errors or gives nil gives no token, and no traceback",
        function()
            local fns = {
                function()
                    error("broken")
                end,
                function()
                    return nil
                end,
            }
            for _, fn in ipairs(fns) do
                with_token(fn, nil, function(fake)
                    H.eq({ get("h.example", fake) }, { nil, "the forge.token function gave no token for h.example" })
                end)
            end
        end,
    },
    {
        "a command is run for the host once, until the host's token is forgotten",
        function()
            local script = echo_script()
            with_token(nvim_l(script, "{host}"), nil, function(fake)
                H.eq({ get("h.example", fake) }, { "h.example" })
                H.eq({ get("h.example", fake) }, { "h.example" })
                H.eq(H.read(script .. ".runs"), { "h.example" })
                Token.forget("h.example")
                H.eq({ get("h.example", fake) }, { "h.example" })
                H.eq(H.read(script .. ".runs"), { "h.example", "h.example" })
            end)
        end,
    },
    {
        "a command that fails says so without its output",
        function()
            local script = H.tmpdir() .. "/fail.lua"
            H.write(script, { "io.stdout:write('leaked-out')", "io.stderr:write('leaked-err')", "os.exit(3)" })
            with_token({ ["h.example"] = nvim_l(script) }, nil, function(fake)
                H.eq({ get("h.example", fake) }, { nil, "the forge.token command failed for h.example (exit 3)" })
            end)
        end,
    },
    {
        "a command that gives no answer in time is stopped and says so, without its output or arguments",
        function()
            local script = H.tmpdir() .. "/slow.lua"
            H.write(script, { "io.stdout:write('leaked-out')", "io.stdout:flush()", "vim.uv.sleep(20000)" })
            local limit = Token.timeout_ms
            Token.timeout_ms = 500
            local ok, err = pcall(with_token, { ["h.example"] = nvim_l(script, "secret-arg") }, nil, function(fake)
                H.eq({ get("h.example", fake) }, {
                    nil,
                    "the forge.token command gave no answer for h.example in 0.5 seconds",
                })
            end)
            Token.timeout_ms = limit
            assert(ok, err)
            H.eq(Token.timeout_ms, 30000)
        end,
    },
    {
        "a token command's time limit stops its child too",
        function()
            local cmd, pid = wrapper(false)
            local limit = Token.timeout_ms
            Token.timeout_ms = 3000
            local ok, err = pcall(with_token, { ["h.example"] = cmd }, nil, function(fake)
                local done, token, msg
                Token.get("h.example", fake, function(t, e)
                    done, token, msg = true, t, e
                end)
                H.ok(vim.wait(2900, pid), "the child did not start")
                H.ok(
                    vim.wait(5000, function()
                        return done
                    end),
                    "no answer once the time limit was up"
                )
                H.eq({ token, msg }, { nil, "the forge.token command gave no answer for h.example in 3 seconds" })
                -- The answer comes at the limit; `taskkill /T` may take some seconds more to stop the tree.
                H.ok(
                    vim.wait(8000, function()
                        return vim.api.nvim_get_proc(pid()) == nil
                    end),
                    "the child is still running"
                )
            end)
            Token.timeout_ms = limit
            stop_child(pid())
            assert(ok, err)
        end,
    },
    {
        "a wrapper that ends while its child holds its output is answered at the limit, and no ended pid is killed",
        function()
            local cmd, pid = wrapper(true)
            local limit, system, kill = Token.timeout_ms, vim.system, vim.uv.kill
            local procs, killed = {}, {} ---@type vim.SystemObj[], string[]
            vim.system = function(argv, ...)
                local proc = system(argv, ...)
                if argv[1]:lower():find("taskkill", 1, true) then
                    table.insert(killed, "taskkill " .. argv[#argv])
                else
                    table.insert(procs, proc)
                end
                return proc
            end
            vim.uv.kill = function(to, signal)
                table.insert(killed, "kill " .. to)
                return kill(to, signal)
            end
            Token.timeout_ms = 3000
            local ok, err = pcall(with_token, { ["h.example"] = cmd }, nil, function(fake)
                local done, msg
                Token.get("h.example", fake, function(_, e)
                    done, msg = vim.uv.now(), e
                end)
                local asked = vim.uv.now()
                H.ok(vim.wait(2900, pid), "the child did not start")
                local root = procs[1]
                H.ok(
                    vim.wait(2900, function()
                        return root:is_closing()
                    end),
                    "the wrapper did not end"
                )
                H.ok(
                    vim.wait(5000, function()
                        return done
                    end),
                    "no answer once the time limit was up"
                )
                H.ok(done - asked < 4500, ("answered %d ms after the ask"):format(done - asked))
                H.eq(msg, "the forge.token command gave no answer for h.example in 3 seconds")
                vim.wait(300)
                for _, call in ipairs(killed) do
                    H.ok(
                        call ~= "kill " .. root.pid and call ~= "taskkill " .. root.pid,
                        "killed the ended pid: " .. call
                    )
                end
            end)
            vim.system, vim.uv.kill, Token.timeout_ms = system, kill, limit
            stop_child(pid())
            assert(ok, err)
        end,
    },
    {
        "a command that cannot be started names its first word",
        function()
            with_token({ ["h.example"] = { "parley-no-such-program", "secret-arg" } }, nil, function(fake)
                local token, err = get("h.example", fake)
                H.eq(token, nil)
                H.has(err, "parley-no-such-program")
                H.has(err, "h.example")
                H.eq(err:find("secret-arg", 1, true), nil)
            end)
        end,
    },
    {
        "a table of hosts gives each host its own token, and none to a host it does not name",
        function()
            local script = echo_script()
            local token = { ["a.example"] = "ta", ["B.Example"] = nvim_l(script, "{host}-tb") }
            with_token(token, nil, function(fake)
                H.eq({ get("a.example", fake) }, { "ta" })
                H.eq({ get("b.example", fake) }, { "b.example-tb" })
                H.eq(Token.source("a.example", fake), "option")
                H.eq(Token.source("b.example", fake), "option")
                H.eq(Token.source("c.example", fake), nil)
                H.eq({ get("c.example", fake) }, { nil, "no token for c.example: set forge.token" })
            end)
        end,
    },
    {
        "with no option the forge's environment gives the token",
        function()
            local spec = {
                env = function(host)
                    return host == "forge.example" and "env-t" or nil
                end,
            }
            with_token(nil, spec, function(fake)
                H.eq({ get("forge.example", fake) }, { "env-t" })
                H.eq(Token.source("forge.example", fake), "env")
                H.eq(Token.source("other.example", fake), nil)
                H.eq({ get("other.example", fake) }, { nil, "no token for other.example: set forge.token" })
            end)
        end,
    },
    {
        "source runs no command and calls no function",
        function()
            local called = 0
            local token = function()
                called = called + 1
                return "t"
            end
            with_token(token, nil, function(fake)
                H.eq(Token.source("h.example", fake), "option")
                H.eq(called, 0)
            end)
            local script = echo_script()
            with_token(nvim_l(script, "{host}"), nil, function(fake)
                H.eq(Token.source("h.example", fake), "option")
                H.eq(H.read(script .. ".runs"), nil)
            end)
        end,
    },
}
