-- :checkhealth parley
local M = {}

local api = vim.api
local fn = vim.fn
local health = vim.health

local GIT_MIN = { 2, 31, 0 }

local function git_version()
    if fn.executable("git") == 0 then
        return nil, "git is not on PATH"
    end
    local res = vim.system({ "git", "--version" }, { text = true }):wait()
    local text = res.code == 0 and (res.stdout or ""):match("%d+%.%d+[%.%d]*") or nil
    local version = text and vim.version.parse(text, { strict = false })
    if not version then
        return nil, ("could not read the version from `git --version`: %s"):format(vim.trim(res.stdout or ""))
    end
    return version
end

local function check_git()
    local version, err = git_version()
    if not version then
        health.error(err, { "parley reads the repo, branch and file history with git " .. table.concat(GIT_MIN, ".") })
    elseif vim.version.lt(version, GIT_MIN) then
        health.error(
            ("git %s is older than %s"):format(tostring(version), table.concat(GIT_MIN, ".")),
            { "parley uses `git rev-parse --path-format=absolute`, which git 2.31 added" }
        )
    else
        health.ok("git " .. tostring(version))
    end
end

local function is_health(buf)
    return api.nvim_buf_get_name(buf):match("^health://") ~= nil or vim.bo[buf].filetype == "checkhealth"
end

-- The code buffer :checkhealth was run from. The report is drawn in a buffer of its own, in a new tab or a float,
-- so that buffer is the one in the window before it. A thread float stands for its code window.
local function code_buf()
    local wins = {}
    local current = api.nvim_get_current_win()
    if api.nvim_win_get_config(current).relative ~= "" then
        table.insert(wins, fn.win_getid(fn.winnr("#")))
    end
    local previous = fn.tabpagenr("#")
    if previous > 0 then
        table.insert(wins, api.nvim_tabpage_get_win(api.nvim_list_tabpages()[previous]))
    end
    table.insert(wins, current)
    local CodeWin = require("parley.view.code_win")
    for _, win in ipairs(wins) do
        if win ~= 0 and api.nvim_win_is_valid(win) then
            local code_win = CodeWin.of_float(win)
            local buf = api.nvim_win_get_buf(code_win and code_win.win or win)
            if not is_health(buf) then
                return buf
            end
        end
    end
    return nil
end

local function why_no_folder(buf)
    if not require("parley.pane").is_file(buf) then
        return "it is not a file buffer"
    end
    local name = api.nvim_buf_get_name(buf)
    if name == "" then
        return "it has no file name"
    end
    local _, err = require("parley.store").locate(vim.fs.dirname(vim.fs.normalize(fn.fnamemodify(name, ":p"))))
    return err or "its file is not in the checkout git names"
end

-- Whether a file can be made in `dir`, or in the nearest folder above it that exists when it does not exist yet. It
-- is tried by making a temporary probe file and removing it again, since what the file system reports of access
-- leaves out Windows' access lists.
---@return boolean ok, string detail, { file: string, err: string }|nil leftover the probe file, when it stayed
local function writable(dir)
    local folder = dir
    while not vim.uv.fs_stat(folder) do
        local parent = vim.fs.dirname(folder)
        if parent == folder then
            return false, "no folder above it exists"
        end
        folder = parent
    end
    local where = folder == dir and "in it" or ("in %s, as it does not exist yet"):format(folder)
    local file = vim.fs.joinpath(folder, (".parley-health-%d.tmp"):format(vim.uv.hrtime()))
    local fd, err = vim.uv.fs_open(file, "wx", tonumber("644", 8))
    if not fd then
        return false, ("a temporary probe file could not be made %s: %s"):format(where, err)
    end
    vim.uv.fs_close(fd)
    local removed, unlink_err = vim.uv.fs_unlink(file)
    local leftover = not removed and { file = file, err = tostring(unlink_err) } or nil
    return true, ("a temporary probe file was made %s"):format(where), leftover
end

local function check_keys(buf)
    local kept = require("parley.keys").kept(buf)
    if #kept == 0 then
        health.ok("no map of this buffer's own takes the place of parley's keys")
        return
    end
    for _, key in ipairs(kept) do
        health.warn(
            ("`%s` (%s) is mapped in this buffer%s, so parley does not map it here"):format(
                key.lhs,
                key.name,
                key.desc and (" as " .. key.desc) or ""
            ),
            { ("Set keys.%s to another key or to false to stop this warning"):format(key.name) }
        )
    end
end

---@return parley.Pane|nil info where the buffer is
local function check_buffer()
    health.start("parley.nvim: the current buffer")
    local buf = code_buf()
    if not buf then
        health.info("run :checkhealth parley from a code buffer to check its thread folder")
        return nil
    end
    local name = api.nvim_buf_get_name(buf)
    local label = name ~= "" and fn.fnamemodify(name, ":~:.") or ("buffer " .. buf)
    local info = require("parley.pane").of(buf)
    if not info then
        health.info(("%s has no thread folder: %s"):format(label, why_no_folder(buf)))
        return nil
    end
    health.ok("file: " .. label)
    health.ok("repo: " .. info.root)
    health.ok("branch: " .. info.branch)
    health.ok("thread folder: " .. info.dir)
    local ok, detail, leftover = writable(info.dir)
    if ok then
        health.ok(("the thread folder can be written (%s)"):format(detail))
        if leftover then
            health.warn(
                ("the probe file %s could not be removed: %s"):format(leftover.file, leftover.err),
                { "Delete it by hand" }
            )
        end
    else
        health.error(
            ("the thread folder cannot be written: %s"):format(detail),
            { "Set `dir` to a folder you can write" }
        )
    end
    check_keys(buf)
    return info
end

local function check_files(current)
    health.start("parley.nvim: thread files")
    local dirs = require("parley.threads").dirs()
    if current and not vim.tbl_contains(dirs, current) then
        table.insert(dirs, current)
    end
    if #dirs == 0 then
        health.info("no thread folder has been read yet")
        return
    end
    local any = false
    for _, dir in ipairs(dirs) do
        local _, problems = require("parley.store").load(dir)
        for _, problem in ipairs(problems) do
            any = true
            health.warn(
                ("could not read %s: %s"):format(problem.file, problem.err),
                { "parley leaves the file alone; fix or remove it, then run :Parley reload" }
            )
        end
    end
    if not any then
        health.ok(("every thread file could be read, in %d folder%s"):format(#dirs, #dirs == 1 and "" or "s"))
    end
end

local function check_watch()
    health.start("parley.nvim: watches")
    local Watch = require("parley.watch")
    for _, dir in ipairs(Watch.folders()) do
        health.ok("watching thread folder " .. dir)
    end
    if #Watch.failures == 0 then
        health.ok("every checkout and thread folder in use is watched")
        return
    end
    for _, failure in ipairs(Watch.failures) do
        health.warn(("could not watch %s: %s"):format(failure.path, failure.err), {
            "Run :Parley reload after switching branch in that checkout, or after a thread file in that folder changed",
        })
    end
end

-- Which list :Parley submit shows the pending comments in, by `forge.review_list` and whether snacks.nvim loads.
local function check_review_list()
    local option = require("parley.config").forge.review_list
    if require("parley.forge.review_list").which() == "picker" then
        health.ok("submit lists your pending comments in a snacks.nvim picker")
    elseif option == "picker" then
        health.warn(
            'submit lists your pending comments in a question: forge.review_list is "picker", but snacks.nvim '
                .. "cannot be loaded",
            { 'Install snacks.nvim, or set forge.review_list to "auto" or "question"' }
        )
    elseif option == "auto" then
        health.ok("submit lists your pending comments in a question, as snacks.nvim is not installed")
    else
        health.ok("submit lists your pending comments in a question")
    end
end

-- Which list :Parley list shows the threads in, by whether snacks.nvim loads.
local function check_list()
    if require("parley.util").has_snacks() then
        health.ok(":Parley list shows the threads in a snacks.nvim picker")
    else
        health.ok(":Parley list shows the threads in vim.ui.select, as snacks.nvim is not installed")
    end
end

-- The forge of the buffer's checkout. Where a token would come from is told by `Token.source`, which runs nothing, so
-- no token is fetched or shown.
---@param info parley.Pane|nil
local function check_forge(info)
    health.start("parley.nvim: forge")
    if fn.executable("curl") == 1 then
        health.ok("curl is on PATH")
    else
        health.warn("curl is not on PATH", { "parley fetches review threads with curl" })
    end
    check_review_list()
    if not info then
        health.info("run :checkhealth parley from a file in a git repository to check its forge")
        return
    end
    local remote, err = require("parley.forge.remote").of(info.toplevel)
    if not remote then
        health.info(("no forge: %s"):format(err))
        return
    end
    health.ok("host: " .. remote.host)
    health.ok("repo: " .. remote.repo)
    local Forge = require("parley.forge")
    local forge = Forge.of(remote.host)
    if not forge then
        local named = Forge.named(remote.host:lower()) ~= nil
        health.warn(
            Forge.unknown(remote.host),
            not named and ('Set forge.hosts to name its forge, as { ["%s"] = "<forge name>" }'):format(remote.host)
                or nil
        )
        return
    end
    health.ok(("%s serves %s"):format(forge.title, remote.host))
    local source = require("parley.forge.token").source(remote.host, forge)
    if source == "option" then
        health.ok("the token comes from forge.token")
    elseif source == "env" then
        health.ok(("the token comes from %s's environment"):format(forge.title))
    else
        health.warn(("no token for %s"):format(remote.host), { "Set forge.token" })
    end
    local request = require("parley.store").read_request(info.dir)
    if request then
        local of = Forge.get(request.forge)
        local ref = of and of.ref(request.number) or tostring(request.number)
        -- The file may have been edited by hand: a field that is not a string is shown as missing.
        local title = type(request.title) == "string" and request.title or "[title missing]"
        local state = type(request.state) == "string" and request.state or "state missing"
        health.ok(("%s %s (%s), its review threads fetched %s"):format(ref, title, state, request.fetched))
    else
        health.info("nothing has been fetched for this branch: run :Parley fetch")
    end
end

local function check_agent()
    health.start("parley.nvim: Claude")
    if require("parley.config").agent.send then
        health.ok("threads are sent through agent.send, a function of your own")
        return
    end
    local Agent = require("parley.agent")
    local buf = Agent.session()
    if buf then
        health.ok(("threads are typed into claudecode.nvim's Claude terminal, buffer %d"):format(buf))
    elseif Agent.available() then
        health.info("no Claude terminal is running: a send starts one")
    else
        -- Sending to Claude is optional, so this is not a warning.
        health.info("claudecode.nvim is not loaded yet: a send loads it, if it is installed, and starts Claude")
        health.info("without claudecode.nvim, set agent.send to a function of your own")
    end
end

function M.check()
    health.start("parley.nvim")
    if require("parley").did_setup then
        health.ok("setup() was called")
        for _, issue in ipairs(require("parley.config").issues) do
            health.warn(
                ("opts.%s: %s"):format(issue.key, issue.msg),
                { "Fix this option in the table given to setup()" }
            )
        end
    else
        health.warn("setup() was not called", {
            'Call require("parley").setup(), or give the lazy.nvim spec `opts = {}`',
        })
    end
    if fn.has("nvim-0.11") == 1 then
        health.ok("Neovim " .. tostring(vim.version()))
    else
        health.error("Neovim " .. tostring(vim.version()) .. " is older than 0.11")
    end
    check_git()
    check_list()
    local info = check_buffer()
    check_files(info and info.dir)
    check_watch()
    check_forge(info)
    check_agent()
end

return M
