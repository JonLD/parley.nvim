local Carry = require("parley.carry")
local Config = require("parley.config")
local Format = require("parley.format")
local Store = require("parley.store")
local Util = require("parley.util")

local M = {}

--- The tool interface this code provides, { major, minor }, which the skill's parley.lua checks before running a
--- command. A new command or flag raises the minor; removing or changing one raises the major and resets the minor.
--- Change `NEEDS` in claude/skills/parley/parley.lua to match.
M.INTERFACE = { 2, 3 }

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
---@field lines string[]|nil the code lines `first..last`, nil when neither the file nor the base's text is there, or
--- the thread's commit is missing
---@field flags table<string, true> Carry's words for how it is outdated, and "file missing"

-- Every command, in the order the tool names them.
local NAMES = { "list", "show", "reply", "new", "draft", "stop" }
-- The flags a thread can have, in the order they are printed.
local FLAG_ORDER = {
    "waiting",
    "draft",
    -- The tool cannot see whether the post is running in a Neovim, so it names both.
    "posting or may have been posted",
    "editing",
    "pending",
    "ready to resolve",
    "resolved",
    Carry.REMOVED,
    Carry.UNSURE,
    Carry.CHANGED,
    Carry.NO_COMMIT,
    "file missing",
}
local SUMMARY_CHARS = 60
local is_windows = vim.fn.has("win32") == 1

--- Paths as compared: Windows file names ignore case.
local function fold(s)
    return is_windows and s:lower() or s
end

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

--- Where `thread` is in its file now, for a new-side thread whose file is there; otherwise where it is in its base's
--- text.
---@param repo parley.Repo
---@param thread parley.Thread
---@return parley.CliPlace
local function place(repo, thread)
    local where = { flags = {} }
    if type(thread.outdated) == "string" then
        where.flags[thread.outdated] = true
    end
    local base_text = Store.base_text(repo.dir, thread.base)
    local text, lines
    if thread.side == "new" then
        text, lines = read_code(vim.fs.joinpath(repo.toplevel, thread.path))
        if not text then
            where.flags["file missing"] = true
        end
    end
    local placed = Carry.place(thread.base, base_text, text or base_text or "", thread.first, thread.last)
    where.first, where.last = placed.first, placed.last
    local outdated = Carry.outdated(thread.kind, placed, thread.outdated)
    if outdated then
        where.flags[outdated] = true
    end
    lines = lines or (base_text and vim.split(base_text, "\n", { plain = true }))
    where.lines = placed.shown and lines and vim.list_slice(lines, where.first, where.last) or nil
    return where
end

---@param thread parley.Thread
local function is_waiting(thread)
    local last = thread.comments[#thread.comments]
    return thread.kind == "ai" and not thread.resolved and last ~= nil and last.author == Format.OWN_AUTHORS.you
end

---@param thread parley.Thread
---@param where parley.CliPlace
---@return string
local function flags_of(thread, where)
    local set = vim.tbl_extend("force", {}, where.flags)
    set.waiting = is_waiting(thread) or nil
    set.draft = Format.has_reply(thread) or nil
    set["posting or may have been posted"] = thread.posting and true or nil
    set.editing = thread.editing ~= nil or nil
    set.pending = Format.has_pending(thread) or nil
    set["ready to resolve"] = Format.ready_to_resolve(thread) or nil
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

local flat = Util.flat

--- A comment's author as printed: a reviewer's name is theirs to choose, so it is kept to one line.
---@param comment parley.Comment
local function author_of(comment)
    return flat(comment.author)
end

---@param thread parley.Thread
local function summary_of(thread)
    local first_comment = thread.comments[1]
    if not thread.title and first_comment and not Format.is_own(first_comment.author) then
        local words = vim.fn.strcharpart(flat(first_comment.lines[1] or ""), 0, SUMMARY_CHARS)
        return ('%s: "%s"'):format(author_of(first_comment), words)
    end
    local text = thread.title or (first_comment and first_comment.lines[1]) or (thread.reply and thread.reply[1]) or ""
    return vim.fn.strcharpart(flat(text), 0, SUMMARY_CHARS)
end

local function file_of(repo, id)
    return vim.fs.joinpath(repo.dir, id .. ".md")
end

--- Why `id` is not a thread id, or nil when it is.
---@param id string
---@return string|nil
local function not_an_id(id)
    if not Format.is_id(id) then
        return "not a thread id: " .. id
    end
end

--- The one thread id command `name` takes in `args`.
---@return string|nil id, string|nil err
local function id_in(name, args)
    local id = args[1]
    if not id or #args > 1 then
        return nil, name .. " takes one thread id"
    end
    local bad = not_an_id(id)
    if bad then
        return nil, bad
    end
    return id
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

--- Thread `id` as `show` prints it: where it is, its code lines, its comments (a reviewer's quoted) and its unsent
--- reply.
---@param repo parley.Repo
---@param id string
---@return string[]|nil lines, string|nil err
local function shown(repo, id)
    local file = file_of(repo, id)
    local thread, _, read_err = Store.read(repo.dir, id)
    if read_err then
        return nil, ("%s: %s"):format(file, read_err)
    elseif not thread then
        return nil, ("no thread %s in %s"):format(id, repo.dir)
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
        if Format.is_own(comment.author) then
            local author = comment.pending == true and comment.author .. " (pending)" or comment.author
            vim.list_extend(out, { "", ("%s (%s):"):format(author, flat(comment.time)) })
            vim.list_extend(out, comment.lines)
        else
            -- A reviewer's text is quoted, so no line of it can pass as the tool's output or the user's words.
            local head = ("%s (%s), a reviewer's words, quoted:"):format(author_of(comment), flat(comment.time))
            vim.list_extend(out, { "", head })
            for _, line in ipairs(comment.lines) do
                table.insert(out, "> " .. line)
            end
        end
    end
    if Format.has_reply(thread) then
        vim.list_extend(out, { "", "unsent (draft):" })
        vim.list_extend(out, thread.reply)
    end
    return out
end

--- Prints each thread named, in the order given, a line of dashes between them. An id with no readable thread is
--- reported and the others still printed.
function M.commands.show(run, args)
    if #args == 0 then
        return fail(run.io, "show takes one or more thread ids")
    end
    for _, id in ipairs(args) do
        local bad = not_an_id(id)
        if bad then
            return fail(run.io, bad)
        end
    end
    local repo, err = repo_of(run)
    if not repo then
        return fail(run.io, err)
    end
    local out, code = {}, 0
    for _, id in ipairs(args) do
        local lines, why = shown(repo, id)
        if lines then
            if #out > 0 then
                vim.list_extend(out, { "", ("-"):rep(40), "" })
            end
            vim.list_extend(out, lines)
        else
            code = fail(run.io, why)
        end
    end
    print_lines(run.io, out)
    return code
end

--- Standard input as lines: CRLF made LF and one trailing newline dropped. Nil when it holds no text.
---@param run parley.CliRun
---@return string[]|nil
local function text_in(run)
    local text = (run.io.stdin() or ""):gsub("\r\n", "\n"):gsub("\n$", "")
    if not text:find("%S") then
        return nil
    end
    return vim.split(text, "\n", { plain = true })
end

--- Reads thread `args[1]` from its file as it is now, gives it to `change`, and saves it, through `Store.update`, so
--- a save Neovim makes meanwhile is read and changed again rather than lost. `change` returns an error message to
--- leave the file alone.
---@param run parley.CliRun
---@param name string the command, for its usage message
---@param change fun(thread: parley.Thread, lines: string[]): string|nil
---@return integer
local function change_thread(run, name, args, change)
    local id, bad = id_in(name, args)
    if not id then
        return fail(run.io, bad)
    end
    local lines = text_in(run)
    if not lines then
        return fail(run.io, "no text on standard input")
    end
    local repo, err = repo_of(run)
    if not repo then
        return fail(run.io, err)
    end
    local saved, save_err = Store.update(repo.dir, id, function(thread, _, read_err)
        if read_err then
            return nil, ("%s: %s"):format(file_of(repo, id), read_err)
        elseif not thread then
            return nil, ("no thread %s in %s"):format(id, repo.dir)
        end
        local refused = change(thread, lines)
        if refused then
            return nil, refused
        end
        return thread, Store.quote(repo.dir, thread)
    end)
    if not saved then
        return fail(run.io, save_err)
    end
    return 0
end

--- Adds Claude's comment, the text on standard input, to an AI thread. With `--ready-to-resolve` the comment marks the
--- thread ready to resolve.
function M.commands.reply(run, args)
    local ids, ready = {}, false
    for _, a in ipairs(args) do
        if a == "--ready-to-resolve" then
            ready = true
        elseif vim.startswith(a, "--") then
            return fail(run.io, "reply does not take " .. a)
        else
            table.insert(ids, a)
        end
    end
    return change_thread(run, "reply", ids, function(thread, lines)
        if thread.kind ~= "ai" then
            return ("%s is a review thread; use draft to change its unsent text"):format(thread.id)
        end
        local comment = Format.comment("Claude", lines)
        comment.ready_to_resolve = ready or nil
        table.insert(thread.comments, comment)
    end)
end

--- Replaces the unsent text of a review thread, a draft or a fetched one, with the text on standard input, and marks it
--- changed by Claude. A thread being posted, or that may have been, is refused.
function M.commands.draft(run, args)
    return change_thread(run, "draft", args, function(thread, lines)
        if thread.kind ~= "review" then
            return ("%s is an AI thread; use reply"):format(thread.id)
        end
        if thread.posting then
            return ("%s is being posted or may have been posted; it cannot be changed"):format(thread.id)
        end
        thread.reply = lines
        thread.changed_by_claude = true
    end)
end

local NEW_USAGE = "new takes <path> <first> [<last>], with [--title <t>] [--severity <s>] or with --review"
local NEW_FLAGS = { ["--title"] = "title", ["--severity"] = "severity" }

--- Starts a thread on lines of a file in the checkout and prints its id: an AI thread with Claude's comment from
--- standard input, or with `--review` a review draft whose unsent text that is, marked changed by Claude and stamped
--- with the forge serving the checkout when parley knows one.
function M.commands.new(run, args)
    local given, opts = {}, {}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "--review" then
            opts.review = true
            i = i + 1
        elseif NEW_FLAGS[a] then
            if not args[i + 1] then
                return fail(run.io, a .. " needs a value")
            end
            opts[NEW_FLAGS[a]] = args[i + 1]
            opts.flag = opts.flag or a
            i = i + 2
        elseif vim.startswith(a, "--") then
            return fail(run.io, "new does not take " .. a)
        else
            table.insert(given, a)
            i = i + 1
        end
    end
    if opts.review and opts.flag then
        local why = "new --review does not take %s: reviewers see only the comment, so say it there"
        return fail(run.io, why:format(opts.flag))
    end
    local path, first_arg, last_arg = given[1], given[2], given[3] or given[2]
    local numbers = first_arg and first_arg:match("^%d+$") and last_arg:match("^%d+$")
    local first, last = tonumber(first_arg), tonumber(last_arg)
    if #given < 2 or #given > 3 or not numbers or first > last then
        return fail(run.io, NEW_USAGE)
    end
    local lines = text_in(run)
    if not lines then
        return fail(run.io, "no text on standard input")
    end
    local repo, err = repo_of(run)
    if not repo then
        return fail(run.io, err)
    end

    local file = vim.uv.fs_realpath(vim.fn.fnamemodify(path, ":p"))
    local text, code
    if file then
        file = vim.fs.normalize(file)
        text, code = read_code(file)
    end
    if not text then
        return fail(run.io, "no file " .. path)
    end
    local prefix = repo.toplevel:gsub("/$", "") .. "/"
    if fold(file:sub(1, #prefix)) ~= fold(prefix) then
        return fail(run.io, ("%s is not in the checkout %s"):format(path, repo.toplevel))
    end
    if first < 1 or last > #code then
        return fail(run.io, ("lines %d-%d are not in %s, which has %d"):format(first, last, path, #code))
    end
    if opts.review then
        local remote, remote_err = require("parley.forge.remote").of(repo.toplevel)
        if not remote then
            return fail(run.io, remote_err)
        end
    end

    local snapshot, snapshot_err = Store.put_snapshot(repo.dir, text)
    if not snapshot then
        return fail(run.io, snapshot_err)
    end
    local fields = {
        id = Store.new_id(),
        kind = "ai",
        path = file:sub(#prefix + 1),
        side = "new",
        first = first,
        last = last,
        base = { snapshot = snapshot },
        title = opts.title,
        severity = opts.severity,
        comments = { Format.comment("Claude", lines) },
    }
    if opts.review then
        fields.kind, fields.comments, fields.reply, fields.changed_by_claude = "review", {}, lines, true
        -- The tool reads no forge.hosts, so a forge named only there is not found, and the draft is left for posting to
        -- stamp. A host forge.hosts gives to a forge other than the one serving it by name would be stamped wrongly.
        fields.forge = require("parley.forge").stamp(repo.toplevel)
    end
    local thread = Format.new(fields)
    thread.rt = { dir = repo.dir, collapsed = false }
    local saved, save_err = Store.update(repo.dir, thread.id, function(_, there, read_err)
        if there or read_err then
            return nil, ("%s is there already"):format(file_of(repo, thread.id))
        end
        return thread, vim.list_slice(code, first, last)
    end)
    if not saved then
        return fail(run.io, save_err)
    end
    run.io.out(thread.id .. "\n")
    return 0
end

-- Run in the Neovim that `$NVIM` names. Threads can be with Claude only once parley.agent has run there.
local STOPPED = "if package.loaded['parley.agent'] then require('parley.agent').stopped() end"

--- Tells the Neovim that `$NVIM` names, the one Claude runs in, that Claude's turn ended. Outside Neovim, or when that
--- Neovim cannot be reached, there is nothing to do: it prints nothing and succeeds whatever happens.
function M.commands.stop()
    local addr = vim.env.NVIM
    if not addr or addr == "" then
        return 0
    end
    local ok, chan = pcall(vim.fn.sockconnect, "pipe", addr, { rpc = true })
    if ok and chan > 0 then
        pcall(vim.rpcrequest, chan, "nvim_exec_lua", STOPPED, {})
        pcall(vim.fn.chanclose, chan)
    end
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
