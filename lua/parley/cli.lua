local Carry = require("parley.carry")
local Config = require("parley.config")
local Store = require("parley.store")

local M = {}

--- Where the tool reads and writes.
---@class parley.CliIO
---@field stdin fun(): string
---@field out fun(s: string)
---@field err fun(s: string)

--- One run of the tool.
---@class parley.CliRun
---@field io parley.CliIO
---@field dir? string the base folder given by --dir

--- Where a thread is in the code as it is now.
---@class parley.CliPlace
---@field first integer
---@field last integer
---@field lines string[]|nil the code lines `first..last`, nil when neither the file nor the snapshot is there
---@field flags table<string, true> "lines removed", "position unsure", "file missing"

-- Every command, in the order the tool names them.
local NAMES = { "list", "show", "reply", "new", "draft", "stop" }
-- The flags a thread can have, in the order they are printed.
local FLAG_ORDER = { "waiting", "draft", "resolved", "lines removed", "position unsure", "file missing" }
local SUMMARY_CHARS = 60

---@param io parley.CliIO
---@return integer
local function fail(io, msg)
    io.err("parley: " .. msg .. "\n")
    return 1
end

---@param io parley.CliIO
---@param lines string[]
local function print_lines(io, lines)
    if #lines > 0 then
        io.out(table.concat(lines, "\n") .. "\n")
    end
end

--- The thread folder of the checkout the tool runs in.
---@param run parley.CliRun
---@return parley.Repo|nil, string|nil err
local function repo_of(run)
    local base = run.dir or vim.env.PARLEY_DIR
    if base == "" then
        base = nil
    end
    Config.setup({ dir = base and vim.fs.normalize(vim.fn.fnamemodify(base, ":p")) })
    return Store.locate(vim.fn.getcwd())
end

--- The text of the code file at `path` as an editor buffer holds it, and its lines; nil when there is no such file.
---@return string|nil text, string[]|nil lines
local function read_code(path)
    local stat = vim.uv.fs_stat(path)
    if not stat or stat.type ~= "file" then
        return nil
    end
    local buf = vim.fn.bufadd(path)
    vim.bo[buf].swapfile = false
    -- A modeline cannot change the lines read, so the text still matches the editor's; it is not the tool's to run.
    vim.bo[buf].modeline = false
    vim.fn.bufload(buf)
    local text = Carry.text_of(buf)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.api.nvim_buf_delete(buf, { force = true })
    return text, lines
end

---@param repo parley.Repo
---@param thread parley.Thread
---@return parley.CliPlace
local function place(repo, thread)
    local where = { first = thread.first, last = thread.last, flags = {} }
    local snapshot = Store.get_snapshot(repo.dir, thread.base.snapshot)
    if type(thread.outdated) == "string" then
        where.flags[thread.outdated] = true
    end
    if not snapshot then
        where.flags["position unsure"] = true
    end

    local text, lines
    if thread.side == "new" then
        text, lines = read_code(vim.fs.joinpath(repo.toplevel, thread.path))
        if not text then
            where.flags["file missing"] = true
        end
    end
    if text and snapshot then
        local carried = Carry.carry(snapshot, text, thread.first, thread.last)
        where.first, where.last = carried.first, carried.last
        if carried.outdated then
            where.flags["lines removed"] = true
        end
    end
    lines = lines or (snapshot and vim.split(snapshot, "\n", { plain = true }))
    where.lines = lines and vim.list_slice(lines, where.first, where.last)
    return where
end

---@param thread parley.Thread
local function is_waiting(thread)
    local last = thread.comments[#thread.comments]
    return thread.kind == "ai" and not thread.resolved and last ~= nil and last.author == "You"
end

---@param thread parley.Thread
local function has_draft(thread)
    return thread.reply ~= nil and table.concat(thread.reply, "\n"):find("%S") ~= nil
end

---@param thread parley.Thread
---@param where parley.CliPlace
---@return string
local function flags_of(thread, where)
    local set = vim.tbl_extend("force", {}, where.flags)
    set.waiting = is_waiting(thread) or nil
    set.draft = has_draft(thread) or nil
    set.resolved = thread.resolved or nil
    local list = {}
    for _, flag in ipairs(FLAG_ORDER) do
        if set[flag] then
            table.insert(list, flag)
            set[flag] = nil
        end
    end
    local others = vim.tbl_keys(set)
    table.sort(others)
    vim.list_extend(list, others)
    return #list > 0 and table.concat(list, ", ") or "-"
end

---@param thread parley.Thread
local function summary_of(thread)
    local first_comment = thread.comments[1]
    local text = thread.title or (first_comment and first_comment.lines[1]) or (thread.reply and thread.reply[1]) or ""
    return vim.fn.strcharpart(text, 0, SUMMARY_CHARS)
end

local function file_of(repo, id)
    return vim.fs.joinpath(repo.dir, id .. ".md")
end

---@type table<string, fun(run: parley.CliRun, args: string[]): integer>
M.commands = {}

--- Prints the unresolved threads; `--all` every thread, `--waiting` the AI threads whose last comment is `You`'s.
function M.commands.list(run, args)
    local keep = function(thread)
        return not thread.resolved
    end
    for _, a in ipairs(args) do
        if a == "--all" then
            keep = function()
                return true
            end
        elseif a == "--waiting" then
            keep = is_waiting
        else
            return fail(run.io, ("list takes --all or --waiting, not %s"):format(a))
        end
    end
    local repo, err = repo_of(run)
    if not repo then
        return fail(run.io, err)
    end
    local threads, problems = Store.load(repo.dir)
    for _, problem in ipairs(problems) do
        run.io.err(("parley: %s: %s\n"):format(problem.file, problem.err))
    end
    local out = {}
    for _, thread in ipairs(threads) do
        if keep(thread) then
            local where = place(repo, thread)
            local range = where.first == where.last and tostring(where.first)
                or ("%d-%d"):format(where.first, where.last)
            local head = ("%s %s %s:%s  %s"):format(thread.id, thread.kind, thread.path, range, flags_of(thread, where))
            local summary = summary_of(thread)
            table.insert(out, summary ~= "" and (head .. "  " .. summary) or head)
            table.insert(out, "  file: " .. file_of(repo, thread.id))
        end
    end
    print_lines(run.io, out)
    return 0
end

--- Prints one thread: where it is, its code lines, its comments and its unsent reply.
function M.commands.show(run, args)
    local id = args[1]
    if not id or #args > 1 then
        return fail(run.io, "show takes one thread id")
    end
    if not id:match("^[%w%-]+$") then
        return fail(run.io, "not a thread id: " .. id)
    end
    local repo, err = repo_of(run)
    if not repo then
        return fail(run.io, err)
    end
    local file = file_of(repo, id)
    local thread, _, read_err = Store.read(repo.dir, id)
    if read_err then
        return fail(run.io, ("%s: %s"):format(file, read_err))
    elseif not thread then
        return fail(run.io, ("no thread %s in %s"):format(id, repo.dir))
    end

    local where = place(repo, thread)
    local out = {
        ("thread %s (%s) %s lines %d-%d  %s"):format(
            id,
            thread.kind,
            thread.path,
            where.first,
            where.last,
            flags_of(thread, where)
        ),
    }
    if thread.title then
        table.insert(out, "title: " .. thread.title)
    end
    if thread.severity then
        table.insert(out, "severity: " .. thread.severity)
    end
    vim.list_extend(out, { "file: " .. file, "" })
    if where.lines then
        for i, line in ipairs(where.lines) do
            table.insert(out, ("%5d | %s"):format(where.first + i - 1, line))
        end
    else
        table.insert(out, "(the code lines are not available)")
    end
    for _, comment in ipairs(thread.comments) do
        vim.list_extend(out, { "", ("%s (%s):"):format(comment.author, comment.time) })
        vim.list_extend(out, comment.lines)
    end
    if has_draft(thread) then
        vim.list_extend(out, { "", "unsent (draft):" })
        vim.list_extend(out, thread.reply)
    end
    print_lines(run.io, out)
    return 0
end

local function not_available(name)
    return function(run)
        return fail(run.io, name .. " is not available in this version")
    end
end
M.commands.reply = not_available("reply")
M.commands.new = not_available("new")
M.commands.draft = not_available("draft")

--- Claude's turn ending only matters to a running Neovim, so outside one there is nothing to do.
function M.commands.stop()
    return 0
end

--- Runs the command `args` names. `--dir <base folder>` may come anywhere.
---@param args string[]
---@param io parley.CliIO
---@return integer exit code: 0 done, 1 refused or failed
function M.main(args, io)
    local run = { io = io } ---@type parley.CliRun
    local rest = {}
    local i = 1
    while i <= #args do
        if args[i] == "--dir" then
            if not args[i + 1] then
                return fail(io, "--dir needs a folder")
            end
            run.dir = args[i + 1]
            i = i + 2
        else
            table.insert(rest, args[i])
            i = i + 1
        end
    end
    local name = table.remove(rest, 1)
    local command = name and M.commands[name]
    if not command then
        return fail(io, ("unknown command %s, use one of: %s"):format(name or "(none)", table.concat(NAMES, ", ")))
    end
    return command(run, rest)
end

return M
