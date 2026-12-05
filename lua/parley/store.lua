local Config = require("parley.config")
local Format = require("parley.format")
local Util = require("parley.util")

local M = {}

local is_windows = vim.fn.has("win32") == 1
-- Seconds an unused snapshot is kept after it was written.
local SNAPSHOT_GRACE_S = 600
-- How many times `update` reads, changes and writes a thread file that another program writes each time in between.
local UPDATE_TRIES = 5
-- Milliseconds `update` waits before its first try again when the rename was refused; each wait doubles.
local HELD_WAIT_MS = 10
-- The errors of a rename refused because another program has the file open at that instant, as on Windows while
-- the other writer reads it.
local HELD = { EPERM = true, EACCES = true, EBUSY = true }

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    return text
end

--- The text of the file at `path`, or nil and no error when there is no such file.
---@return string|nil text, string|nil err
local function read_text(path)
    local stat, stat_err, name = vim.uv.fs_stat(path)
    if not stat then
        if name == "ENOENT" then
            return nil
        end
        return nil, ("could not read %s: %s"):format(path, stat_err)
    end
    local text = read_file(path)
    if not text then
        return nil, ("could not read %s"):format(path)
    end
    return text
end

--- Writes `text` beside `path`, in a file of this process's own, then renames it over `path`. With `unchanged`, the
--- rename happens only when `unchanged()` is true just before it; otherwise nothing is written and the result is false.
---@param unchanged? fun(): boolean
---@return boolean|nil ok, string|nil err, boolean|nil held the rename was refused as `HELD` names
local function write_file(path, text, unchanged)
    local tmp = ("%s.%d.tmp"):format(path, vim.uv.os_getpid())
    local function fail(err)
        vim.uv.fs_unlink(tmp)
        return nil, ("could not write %s: %s"):format(path, err)
    end
    local made, mkdir_err = pcall(vim.fn.mkdir, vim.fs.dirname(path), "p")
    if not made then
        return fail(mkdir_err)
    end
    local f, open_err = io.open(tmp, "wb")
    if not f then
        return fail(open_err)
    end
    local wrote, write_err = f:write(text)
    local closed, close_err = f:close()
    if not wrote or not closed then
        return fail(write_err or close_err)
    end
    if unchanged and not unchanged() then
        vim.uv.fs_unlink(tmp)
        return false
    end
    local renamed, rename_err, rename_name = vim.uv.fs_rename(tmp, path)
    if not renamed then
        local _, err = fail(rename_err)
        return nil, err, HELD[rename_name] == true
    end
    return true
end

local function real(path)
    local resolved = vim.uv.fs_realpath(path)
    return resolved and vim.fs.normalize(resolved) or nil
end

--- Runs git in `dir` with `args` and `opts`, as `vim.system` takes them, and waits for it. Nil and why not when git
--- could not be started at all.
---@param args string[]
---@param opts vim.SystemOpts
---@return vim.SystemCompleted|nil res, string|nil err
local function run_git(dir, args, opts)
    local ok, proc = pcall(vim.system, vim.list_extend({ "git", "-C", dir }, args), opts)
    if not ok then
        return nil, ("could not run git: %s"):format((tostring(proc):gsub("^.-:%d+: ", "")))
    end
    return proc:wait()
end

--- Git's output, or nil and why not. `ran` is false when git could not be started at all, which is reported.
---@return string|nil out, string|nil err, boolean|nil ran
local function git(dir, ...)
    local res, err = run_git(dir, { ... }, { text = true })
    if not res then
        Util.error_once(err)
        return nil, err, false
    end
    if res.code ~= 0 then
        return nil, vim.trim(res.stderr or ""), true
    end
    return res.stdout or ""
end

--- Every run of "\", "/" and ":" becomes "%"; lower-cased on Windows.
function M.slug(s)
    local out = s:gsub("[\\/:]+", "%%")
    return is_windows and out:lower() or out
end

--- What a `dir` function is given to choose the thread folder.
---@class parley.FolderInfo
---@field root string the main checkout, shared by its linked worktrees
---@field branch string the current branch, or "@detached"
---@field repo_slug string `root` as one folder name
---@field branch_slug string `branch` as one folder name

--- Where a checkout keeps its threads.
---@class parley.Repo
---@field root string the main checkout, shared by its linked worktrees
---@field toplevel string the checkout the folder is in
---@field gitdir string the checkout's own git folder
---@field branch string the current branch, or "@detached"
---@field dir string the thread folder

-- folder -> { root, toplevel, gitdir } of the checkout it is in. Which checkout a folder is in does not change with
-- the branch, so git is asked once per folder; `forget` asks again.
local repos = {}
-- thread folder -> the checkout `locate` last found it for, where `base_text` reads commits
local checkouts = {}
-- commit .. ":" .. path -> the file's text in that commit, or false when git could not give it
local commit_texts = {}

---@return { root: string, toplevel: string, gitdir: string }|nil, string|nil err
local function find_repo(start_dir)
    local hit = repos[start_dir]
    if hit then
        return hit
    end
    local out, err, ran = git(
        start_dir,
        "rev-parse",
        "--path-format=absolute",
        "--git-common-dir",
        "--show-toplevel",
        "--absolute-git-dir"
    )
    if not out then
        return nil, ran and ("not in a git repository: %s"):format(err) or err
    end
    local lines = vim.split(vim.trim(out), "\n", { plain = true })
    if #lines < 3 then
        return nil, ("unexpected output from git rev-parse in %s"):format(start_dir)
    end
    local common, toplevel, gitdir = real(lines[1]), real(lines[2]), real(lines[3])
    if not (common and toplevel and gitdir) then
        return nil, ("could not resolve the git folders of %s"):format(start_dir)
    end
    local root = toplevel
    if gitdir ~= common then
        -- A linked worktree: the main checkout is the common dir's core.worktree (set for submodules), else the
        -- folder holding a ".git" common dir. A separate git dir does not record its checkout, so it names the repo.
        local worktree = vim.trim(git(start_dir, "config", "core.worktree") or "")
        if worktree ~= "" then
            root = real(vim.fs.joinpath(common, worktree)) or common
        elseif vim.fs.basename(common) == ".git" then
            root = vim.fs.dirname(common)
        else
            root = common
        end
    end
    repos[start_dir] = { root = root, toplevel = toplevel, gitdir = gitdir }
    return repos[start_dir]
end

--- The branch checked out in `gitdir`, or "@detached". It is read from the HEAD file, so a checkout is seen at once
--- and no git runs; only a HEAD kept elsewhere, as by the reftable format, is asked of git.
local function branch_of(gitdir, start_dir)
    local head = read_file(vim.fs.joinpath(gitdir, "HEAD"))
    if head and not head:match("^ref: ") then
        return "@detached"
    end
    local ref = head and head:match("^ref: refs/heads/(.-)%s*$")
    if ref and ref ~= ".invalid" then
        return ref
    end
    local branch = vim.trim(git(start_dir, "branch", "--show-current") or "")
    return branch ~= "" and branch or "@detached"
end

--- Forgets which checkout each folder is in, and the text of every commit read.
function M.forget()
    repos = {}
    checkouts = {}
    commit_texts = {}
end

--- Forgets which commits `base_text` found missing, so it asks git again, as after a fetch.
function M.forget_commits()
    for key, text in pairs(commit_texts) do
        if not text then
            commit_texts[key] = nil
        end
    end
end

---@return parley.Repo|nil, string|nil err
function M.locate(start_dir)
    local repo, err = find_repo(start_dir)
    if not repo then
        return nil, err
    end
    local branch = branch_of(repo.gitdir, start_dir)
    local info = {
        root = repo.root,
        toplevel = repo.toplevel,
        gitdir = repo.gitdir,
        branch = branch,
    }
    local repo_slug, branch_slug = M.slug(info.root), M.slug(branch)
    local dir = Config.dir
    if type(dir) == "function" then
        info.dir = vim.fs.normalize(dir({
            root = info.root,
            branch = branch,
            repo_slug = repo_slug,
            branch_slug = branch_slug,
        }))
    else
        local base = dir or vim.fs.joinpath(vim.fn.stdpath("data"), "parley")
        info.dir = vim.fs.normalize(vim.fs.joinpath(base, repo_slug, branch_slug))
    end
    checkouts[info.dir] = info.toplevel
    return info
end

--- The thread in `text`, read from the file `name` of `dir`, with its runtime state. A file must be named for the
--- thread it holds.
---@return parley.Thread|nil, string|nil err
local function parse(dir, name, text)
    local thread, err = Format.parse(text)
    if not thread then
        return nil, err or "could not parse the file"
    end
    if thread.id .. ".md" ~= name then
        return nil, ("file name %s does not match thread id %s"):format(name, thread.id)
    end
    thread.rt = { dir = dir, collapsed = thread.resolved, disk = text }
    return thread
end

---@return parley.Thread[], { file: string, err: string }[]
function M.load(dir)
    local threads, problems = {}, {}
    if vim.fn.isdirectory(dir) == 0 then
        return threads, problems
    end
    for name, kind in vim.fs.dir(dir) do
        if kind == "file" and vim.endswith(name, ".md") then
            local file = vim.fs.joinpath(dir, name)
            local text = read_file(file)
            local thread, err
            if text then
                thread, err = parse(dir, name, text)
            else
                err = "could not read the file"
            end
            if thread then
                table.insert(threads, thread)
            else
                table.insert(problems, { file = file, err = err })
            end
        end
    end
    table.sort(threads, function(a, b)
        return a.id < b.id
    end)
    return threads, problems
end

--- The thread with `id` in `dir` and its file's text. When there is no file, all three are nil; when the file
--- cannot be read as that thread, the thread is nil.
---@return parley.Thread|nil, string|nil text, string|nil err
function M.read(dir, id)
    local name = id .. ".md"
    local text, err = read_text(vim.fs.joinpath(dir, name))
    if not text then
        return nil, nil, err
    end
    local thread, parse_err = parse(dir, name, text)
    return thread, text, parse_err
end

--- A file's text as git gives it, `raw`, as an editor buffer holds it: LF line ends and a final newline.
---@param raw string
---@return string
local function as_kept(raw)
    local text = raw:gsub("\r\n", "\n")
    if text ~= "" and text:sub(-1) ~= "\n" then
        text = text .. "\n"
    end
    return text
end

--- The text `base` names, or nil when it is missing. A commit's file is read from git in the checkout `locate` last
--- found `dir` for, so there is none for a folder never located, and is given as an editor buffer holds it: LF line
--- ends and a final newline. What git gave for each commit and path, or that it gave nothing, is kept until `forget`;
--- `forget_commits` asks again for those it gave nothing. `prime` reads many at once.
---@param base parley.Base
---@return string|nil
function M.base_text(dir, base)
    if base.snapshot then
        return M.get_snapshot(dir, base.snapshot)
    end
    local toplevel = checkouts[dir]
    if not toplevel then
        return nil
    end
    local key = base.commit .. ":" .. base.path
    if commit_texts[key] == nil then
        local text = false
        -- Only a commit id in hex reaches git, so a thread file cannot pass it an option.
        if base.commit:match("^%x+$") then
            local res, err = run_git(toplevel, { "show", key }, {})
            if not res then
                Util.error_once(err)
            elseif res.code == 0 then
                text = as_kept(res.stdout or "")
            end
        end
        commit_texts[key] = text
    end
    return commit_texts[key] or nil
end

--- What `git cat-file --batch` answered in `out` for `names`, in order, by name: a file's text as `base_text` keeps
--- it, or false for a name git has no object for. A name answered with anything else is left out. Nil when the
--- answer cannot be read as one for `names`.
---@param out string
---@param names string[]
---@return table<string, string|false>|nil
local function read_batch(out, names)
    local found, at = {}, 1
    for _, name in ipairs(names) do
        local eol = out:find("\n", at, true)
        if not eol then
            return nil
        end
        local header = out:sub(at, eol - 1)
        at = eol + 1
        local kind, size = header:match("^%x+ (%a+) (%d+)$")
        if kind then
            local stop = at + tonumber(size)
            if out:sub(stop, stop) ~= "\n" then
                return nil
            end
            if kind == "blob" then
                found[name] = as_kept(out:sub(at, stop - 1))
            end
            at = stop + 1
        elseif header:sub(1, #name + 1) == name .. " " and header:sub(#name + 2):match("^%a+$") then
            if header:sub(#name + 2) == "missing" then
                found[name] = false
            end
        else
            return nil
        end
    end
    return at == #out + 1 and found or nil
end

--- Reads at once, with one git process, the commit text of each of `bases` that `base_text` would ask git for and has
--- not kept, and keeps what `base_text` would have: the file's text, or that git has none. A name git answers with
--- something other than a file, a path with a line break in it, and every name when git fails or its answer cannot
--- be read, are left for `base_text` to ask.
---@param dir string
---@param bases parley.Base[]
function M.prime(dir, bases)
    local toplevel = checkouts[dir]
    if not toplevel then
        return
    end
    local names, asked = {}, {}
    for _, base in ipairs(bases) do
        local commit, path = base.commit, base.path
        local hex = type(commit) == "string" and commit:match("^%x+$")
        if hex and type(path) == "string" and not path:find("[\r\n%z]") then
            local key = commit .. ":" .. path
            if commit_texts[key] == nil and not asked[key] then
                asked[key] = true
                table.insert(names, key)
            end
        end
    end
    if #names == 0 then
        return
    end
    local res = run_git(toplevel, { "cat-file", "--batch" }, { stdin = table.concat(names, "\n") .. "\n" })
    local found = res and res.code == 0 and type(res.stdout) == "string" and read_batch(res.stdout, names)
    for key, text in pairs(found or {}) do
        commit_texts[key] = text
    end
end

--- Lines `first..last` of the text the thread is based on, or nil when that text is missing.
---@param thread parley.Thread
---@return string[]|nil
function M.quote(dir, thread)
    local text = M.base_text(dir, thread.base)
    if not text then
        return nil
    end
    return vim.list_slice(vim.split(text, "\n", { plain = true }), thread.first, thread.last)
end

---@param quote string[]|nil
local function serialise(thread, quote)
    local copy = vim.tbl_extend("force", {}, thread)
    copy.rt = nil
    return Format.serialise(copy, quote)
end

--- Writes the thread's file over whatever is there. Neovim and the tool change thread files with `update`.
---@param quote string[]|nil
---@return string|nil text what was written, string|nil err
function M.save(dir, thread, quote)
    local text = serialise(thread, quote)
    local ok, err = write_file(vim.fs.joinpath(dir, thread.id .. ".md"), text)
    if not ok then
        return nil, err
    end
    return text
end

--- Changes the file of thread `id` in `dir` from what it holds now, for writers that may run at once (Neovim and
--- the tool). `change` is given what `read` gives, and returns the thread to write and the lines it quotes, or nil
--- and why not (nil to write nothing without a word). The file is renamed into place only while it still holds the
--- text that was read, or is still missing: when another writer got in between, all of it runs again from a new read.
--- So it does, after a short wait, when the rename is refused because another program has the file open.
---@param change fun(thread?: parley.Thread, text?: string, err?: string): parley.Thread?, string[]|string|nil
---@return string|nil text what was written, string|nil err
function M.update(dir, id, change)
    local path = vim.fs.joinpath(dir, id .. ".md")
    local wait, last_err = HELD_WAIT_MS, nil
    for try = 1, UPDATE_TRIES do
        local thread, text, read_err = M.read(dir, id)
        local new, quote = change(thread, text, read_err)
        if not new then
            return nil, quote --[[@as string|nil]]
        end
        local written = serialise(new, quote --[[@as string[]|nil]])
        local ok, err, held = write_file(path, written, function()
            local now, now_err = read_text(path)
            return not now_err and now == text
        end)
        if ok then
            return written
        elseif ok == nil and not held then
            return nil, err
        end
        last_err = held and err or nil
        if held and try < UPDATE_TRIES then
            vim.uv.sleep(wait)
            wait = wait * 2
        end
    end
    return nil, last_err or ("could not write %s: another program changed it each time"):format(path)
end

--- Deletes a thread's file. One that is gone already counts as deleted.
---@return true|nil ok, string|nil err
function M.remove(dir, id)
    local path = vim.fs.joinpath(dir, id .. ".md")
    local ok, err, name = vim.uv.fs_unlink(path)
    if not ok and name ~= "ENOENT" then
        return nil, ("could not delete %s: %s"):format(path, err)
    end
    return true
end

--- The request a thread folder's threads were last fetched from, in `<dir>/request.json`.
---@class parley.RequestFile: parley.ForgeRequest
---@field forge string the forge's name
---@field host string
---@field project string
---@field fetched string when its discussions were last fetched, as Format.now() writes it

local function request_path(dir)
    return vim.fs.joinpath(dir, "request.json")
end

--- The request file of `dir`, or nil when there is none or it cannot be read as one.
---@return parley.RequestFile|nil
function M.read_request(dir)
    local text = read_file(request_path(dir))
    local ok, request = pcall(vim.json.decode, text or "", { luanil = { object = true, array = true } })
    if not ok or type(request) ~= "table" then
        return nil
    end
    for _, key in ipairs({ "forge", "host", "project", "fetched" }) do
        if type(request[key]) ~= "string" then
            return nil
        end
    end
    if type(request.number) ~= "number" then
        return nil
    end
    return request
end

--- Writes the request file of `dir`, beside it and then renamed into place.
---@param request parley.RequestFile
---@return true|nil ok, string|nil err
function M.write_request(dir, request)
    local text = vim.json.encode(request, { escape_slash = false, sort_keys = true }) .. "\n"
    local ok, err = write_file(request_path(dir), text)
    if not ok then
        return nil, err
    end
    return true
end

local function snapshot_path(dir, sha)
    return vim.fs.joinpath(dir, "snapshots", sha .. ".txt")
end

--- Stores `text` as a snapshot. One stored already is touched instead, so the grace period of `gc_snapshots` starts
--- again for it.
---@return string|nil sha its name, string|nil err
function M.put_snapshot(dir, text)
    local sha = vim.fn.sha256(text)
    local path = snapshot_path(dir, sha)
    if vim.uv.fs_stat(path) then
        local now = os.time()
        vim.uv.fs_utime(path, now, now)
    else
        local ok, err = write_file(path, text)
        if not ok then
            return nil, err
        end
    end
    return sha
end

function M.get_snapshot(dir, sha)
    return read_file(snapshot_path(dir, sha))
end

--- Deletes the snapshot files that no thread in `threads` names. Only files named as parley names snapshots, a sha256
--- in hex, are touched, and only once they are `SNAPSHOT_GRACE_S` old: a snapshot is written before the thread file
--- that names it, possibly by another process.
function M.gc_snapshots(dir, threads)
    local folder = vim.fs.joinpath(dir, "snapshots")
    if vim.fn.isdirectory(folder) == 0 then
        return
    end
    local keep = {}
    for _, thread in ipairs(threads) do
        if thread.base and thread.base.snapshot then
            keep[thread.base.snapshot .. ".txt"] = true
        end
    end
    local now = os.time()
    for name, kind in vim.fs.dir(folder) do
        if kind == "file" and name:match("^" .. ("%x"):rep(64) .. "%.txt$") and not keep[name] then
            local path = vim.fs.joinpath(folder, name)
            local stat = vim.uv.fs_stat(path)
            if stat and now - stat.mtime.sec >= SNAPSHOT_GRACE_S then
                vim.uv.fs_unlink(path)
            end
        end
    end
end

local last = nil ---@type { time: integer, hex: integer, id: string }|nil

local function make_id(time, hex)
    return { time = time, hex = hex, id = os.date("!%Y%m%dT%H%M%SZ", time) .. "-" .. ("%04x"):format(hex) }
end

--- Each id sorts after the one before it in this Neovim: when a fresh id would not, the previous id's hex plus
--- one is used, moving on to the next second when the hex is already "ffff".
function M.new_id()
    local bytes = assert(vim.uv.random(2))
    local next_id = make_id(os.time(), bytes:byte(1) * 0x100 + bytes:byte(2))
    if last and next_id.id <= last.id then
        if last.hex < 0xffff then
            next_id = make_id(last.time, last.hex + 1)
        else
            next_id = make_id(last.time + 1, 0)
        end
    end
    last = next_id
    return next_id.id
end

return M
