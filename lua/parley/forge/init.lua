local Config = require("parley.config")
local Format = require("parley.format")
local Pane = require("parley.pane")
local Remote = require("parley.forge.remote")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Token = require("parley.forge.token")
local Util = require("parley.util")

local M = {}

---@class parley.FetchResult
---@field names table<string, true> the thread file names written or removed
---@field total integer the review threads given
---@field new integer
---@field changed integer
---@field removed integer
---@field kept integer those gone from the forge whose unsent reply kept their file
---@field hidden integer those whose commit is not in the repo
---@field errors string[]

---@class parley.FetchOpts
---@field number? integer the request to fetch, instead of the branch's
---@field quiet? boolean say nothing when there is nothing to fetch, and choose no request
---@field done? fun(result: parley.FetchResult|nil, err: string|nil) called once, when the fetch is over

-- The thread folders being fetched.
---@type table<string, true>
local fetching = {}
-- Who the user is on each host, with the forge and token that were asked.
---@type table<string, { forge: parley.Forge, token: string, name: string }>
local users = {}
-- The thread folders looked at for a first-open fetch this session, whatever the answer.
---@type table<string, true>
local tried = {}
local did_subscribe = false

---@class parley.Conn: parley.Remote
---@field token string

---@class parley.ForgeRequest a merge request or pull request
---@field number integer
---@field title string
---@field url string its web page
---@field state "open"|"merged"|"closed"
---@field refs? table the forge's own commit ids for it

--- The fields of one inline review thread, for Format.new.
---@class parley.ForgeThread
---@field id string the thread id to use when the review thread has no file yet
---@field path string
---@field side "new"|"old"
---@field first integer
---@field last integer
---@field base parley.Base
---@field resolved boolean
---@field comments parley.Comment[] authors already "You" for the user
---@field forge parley.ForgeRef

--- What a provider module returns. `threads` gives every inline review thread or nil: never a part of them. Every `cb`
--- runs on the main loop, and gives the HTTP status with an error that has one.
---@class parley.Forge
---@field name string its key in `M.forges` and in thread files
---@field title string the forge's name for messages
---@field noun string what the forge calls a request to merge a branch
---@field ref fun(number: integer): string how the forge writes a request's number
---@field serves fun(host: string): boolean whether a host is this forge's without being told
---@field env_token fun(host: string): string|nil a token for the host from the environment
---@field user fun(conn: parley.Conn, cb: fun(username: string|nil, err: string|nil, status: integer|nil))
---@field open_requests fun(conn: parley.Conn, branch: string, cb: parley.ForgeRequestsCb)
---@field request fun(conn: parley.Conn, number: integer, cb: parley.ForgeRequestCb)
---@field threads fun(conn: parley.Conn, request: parley.ForgeRequest, me: string, cb: parley.ForgeThreadsCb)

---@alias parley.ForgeRequestsCb fun(list: parley.ForgeRequest[]|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeRequestCb fun(request: parley.ForgeRequest|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeThreadsCb fun(list: parley.ForgeThread[]|nil, err: string|nil, status: integer|nil)

--- Each forge's name and the module that provides it, required when first asked for.
---@type table<string, string>
M.forges = {
    gitlab = "parley.forge.gitlab",
}

--- The forge registered as `name`, or nil.
---@param name string
---@return parley.Forge|nil
function M.get(name)
    local module = M.forges[name]
    return module and require(module) or nil
end

--- The name `forge.hosts` gives the forge of `host`, or nil.
---@param host string lower case
---@return string|nil
local function named_forge(host)
    for named, name in pairs(Config.forge.hosts) do
        if named:lower() == host then
            return name
        end
    end
end

--- The names of the forges parley knows, sorted.
---@return string[]
local function known_names()
    local names = vim.tbl_keys(M.forges)
    table.sort(names)
    return names
end

--- The forge of `host`: the one `forge.hosts` names for it, else the first, by name, that serves it.
---@param host string
---@return parley.Forge|nil
function M.of(host)
    host = host:lower()
    local name = named_forge(host)
    if name then
        return M.get(name)
    end
    for _, known in ipairs(known_names()) do
        local forge = M.get(known)
        if forge and forge.serves(host) then
            return forge
        end
    end
end

--- Why `M.of` gives no forge for `host`.
---@param host string
---@return string
local function no_forge(host)
    host = host:lower()
    local known, name = table.concat(known_names(), ", "), named_forge(host)
    if name then
        return ("forge.hosts names %s for %s, but parley knows no such forge (it knows %s)"):format(name, host, known)
    end
    local msg = "no forge parley knows (%s) serves %s by its name: if one of them does, name it in forge.hosts"
    return msg:format(known, host)
end

--- Whether `thread` is on a review thread of `request`.
---@param thread parley.Thread
---@param request parley.RequestFile
---@return boolean
local function of_request(thread, request)
    local ref = thread.forge
    return Format.is_fetched(thread)
        and ref.name == request.forge
        and ref.host == request.host
        and ref.repo == request.repo
        and ref.number == request.number
end

--- The word a fetch of `request` marks a thread with when its review thread is gone from the forge.
---@param request parley.RequestFile
---@return string
local function gone_mark(request)
    local forge = M.get(request.forge)
    return ("not on %s any more"):format(forge and forge.title or request.forge)
end

--- Whether the next fetch of `thread`'s folder would bring it back: it is on a review thread of the request last
--- fetched for the folder, and not marked as gone from the forge.
---@param thread parley.Thread
---@return boolean
function M.refetched(thread)
    local request = Store.read_request(thread.rt.dir)
    return request ~= nil and of_request(thread, request) and thread.outdated ~= gone_mark(request)
end

--- The thread as its file holds it.
---@param thread parley.Thread
---@return parley.Thread
local function as_file(thread)
    local copy = vim.tbl_extend("force", {}, thread)
    copy.rt = nil
    return copy
end

--- Why `given` is not a review thread of `request` that a thread can be made of, or nil when it is.
---@param given any
---@param request parley.RequestFile
---@return string|nil
local function not_a_review_thread(given, request)
    if type(given) ~= "table" then
        return "it is not a table"
    elseif not Format.is_id(given.id) then
        return "its id is not a thread id"
    elseif not of_request(given, request) then
        return "it is not a review thread of this request"
    end
end

--- The thread `given` makes of its file as it is, `theirs`: the file's id and reply are kept, and so are where it is
--- and how it is outdated while the forge's position is the same, unless it was marked `gone`. Nil and why not when
--- `given` holds fields a thread file cannot hold, as one that would not read back.
---@param given parley.ForgeThread
---@param theirs parley.Thread|nil
---@param gone string
---@return parley.Thread|nil, string|nil err
local function build(given, theirs, gone)
    local fields = vim.deepcopy(given)
    fields.kind = "review"
    if theirs then
        fields.id, fields.reply = theirs.id, theirs.reply
        if vim.deep_equal(theirs.forge.position, given.forge.position) then
            for _, key in ipairs(Format.POSITION) do
                fields[key] = theirs[key]
            end
            fields.outdated = theirs.outdated ~= gone and theirs.outdated or false
        end
    end
    local ok, thread, err = pcall(function()
        local made = Format.new(fields)
        local back, why = Format.parse(Format.serialise(made))
        return back and made, why
    end)
    if not ok then
        return nil, (tostring(thread):gsub("^.-:%d+: ", ""):gsub("^parley: ", ""))
    elseif not thread then
        return nil, ("it would not read back: %s"):format(err)
    end
    return thread
end

--- Why a thread file could not be changed, from what `Store.read` gave for it.
---@return string
local function unreadable(dir, id, text, err)
    if text then
        return ("could not read %s: %s"):format(vim.fs.joinpath(dir, id .. ".md"), err)
    end
    return err
end

--- Writes the thread files of `request`'s review threads in `dir` from `threads`, each the fields of one, and removes
--- those of review threads no longer given, unless an unsent reply keeps one; none when an entry of `threads` names
--- no review thread. A review thread its file cannot hold is in `errors`, and its file is left. Each file is found by
--- its review thread's id, so its id is kept, and is written when what would be written differs, quote included.
--- Files of anything else are left alone. Every file is changed through `Store.update`, and nothing of Neovim's is
--- touched.
---@param dir string
---@param request parley.RequestFile
---@param threads parley.ForgeThread[]
---@return parley.FetchResult
function M.apply(dir, request, threads)
    ---@type parley.FetchResult
    local result = { names = {}, total = #threads, new = 0, changed = 0, removed = 0, kept = 0, hidden = 0 }
    result.errors = {}
    local gone = gone_mark(request)

    local files = {} ---@type table<string, parley.Thread>
    for _, thread in ipairs((Store.load(dir))) do
        local thread_id = of_request(thread, request) and thread.forge.thread_id
        if thread_id and not files[thread_id] then
            files[thread_id] = thread
        end
    end

    -- The commit texts the files and the review threads name, read at once rather than one git process each.
    local bases = {} ---@type parley.Base[]
    for _, thread in pairs(files) do
        table.insert(bases, thread.base)
    end
    for _, fields in ipairs(threads) do
        if type(fields) == "table" and type(fields.base) == "table" then
            table.insert(bases, fields.base)
        end
    end
    Store.prime(dir, bases)

    -- The review threads given, refused ones too, so that no file of theirs is taken for gone; false when an entry
    -- names none, as then any review thread may be among those given.
    local given = {} ---@type table<string, true>|false
    for _, fields in ipairs(threads) do
        if not (type(fields) == "table" and Format.is_fetched(fields)) then
            given = false
            break
        end
        given[fields.forge.thread_id] = true
    end

    for _, fields in ipairs(threads) do
        local bad = not_a_review_thread(fields, request)
        if bad then
            table.insert(result.errors, ("a review thread was not written: %s"):format(bad))
        else
            local thread_id = fields.forge.thread_id
            local id = files[thread_id] and files[thread_id].id or fields.id
            -- What the last run of `change` made, and whether the file was new to it.
            local made, new
            local written, err = Store.update(dir, id, function(theirs, text, read_err)
                made = nil
                if not theirs and (text or read_err) then
                    return nil, unreadable(dir, id, text, read_err)
                elseif theirs and not (of_request(theirs, request) and theirs.forge.thread_id == thread_id) then
                    return nil, ("%s holds another thread"):format(vim.fs.joinpath(dir, id .. ".md"))
                end
                local thread, why = build(fields, theirs, gone)
                if not thread then
                    return nil, ("review thread %s was not written: %s"):format(thread_id, why)
                end
                made, new = thread, theirs == nil
                -- Compared as written, so a quote that can be read now, as of a commit fetched since, is written.
                local quote = Store.quote(dir, thread)
                if text == Format.serialise(thread, quote) then
                    return nil
                end
                return thread, quote
            end)
            if err then
                table.insert(result.errors, err)
            elseif made then
                if written then
                    result.names[id .. ".md"] = true
                    result[new and "new" or "changed"] = result[new and "new" or "changed"] + 1
                end
                if made.base.commit and not Store.base_text(dir, made.base) then
                    result.hidden = result.hidden + 1
                end
            end
        end
    end

    for thread_id, file in pairs(files) do
        if given and not given[thread_id] then
            local id = file.id
            -- Whether the last run of `change` found an unsent reply, or nil when the file is no longer this one's.
            local keep
            local written, err = Store.update(dir, id, function(theirs, text, read_err)
                keep = nil
                if not theirs then
                    return nil, (text or read_err) and unreadable(dir, id, text, read_err) or nil
                elseif not (of_request(theirs, request) and theirs.forge.thread_id == thread_id) then
                    return nil
                end
                keep = Format.has_reply(theirs)
                if not keep or theirs.outdated == gone then
                    return nil
                end
                local thread = as_file(theirs)
                thread.outdated = gone
                return thread, Store.quote(dir, thread)
            end)
            if err then
                table.insert(result.errors, err)
            elseif keep then
                result.kept = result.kept + 1
                if written then
                    result.names[id .. ".md"] = true
                end
            elseif keep == false then
                local removed, remove_err = Store.remove(dir, id)
                if removed then
                    result.removed = result.removed + 1
                    result.names[id .. ".md"] = true
                else
                    table.insert(result.errors, remove_err)
                end
            end
        end
    end
    return result
end

--- What a fetch says it did.
---@param forge parley.Forge
---@param number integer
---@param result parley.FetchResult
---@return string
local function summary(forge, number, result)
    local parts = {}
    if result.new > 0 then
        table.insert(parts, ("%d new"):format(result.new))
    end
    if result.changed > 0 then
        table.insert(parts, ("%d changed"):format(result.changed))
    end
    if #parts == 0 then
        parts[1] = "nothing new"
    end
    if result.removed > 0 then
        table.insert(parts, ("%d removed"):format(result.removed))
    end
    if result.kept > 0 then
        table.insert(parts, ("%d kept with your unsent reply"):format(result.kept))
    end
    if result.hidden > 0 then
        table.insert(parts, ("%d on a commit that is not in this repo (git fetch may bring it)"):format(result.hidden))
    end
    local noun = result.total == 1 and "review thread" or "review threads"
    return ("fetched %s: %d %s, %s"):format(forge.ref(number), result.total, noun, table.concat(parts, ", "))
end

--- Fetches the review threads of the request of `buf`'s branch, or of `opts.number`, from the forge of the
--- checkout's `origin`, and writes them as threads in the branch's thread folder. Without a number, the request last
--- fetched for the folder is fetched again while it is open, else the branch's open one, chosen with `vim.ui.select`
--- when there are several. Says what it did, or why it did nothing; with `opts.quiet`, says nothing when there is
--- nothing to fetch, and chooses no request. `opts.done` is called once, when the fetch is over, with the result or
--- why there is none.
---@param buf integer
---@param opts? parley.FetchOpts
function M.fetch(buf, opts)
    opts = opts or {}
    local quiet = opts.quiet
    local finished, claimed = false, nil ---@type boolean, string|nil

    --- Ends the fetch, once: notifies each of `notes`, a list of { msg, level }, and calls `done`.
    local function finish(result, err, notes)
        if finished then
            return
        end
        finished = true
        if claimed then
            fetching[claimed] = nil
        end
        for _, note in ipairs(notes or {}) do
            Util.notify(note[1], note[2])
        end
        if opts.done then
            local ok, done_err = pcall(opts.done, result, err)
            if not ok then
                Util.error(("the fetch's done callback failed: %s"):format(done_err))
            end
        end
    end

    --- Nothing to fetch: said unless quiet.
    local function refuse(msg)
        finish(nil, msg, not quiet and { { msg, vim.log.levels.WARN } } or nil)
    end

    local function fail(msg)
        finish(nil, msg, { { msg, vim.log.levels.ERROR } })
    end

    --- `fn` as a callback that runs once, and only while the fetch is not over; an error in it ends the fetch.
    local function step(fn)
        local called = false
        return function(...)
            if called or finished then
                return
            end
            called = true
            local ok, err = pcall(fn, ...)
            if not ok then
                fail(("the fetch failed: %s"):format(err))
            end
        end
    end

    step(function()
        local info = Pane.of(buf)
        if not info then
            return refuse("this buffer is not a file in a git repository")
        elseif fetching[info.dir] then
            return refuse("already fetching")
        end
        local remote, remote_err = Remote.of(info.toplevel)
        if not remote then
            return refuse(remote_err)
        end
        local host = remote.host
        local forge = M.of(host)
        if not forge then
            return refuse(no_forge(host))
        elseif not opts.number and info.branch == "@detached" then
            return refuse(("not on a branch: name the %s, :Parley fetch <number>"):format(forge.noun))
        elseif quiet and not Token.source(host, forge) then
            return refuse(("no token for %s: set forge.token"):format(host))
        end
        claimed = info.dir
        fetching[claimed] = true

        local conn ---@type parley.Conn

        --- Fails with `msg`; a call the forge refused as unauthorised forgets the token and who it was.
        local function failed(msg, status)
            if status == 401 then
                Token.forget(host)
                users[host] = nil
                msg = msg .. ": check forge.token"
            end
            fail(msg)
        end

        local function fetch_threads(me, request)
            local ref = forge.ref(request.number)
            forge.threads(
                conn,
                request,
                me,
                step(function(list, err, status)
                    if type(list) ~= "table" then
                        return failed(("could not fetch %s: %s"):format(ref, err or "no answer"), status)
                    end
                    -- A reply typed but not saved yet is in its file before the files change.
                    require("parley.view.thread_buf").push_all()
                    Threads.flush()
                    Store.forget_commits()
                    ---@type parley.RequestFile
                    local file = {
                        forge = forge.name,
                        host = host,
                        repo = remote.repo,
                        number = request.number,
                        title = request.title,
                        url = request.url,
                        state = request.state,
                        refs = request.refs,
                        fetched = Format.now(),
                    }
                    local result = M.apply(info.dir, file, list)
                    local ok, write_err = Store.write_request(info.dir, file)
                    if not ok then
                        table.insert(result.errors, write_err)
                    end
                    Threads.sync_dir(info.dir, result.names)
                    Threads.place_unplaced(info.dir)
                    local notes = { { summary(forge, request.number, result), vim.log.levels.INFO } }
                    if #result.errors > 0 then
                        local what = #result.errors == 1 and "a problem" or #result.errors .. " problems"
                        local msg = ("fetching %s met %s:\n%s"):format(ref, what, table.concat(result.errors, "\n"))
                        table.insert(notes, { msg, vim.log.levels.WARN })
                    end
                    finish(result, nil, notes)
                end)
            )
        end

        --- Gives `cb` request `number` as the forge has it now, or calls `missing`, when given, if the forge has no
        --- such request.
        local function fetch_request(number, cb, missing)
            forge.request(
                conn,
                number,
                step(function(request, err, status)
                    if type(request) ~= "table" and status == 404 and missing then
                        return missing()
                    elseif type(request) ~= "table" then
                        return failed(("could not fetch %s: %s"):format(forge.ref(number), err or "no answer"), status)
                    end
                    cb(request)
                end)
            )
        end

        --- Gives `cb` the branch's open request, the one chosen when there are several, or `fallback` when there is
        --- none.
        local function open_request(cb, fallback)
            local branch = info.branch
            forge.open_requests(
                conn,
                branch,
                step(function(list, err, status)
                    if type(list) ~= "table" then
                        local msg = ("could not list the open %ss for branch %s"):format(forge.noun, branch)
                        return failed(("%s: %s"):format(msg, err or "no answer"), status)
                    elseif #list == 0 then
                        if fallback then
                            return cb(fallback)
                        end
                        local where = ("in %s on %s"):format(remote.repo, host)
                        return refuse(("no open %s for branch %s %s"):format(forge.noun, branch, where))
                    elseif #list == 1 then
                        return fetch_request(list[1].number, cb)
                    elseif quiet then
                        local msg = ("%d open %ss for branch %s: run :Parley fetch to choose"):format(
                            #list,
                            forge.noun,
                            branch
                        )
                        return finish(nil, msg, { { msg, vim.log.levels.INFO } })
                    end
                    local items = vim.tbl_map(function(request)
                        return ("%s %s"):format(forge.ref(request.number), request.title or "")
                    end, list)
                    local prompt = ("Fetch which %s?"):format(forge.noun)
                    vim.ui.select(
                        items,
                        { prompt = prompt },
                        step(function(_, index)
                            if not index then
                                return finish(nil, "nothing chosen")
                            end
                            fetch_request(list[index].number, cb)
                        end)
                    )
                end)
            )
        end

        --- Gives `cb` the request to fetch: the one asked for, the one last fetched while it is open, or the
        --- branch's open one, else the one last fetched if the forge still has it.
        local function choose(cb)
            if opts.number then
                return fetch_request(opts.number, cb)
            end
            local stored = Store.read_request(info.dir)
            if stored and stored.forge == forge.name and stored.host == host and stored.repo == remote.repo then
                return fetch_request(stored.number, function(request)
                    if request.state == "open" then
                        return cb(request)
                    end
                    open_request(cb, request)
                end, function()
                    open_request(cb)
                end)
            end
            open_request(cb)
        end

        --- Gives `cb` the user's name on the host, asked once for each forge and token.
        local function who(cb)
            local known = users[host]
            if known and known.forge == forge and known.token == conn.token then
                return cb(known.name)
            end
            forge.user(
                conn,
                step(function(name, err, status)
                    if type(name) ~= "string" then
                        local msg = ("could not ask %s at %s who you are"):format(forge.title, host)
                        return failed(("%s: %s"):format(msg, err or "no answer"), status)
                    end
                    users[host] = { forge = forge, token = conn.token, name = name }
                    cb(name)
                end)
            )
        end

        Token.get(
            host,
            forge,
            step(function(token, token_err)
                if not token then
                    return fail(token_err)
                end
                conn = { host = host, repo = remote.repo, token = token }
                who(function(me)
                    choose(function(request)
                        fetch_threads(me, request)
                    end)
                end)
            end)
        )
    end)()
end

--- Starts a quiet fetch for file buffer `buf` when `forge.auto_fetch` is set, its thread folder was not tried this
--- session, and its checkout's `origin` is on a host that a forge serves and that has a token source. The folder
--- counts as tried the first time it is looked at here, whatever the answer, so git is asked once per folder and a
--- failed fetch is said once.
---@param buf integer
local function fetch_on_open(buf)
    if not Config.forge.auto_fetch or not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
        return
    end
    local info = Pane.of(buf)
    if not info or tried[info.dir] then
        return
    end
    tried[info.dir] = true
    local remote = Remote.of(info.toplevel)
    local forge = remote and M.of(remote.host)
    if not (forge and Token.source(remote.host, forge)) then
        return
    end
    vim.schedule(function()
        M.fetch(buf, { quiet = true })
    end)
end

--- Fetches a branch's request when the first of its files is opened in a session. Safe to call again.
function M.setup()
    if did_subscribe then
        return
    end
    did_subscribe = true
    Threads.on_change(function(event, _, buf)
        if event == "placed" and buf then
            fetch_on_open(buf)
        end
    end)
end

return M
