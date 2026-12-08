local Apply = require("parley.forge.apply")
local Config = require("parley.config")
local Remote = require("parley.forge.remote")

local M = {}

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
--- now for one that is not a string, a missing one included
---@field forge_id? integer|string the forge's id for the comment

--- What a provider module returns. `threads` gives every inline review thread or nil: never a part of them. Every `cb`
--- runs on the main loop, and gives the HTTP status with an error that has one.
---@class parley.Forge
---@field name string its key in `M.forges` and in thread files, set by `M.register`
---@field title string the forge's name for messages
---@field noun string what the forge calls a request to merge a branch
---@field label string two letters before a review thread's header
---@field words { thread: string, draft: string } a review thread's header words: on the forge, and not posted yet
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

--- The forge ref a new review draft in the checkout at `toplevel` is stamped with: the forge serving its `origin`
--- remote's host, the host and the repo. Nil and why when the remote cannot be read or no forge serves it.
---@param toplevel string
---@return parley.ForgeRef|nil, string|nil err
function M.stamp(toplevel)
    local remote, err = Remote.of(toplevel)
    if not remote then
        return nil, err
    end
    local forge = M.of(remote.host)
    if not forge then
        return nil, M.unknown(remote.host)
    end
    return { name = forge.name, host = remote.host, repo = remote.repo }
end

---@class parley.ForgeDisplay
---@field label string
---@field thread string
---@field draft string

--- How a review thread's header names it: the label and words of the forge it names, or neutral ones when it names
--- no forge parley knows.
---@param thread { forge?: parley.ForgeRef }
---@return parley.ForgeDisplay
function M.display(thread)
    local forge = type(thread.forge) == "table" and type(thread.forge.name) == "string" and M.get(thread.forge.name)
    if not forge then
        return { label = "RV", thread = "review thread", draft = "review draft, not posted" }
    end
    return { label = forge.label, thread = forge.words.thread, draft = forge.words.draft }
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

--- Fetches the review threads of the request of `buf`'s branch, or of `opts.number`, into the branch's thread
--- folder, as `parley.forge.fetch`'s `buffer` does. Required when called, as that module requires this one.
---@param buf integer
---@param opts? parley.FetchOpts
function M.fetch(buf, opts)
    require("parley.forge.fetch").buffer(buf, opts)
end

--- Fetches a branch's request when the first of its files is opened in a session, as `parley.forge.fetch`'s `setup`
--- does. Safe to call again.
function M.setup()
    require("parley.forge.fetch").setup()
end

return M
