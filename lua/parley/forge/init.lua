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

--- The fields of one inline review thread, for Format.new. A pending new review thread, every comment of it pending,
--- has the forge's id for it in `forge.thread_id` where the forge gives one. Where it gives none, the provider makes a
--- stand-in that never equals a review thread's id, and sets `forge.pending`, as the stand-in changes when the thread
--- is published.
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
---@field author string "You" for the user, else the reviewer's name, never "You" or "Claude": a reviewer named so is
--- written another way (as by username), since `apply` settles a post by its "You" comment and the tool prints those
--- two authors' comments as they are
---@field lines string[]
---@field time? string as the forge wrote it; `apply` reads it as UTC, keeps one it cannot read as it is, and for one
--- that is not a string, a missing one included, takes the time the thread file holds for the comment's forge id, else
--- now
---@field forge_id? integer|string the forge's id for the comment
---@field pending? true the user's own comment in their pending review, which only the user sees

--- One of the user's pending comments on a request: in a review thread, on a range of lines, or with neither, a
--- general comment. A comment in a pending new review thread has the thread's id as `threads` gives it.
---@class parley.ForgePending
---@field comment_id integer|string the forge's id for the comment
---@field lines string[]
---@field path? string
---@field side? "new"|"old"
---@field first? integer
---@field last? integer
---@field thread_id? string the review thread it is in

--- A file a request changes.
---@class parley.ForgeFileDiff
---@field old_path string
---@field new_path string
---@field new_file boolean
---@field deleted_file boolean
---@field renamed_file boolean
---@field diff string|nil its unified diff; nil when the forge left it out (too large, collapsed); "" when it shows no
--- line, which for a file neither new nor deleted means no line changed (only renamed), and for a new or deleted file
--- (an empty or binary one) is refused as a diff left out is

--- One end of a draft's range in a request's diff: an added line has only its new number, a removed one only its old,
--- and an unmodified one both.
---@class parley.DraftEnd
---@field old_line? integer
---@field new_line? integer
---@field kind "added"|"removed"|"unmodified"

--- A new review thread to post on a request, at the commit ids in the request's `refs`.
---@class parley.ForgeDraft
---@field old_path string
---@field new_path string
---@field side "new"|"old"
---@field first parley.DraftEnd
---@field last parley.DraftEnd
---@field lines string[] the text to post

--- How a write call writes: `pending` holds it in the user's pending review, which only the user sees until submitted.
---@class parley.ForgeWriteOpts
---@field pending? boolean

--- A submit of the user's pending review: what it sets, a summary to publish with it, and the pending comments to
--- publish, by the forge's ids, as `pending` gave them.
---@class parley.ForgeReview
---@field event parley.ForgeEvent
---@field summary? string[]
---@field ids (integer|string)[]

---@alias parley.ForgeEvent "comment"|"approve"|"request_changes"

--- What a provider module returns. Every `cb` runs on the main loop, and gives the HTTP status with an error that has
--- one. The read calls give, or nil:
--- - `threads`: every inline review thread, never a part of them, the user's pending comments among them;
--- - `pending`: every pending comment of the user's on the request, inline and general;
--- - `diff`: every file the request changes.
--- The write calls also give `unsent` with an error when the request certainly never reached the forge, and on
--- success:
--- - `post`, a new review thread: `{ thread_id, comment_id }`; pending, the thread id is a stand-in where the forge
---   gives none;
--- - `reply`, a comment in a review thread, and `comment`, a comment on the request not on a line: `{ comment_id }`;
--- - `resolve`, resolving or reopening a review thread; `edit_pending`, new text for a pending comment;
---   `delete_pending`: `{}`. `edit_pending` and `delete_pending` give status 404 when the forge no longer holds the
---   pending comment (it was submitted, or deleted on the forge), which an edit and a delete act on;
--- - `submit`, publishing the pending comments listed and setting the event: `{}`, or `{ approved = false, why,
---   unknown? }` when they were published but an approval made as a second call failed, `unknown` true when it may
---   have been made all the same (a 5xx, or no answer). Its `unsent` also covers a submit that never sent its publish,
---   as the summary's pending comment was answered with no id or its outcome is unknown: nothing was published. A
---   submit that failed after it added the summary as a pending comment, or may have, gives `{ summary_left = true }`
---   with its error, as the summary is then in the next `pending` list; one whose publish was refused or never sent
---   after it added the summary says so at the end of its error.
---@class parley.Forge
---@field name string its key in `M.forges` and in thread files, set by `M.register`
---@field title string the forge's name for messages
---@field noun string what the forge calls a request to merge a branch
---@field label string two letters before a review thread's header
---@field words { thread: string, draft: string } a review thread's header words: on the forge, and not posted yet
---@field ref fun(number: integer): string how the forge writes a request's number
---@field serves fun(host: string): boolean whether a host is this forge's without being told
---@field env_token fun(host: string): string|nil a token for the host from the environment
---@field pending_general boolean whether a general comment can be held pending
---@field events parley.ForgeEvent[] what `submit` can set, the only ones a submit offers
---@field user fun(conn: parley.Conn, cb: fun(username: string|nil, err: string|nil, status: integer|nil))
---@field open_requests fun(conn: parley.Conn, branch: string, cb: parley.ForgeRequestsCb)
---@field request fun(conn: parley.Conn, number: integer, cb: parley.ForgeRequestCb)
---@field threads fun(conn: parley.Conn, request: parley.ForgeRequest, me: string, cb: parley.ForgeThreadsCb)
---@field pending fun(conn: parley.Conn, request: parley.ForgeRequest, me: string, cb: parley.ForgePendingCb)
---@field diff fun(conn: parley.Conn, request: parley.ForgeRequest, cb: parley.ForgeDiffCb)
---@field post fun(conn: parley.Conn, request: parley.ForgeRequest, draft: parley.ForgeDraft, opts: parley.ForgeWriteOpts, cb: parley.ForgeWriteCb)
---@field reply fun(conn: parley.Conn, request: parley.ForgeRequest, thread_id: string, lines: string[], opts: parley.ForgeWriteOpts, cb: parley.ForgeWriteCb)
---@field comment fun(conn: parley.Conn, request: parley.ForgeRequest, lines: string[], opts: parley.ForgeWriteOpts, cb: parley.ForgeWriteCb)
---@field resolve fun(conn: parley.Conn, request: parley.ForgeRequest, thread_id: string, resolved: boolean, cb: parley.ForgeWriteCb)
---@field edit_pending fun(conn: parley.Conn, request: parley.ForgeRequest, comment_id: integer|string, lines: string[], cb: parley.ForgeWriteCb)
---@field delete_pending fun(conn: parley.Conn, request: parley.ForgeRequest, comment_id: integer|string, cb: parley.ForgeWriteCb)
---@field submit fun(conn: parley.Conn, request: parley.ForgeRequest, review: parley.ForgeReview, cb: parley.ForgeWriteCb)

---@alias parley.ForgeRequestsCb fun(list: parley.ForgeRequest[]|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeRequestCb fun(request: parley.ForgeRequest|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeThreadsCb fun(list: parley.ForgeThread[]|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgePendingCb fun(list: parley.ForgePending[]|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeDiffCb fun(files: parley.ForgeFileDiff[]|nil, err: string|nil, status: integer|nil)
---@alias parley.ForgeWriteCb fun(result: table|nil, err: string|nil, status: integer|nil, unsent: boolean|nil)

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
function M.named(host)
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
    local name = M.named(host)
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
    local known, name = table.concat(known_names(), ", "), M.named(host)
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

--- Settles the posts whose outcome was not known, writes the thread files of `request`'s review threads in `dir` from
--- `threads`, and removes those gone from the forge, as `Apply.apply` does.
---@param dir string
---@param request parley.RequestFile
---@param threads parley.ForgeThread[]
---@param opts? parley.ApplyOpts
---@return parley.FetchResult
function M.apply(dir, request, threads, opts)
    return Apply.apply(dir, request, threads, opts)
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
