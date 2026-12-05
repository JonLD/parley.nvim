local Apply = require("parley.forge.apply")
local Config = require("parley.config")
local Format = require("parley.format")
local Pane = require("parley.pane")
local Remote = require("parley.forge.remote")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Token = require("parley.forge.token")
local Util = require("parley.util")

local M = {}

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

---@class parley.ForgeRequest a request on a forge to merge a branch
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
---@field comments parley.ForgeComment[]
---@field forge parley.ForgeRef

--- One comment of an inline review thread.
---@class parley.ForgeComment
---@field author string "You" for the user, else the reviewer's name
---@field lines string[]
---@field time? string as the forge wrote it; `apply` reads it as UTC, keeps one it cannot read as it is, and takes
--- now for a missing one
---@field forge_id? integer|string the forge's id for the comment

--- What a provider module returns. `threads` gives every inline review thread or nil: never a part of them. Every `cb`
--- runs on the main loop, and gives the HTTP status with an error that has one.
---@class parley.Forge
---@field name string its key in `M.forges` and in thread files, set by `M.register`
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

--- The forges registered so far, by name.
---@type table<string, parley.Forge>
M.forges = {}

-- The forges parley provides, each registered from its module `parley.forge.<name>` when first asked for.
local builtin = { "gitlab" }

--- Registers `provider` as the forge `name`, in place of any registered as `name` before, and returns it.
---@param name string
---@param provider parley.Forge
---@return parley.Forge
function M.register(name, provider)
    provider.name = name
    M.forges[name] = provider
    return provider
end

--- The forge registered as `name`, registering the built-in one of that name when first asked for; nil when there is
--- none.
---@param name string
---@return parley.Forge|nil
function M.get(name)
    if not M.forges[name] and vim.list_contains(builtin, name) then
        M.register(name, require("parley.forge." .. name))
    end
    return M.forges[name]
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

--- The names of the forges parley knows, built in or registered, sorted.
---@return string[]
local function known_names()
    local known = {} ---@type table<string, true>
    for _, name in ipairs(builtin) do
        known[name] = true
    end
    for name in pairs(M.forges) do
        known[name] = true
    end
    local names = vim.tbl_keys(known)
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
function M.unknown(host)
    host = host:lower()
    local known, name = table.concat(known_names(), ", "), named_forge(host)
    if name then
        return ("forge.hosts names %s for %s, but parley knows no such forge (it knows %s)"):format(name, host, known)
    end
    local msg = "no forge parley knows (%s) serves %s by its name: if one of them does, name it in forge.hosts"
    return msg:format(known, host)
end

--- Writes the thread files of `request`'s review threads in `dir` from `threads`, and removes those gone from the
--- forge, as `Apply.apply` does.
---@param dir string
---@param request parley.RequestFile
---@param threads parley.ForgeThread[]
---@return parley.FetchResult
function M.apply(dir, request, threads)
    return Apply.apply(dir, request, threads)
end

--- Whether the next fetch of `thread`'s folder would bring it back, as `Apply.refetched` tells.
---@param thread parley.Thread
---@return boolean
function M.refetched(thread)
    return Apply.refetched(thread)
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
            return refuse(M.unknown(host))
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
                    local result = Apply.apply(info.dir, file, list)
                    local ok, write_err = Store.write_request(info.dir, file)
                    if not ok then
                        table.insert(result.errors, write_err)
                    end
                    Threads.sync_dir(info.dir, result.names)
                    Threads.place_unplaced(info.dir)
                    local notes = { { Apply.summary(forge, request.number, result), vim.log.levels.INFO } }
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
