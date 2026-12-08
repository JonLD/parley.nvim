local Format = require("parley.format")
local Store = require("parley.store")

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
    local forge = require("parley.forge").get(request.forge)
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

--- A comment's time as a thread holds it: the UTC time `Format.time` reads `time` as, else `time` as the forge wrote
--- it, else now for a `time` that is not a string, a missing one included.
---@param time any
---@return string
local function comment_time(time)
    if type(time) ~= "string" then
        return Format.now()
    end
    return Format.time(time) or time
end

--- The thread `given` makes of its file as it is, `theirs`: the file's id, its reply and the reply's marks (a post
--- started, changed by Claude) are kept, and so are where it is and how it is outdated while the forge's position is
--- the same, unless it was marked `gone`. Each comment's time is read as `comment_time` reads it. Nil and why not when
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
        fields.posting, fields.changed_by_claude = theirs.posting, theirs.changed_by_claude
        if vim.deep_equal(theirs.forge.position, given.forge.position) then
            for _, key in ipairs(Format.POSITION) do
                fields[key] = theirs[key]
            end
            fields.outdated = theirs.outdated ~= gone and theirs.outdated or false
        end
    end
    local ok, thread, err = pcall(function()
        if type(fields.comments) == "table" then
            for _, comment in ipairs(fields.comments) do
                if type(comment) == "table" then
                    comment.time = comment_time(comment.time)
                end
            end
        end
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
function M.summary(forge, number, result)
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

return M
