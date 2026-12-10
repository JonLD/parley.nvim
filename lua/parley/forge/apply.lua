local Format = require("parley.format")
local Store = require("parley.store")

local M = {}

-- Seconds after a post's start before a fetch that does not find it counts as a miss: a proxy can answer 502 or 504
-- while the forge is still acting on the post.
local MISS_AFTER = 60

---@class parley.FetchResult
---@field names table<string, true> the thread file names written or removed
---@field total integer the review threads given
---@field new integer
---@field changed integer
---@field removed integer
---@field kept integer those gone from the forge whose unsent reply kept their file
---@field hidden integer those whose commit is not in the repo
---@field found integer posts whose outcome was not known, found on the forge
---@field not_found integer posts whose outcome was not known, not found on the forge, so their mark was removed
---@field errors string[]

---@class parley.ApplyOpts
---@field started? string when the fetch's run began, as `Format.now()` writes it; without it no miss is counted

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

--- The word a fetch from the forge named `name` marks a thread with when its review thread is gone from the forge.
---@param name string
---@return string
function M.gone_mark(name)
    local forge = require("parley.forge").get(name)
    return ("not on %s any more"):format(forge and forge.title or name)
end

--- The word a fetch of `request` marks a thread with when its review thread is gone from the forge.
---@param request parley.RequestFile
---@return string
local function gone_mark(request)
    return M.gone_mark(request.forge)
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

--- `lines` as a posted text compares: a carriage return, alone or before a newline, read as a newline, and trailing
--- blank lines dropped. Nil when `lines` is not a list of strings.
---@param lines any
---@return string[]|nil
local function posted_text(lines)
    if type(lines) ~= "table" then
        return nil
    end
    for _, line in ipairs(lines) do
        if type(line) ~= "string" then
            return nil
        end
    end
    local out = vim.split((table.concat(lines, "\n"):gsub("\r\n?", "\n")), "\n", { plain = true })
    while #out > 0 and not out[#out]:find("%S") do
        table.remove(out)
    end
    return out
end

--- Whether `comment`, a comment the forge gave, is yours with the text of `posted`, the mark of a post or a comment.
---@param comment any
---@param posted parley.Posting|parley.Comment
---@return boolean
local function is_post(comment, posted)
    return type(comment) == "table"
        and comment.author == Format.OWN_AUTHORS.you
        and vim.deep_equal(posted_text(comment.lines), posted_text(posted.lines))
end

--- Whether review thread `given` holds the reply `file`'s mark is of: a comment of yours with its text that `file`
--- does not hold yet, as one with a forge id `file` lacks, or one more such comment than `file` holds.
---@param given parley.ForgeThread
---@param file parley.Thread
---@return boolean
local function holds_reply(given, file)
    local ids, held = {}, 0
    for _, comment in ipairs(file.comments) do
        if comment.forge_id ~= nil then
            ids[comment.forge_id] = true
        end
        if is_post(comment, file.posting) then
            held = held + 1
        end
    end
    local count = 0
    for _, comment in ipairs(type(given.comments) == "table" and given.comments or {}) do
        if is_post(comment, file.posting) then
            if comment.forge_id ~= nil and not ids[comment.forge_id] then
                return true
            end
            count = count + 1
        end
    end
    return count > held
end

--- Whether review thread `given` holds the edit `file`'s mark is of: a comment with the forge id the mark names has
--- the text posted. Every comment with that id is looked at, as a published comment may share an id with a pending one.
---@param given parley.ForgeThread
---@param file parley.Thread
---@return boolean
local function holds_edit(given, file)
    for _, comment in ipairs(type(given.comments) == "table" and given.comments or {}) do
        if
            type(comment) == "table"
            and comment.forge_id == file.posting.comment_id
            and is_post(comment, file.posting)
        then
            return true
        end
    end
    return false
end

--- Whether review thread `given` is the new review thread `draft`'s mark is of: its first comment is yours with the
--- text posted, on one of the paths sent. Its side and lines are not compared, as a provider reads a position back
--- its own way.
---@param given parley.ForgeThread
---@param draft parley.Thread
---@return boolean
local function is_new_thread(given, draft)
    local paths = draft.posting.paths or { draft.path }
    return type(given.comments) == "table"
        and is_post(given.comments[1], draft.posting)
        and vim.tbl_contains(paths, given.path)
end

--- Whether `thread`'s file is marked with a post to `request`'s forge, host and repo whose outcome is not known, and
--- that a fetch of `request` can settle: not a general comment, which a fetch does not see, and for a new review
--- thread, one whose mark names `request`.
---@param thread parley.Thread
---@param request parley.RequestFile
---@return boolean
local function settles(thread, request)
    local ref, posting = thread.forge, thread.posting
    return posting ~= nil
        and not posting.general
        and type(ref) == "table"
        and ref.name == request.forge
        and ref.host == request.host
        and ref.repo == request.repo
        and (Format.is_fetched(thread) or posting.number == request.number)
end

--- Whether review thread `given` is on `thread`'s side and lines.
---@param given parley.ForgeThread
---@param thread parley.Thread
---@return boolean
local function on_its_lines(given, thread)
    return given.side == thread.side and given.first == thread.first and given.last == thread.last
end

--- The thread `given` makes of its file as it is, `theirs`: the file's id, its reply and the reply's marks (a post
--- started, an edit of a pending comment, changed by Claude) are kept, and so are where it is and how it is outdated
--- while the forge's position is the same, unless it was marked `gone`. A post `settled` loses its mark, and when it
--- was found, its reply too, and the edit the post was of. The pending comment the reply is an edit of is left out, as
--- its text is in the reply. A comment with no time takes the time the file holds for its forge id, and each other
--- comment's is read as `comment_time` reads it. Nil and why not when `given` holds fields a thread file cannot hold,
--- as one that would not read back.
---@param given parley.ForgeThread
---@param theirs parley.Thread|nil
---@param gone string
---@param settled? "found"|"missed"
---@return parley.Thread|nil, string|nil err
local function build(given, theirs, gone, settled)
    local fields = vim.deepcopy(given)
    fields.kind = "review"
    -- The times the file holds, by forge id: a pending comment has none on the forge.
    local times = {} ---@type table<integer|string, string>
    if theirs then
        fields.id, fields.reply, fields.editing = theirs.id, theirs.reply, theirs.editing
        fields.posting, fields.changed_by_claude = theirs.posting, theirs.changed_by_claude
        if settled then
            fields.posting = nil
            fields.reply = settled == "missed" and theirs.reply or nil
            if settled == "found" and theirs.posting.comment_id ~= nil then
                fields.editing = nil
            end
        end
        if Format.is_fetched(theirs) and vim.deep_equal(theirs.forge.position, given.forge.position) then
            for _, key in ipairs(Format.POSITION) do
                fields[key] = theirs[key]
            end
            fields.outdated = theirs.outdated ~= gone and theirs.outdated or false
        end
        for _, comment in ipairs(theirs.comments) do
            if comment.forge_id ~= nil then
                times[comment.forge_id] = comment.time
            end
        end
    end
    local editing = fields.editing
    if editing and type(fields.comments) == "table" then
        fields.comments = vim.tbl_filter(function(comment)
            return not (type(comment) == "table" and comment.pending == true and comment.forge_id == editing.comment_id)
        end, fields.comments)
    end
    local ok, thread, err = pcall(function()
        if type(fields.comments) == "table" then
            for _, comment in ipairs(fields.comments) do
                if type(comment) == "table" then
                    local kept = type(comment.time) ~= "string" and comment.forge_id ~= nil and times[comment.forge_id]
                    comment.time = kept or comment_time(comment.time)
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

--- Removes the mark of the post found missing from draft file `id`, while the file still holds `posting`, and counts
--- it in `result`.
---@param dir string
---@param id string
---@param posting parley.Posting
---@param result parley.FetchResult
local function unmark(dir, id, posting, result)
    -- Whether the last run of `change` removed the mark.
    local cleared
    local written, err = Store.update(dir, id, function(theirs, text, read_err)
        cleared = nil
        if not theirs then
            return nil, (text or read_err) and unreadable(dir, id, text, read_err) or nil
        elseif Format.is_fetched(theirs) or not vim.deep_equal(theirs.posting, posting) then
            return nil
        end
        cleared = true
        local thread = as_file(theirs)
        thread.posting = nil
        return thread, Store.quote(dir, thread)
    end)
    if err then
        table.insert(result.errors, err)
    elseif cleared and written then
        result.not_found = result.not_found + 1
        result.names[id .. ".md"] = true
    end
end

--- Carries each pending new review thread over the submit of its review, which may give it another id: a file of
--- `files`, the folder's files by review thread id, whose review thread is a pending new one not among those `given`,
--- takes the first review thread of `threads` that no file holds whose first comment is yours with the text of the
--- file's first comment, on the file's path, one on the file's side and lines first. Changes `files` in place, the
--- files taken in id order, those on a review thread's side and lines before the rest: a file carried is put under the
--- id of the review thread it takes, so no two files take one. Nothing is carried when an entry given names no review
--- thread (`given` is false), as the pending one may then be among them.
---@param files table<string, parley.Thread>
---@param given table<string, true>|false the review threads given, or false when an entry names none
---@param threads parley.ForgeThread[]
---@param request parley.RequestFile
---@return table<string, string> carried the id of the pending review thread each file carried was on, by file id
local function carry_submitted(files, given, threads, request)
    local carried = {} ---@type table<string, string>
    if not given then
        return carried
    end
    local pending = {} ---@type parley.Thread[]
    for thread_id, file in pairs(files) do
        if file.forge.pending and not given[thread_id] and file.comments[1] then
            table.insert(pending, file)
        end
    end
    table.sort(pending, function(a, b)
        return a.id < b.id
    end)
    -- Of two files with the same text on one path, the one on a review thread's side and lines takes it, as `settle`
    -- takes a draft's.
    for _, exact in ipairs({ true, false }) do
        for _, file in ipairs(pending) do
            local found = not carried[file.id]
                and vim.iter(threads):find(function(fields)
                    return not not_a_review_thread(fields, request)
                        and not files[fields.forge.thread_id]
                        and type(fields.comments) == "table"
                        and is_post(fields.comments[1], file.comments[1])
                        and fields.path == file.path
                        and (not exact or on_its_lines(fields, file))
                end)
            if found then
                local was = file.forge.thread_id
                files[was], files[found.forge.thread_id] = nil, file
                carried[file.id] = was
            end
        end
    end
    return carried
end

---@class parley.Settled a post whose outcome was not known, settled by a fetch
---@field posting parley.Posting the mark it was settled for: each file settled is changed only while it still holds
--- this mark
---@field how "found"|"missed"

--- Settles each post to `request`'s forge, host and repo whose outcome is not known, among the folder's threads
--- `loaded`, against the review threads given, `threads`: a reply is found when its review thread holds it, an edit of
--- a pending comment when the comment holds the text posted, and a new review thread's draft when a review thread no
--- file holds is its, those on the draft's own side and lines first. A miss counts only when `started` is at least a
--- minute after the mark's time, and every entry given names a review thread (`given` is not false). Changes `files`,
--- the folder's files by review thread id, in place: a draft found is put under the id of the review thread it was
--- found on. A file is settled against the review thread it is under in `files`, which for one carried is not yet the
--- one it holds.
---@param loaded parley.Thread[]
---@param files table<string, parley.Thread>
---@param given table<string, true>|false the review threads given, or false when an entry names none
---@param threads parley.ForgeThread[]
---@param request parley.RequestFile
---@param started? string when the fetch's run began, as `Format.now()` writes it; without it no miss counts
---@return table<string, parley.Settled> settled the posts settled, by file id: found, or a reply missed
---@return parley.Thread[] missed the new review threads' drafts missed
local function settle(loaded, files, given, threads, request, started)
    local settled = {} ---@type table<string, parley.Settled>
    local start = started and Format.seconds(started)
    --- Whether a miss of `posting` counts: the forge had a minute to show it, a start that cannot be read taken as
    --- long past, and every entry given names a review thread.
    ---@param posting parley.Posting
    local function had_time(posting)
        local at = Format.seconds(posting.at)
        return start ~= nil and given ~= false and (at == nil or start - at >= MISS_AFTER)
    end
    local valid = {} ---@type table<string, parley.ForgeThread>
    for _, fields in ipairs(threads) do
        if not not_a_review_thread(fields, request) then
            valid[fields.forge.thread_id] = valid[fields.forge.thread_id] or fields
        end
    end
    -- The review thread id each file is under.
    local held = {} ---@type table<parley.Thread, string>
    for thread_id, file in pairs(files) do
        held[file] = thread_id
    end
    local drafts = {} ---@type parley.Thread[]
    for _, thread in ipairs(loaded) do
        if settles(thread, request) and not Format.is_fetched(thread) then
            table.insert(drafts, thread)
        elseif settles(thread, request) and held[thread] then
            local fields = valid[held[thread]]
            local holds = thread.posting.comment_id ~= nil and holds_edit or holds_reply
            if fields and holds(fields, thread) then
                settled[thread.id] = { posting = thread.posting, how = "found" }
            elseif had_time(thread.posting) then
                settled[thread.id] = { posting = thread.posting, how = "missed" }
            end
        end
    end
    table.sort(drafts, function(a, b)
        return a.id < b.id
    end)
    --- The first review thread given that no file holds and that is `draft`'s, on its side and lines when `exact`.
    ---@param draft parley.Thread
    ---@param exact boolean
    ---@return parley.ForgeThread|nil
    local function thread_of(draft, exact)
        return vim.iter(threads):find(function(fields)
            return not not_a_review_thread(fields, request)
                and not files[fields.forge.thread_id]
                and is_new_thread(fields, draft)
                and (not exact or on_its_lines(fields, draft))
        end)
    end
    -- Drafts take review threads on their own side and lines first, so of two drafts with the same text the one on a
    -- review thread's lines takes it; then the rest, in id order.
    local missed = {} ---@type parley.Thread[]
    for _, exact in ipairs({ true, false }) do
        for _, draft in ipairs(drafts) do
            local found = not settled[draft.id] and thread_of(draft, exact)
            if found then
                files[found.forge.thread_id] = draft
                settled[draft.id] = { posting = draft.posting, how = "found" }
            elseif not exact and not settled[draft.id] and had_time(draft.posting) then
                table.insert(missed, draft)
            end
        end
    end
    return settled, missed
end

--- Writes the thread files of `request`'s review threads in `dir` from `threads`, each the fields of one, and removes
--- those of review threads no longer given, unless an unsent reply keeps one; none when an entry of `threads` names
--- no review thread. A review thread its file cannot hold is in `errors`, and its file is left. Each file is found by
--- its review thread's id, so its id is kept, and is written when what would be written differs, quote included.
--- Files of anything else are left alone. Every file is changed through `Store.update`, and nothing of Neovim's is
--- touched.
---
--- First, each pending new review thread whose id is no longer given takes the review thread its review's submit
--- published, when one is found. Then each post to the request's forge, host and repo whose outcome is not known is
--- settled: found, a reply's text is cleared, with the edit it was of, and a new review thread's draft takes the review
--- thread its comment is in; found or missed, the mark is removed. A new review thread's mark for another request is
--- left alone. A miss counts only when `opts.started` is at least a minute after the mark's time, and every entry of
--- `threads` names a review thread. The flow's claim on `dir` keeps any write to it from running meanwhile.
---@param dir string
---@param request parley.RequestFile
---@param threads parley.ForgeThread[]
---@param opts? parley.ApplyOpts
---@return parley.FetchResult
function M.apply(dir, request, threads, opts)
    ---@type parley.FetchResult
    local result = { names = {}, total = #threads, new = 0, changed = 0, removed = 0, kept = 0, hidden = 0 }
    result.found, result.not_found, result.errors = 0, 0, {}
    local gone = gone_mark(request)

    local loaded = Store.load(dir)
    local files = {} ---@type table<string, parley.Thread>
    for _, thread in ipairs(loaded) do
        local thread_id = of_request(thread, request) and thread.forge.thread_id
        if thread_id and not files[thread_id] then
            files[thread_id] = thread
        end
    end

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

    local carried = carry_submitted(files, given, threads, request)
    local settled, missed = settle(loaded, files, given, threads, request, opts and opts.started)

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

    for _, draft in ipairs(missed) do
        unmark(dir, draft.id, draft.posting, result)
    end

    for _, fields in ipairs(threads) do
        local bad = not_a_review_thread(fields, request)
        if bad then
            table.insert(result.errors, ("a review thread was not written: %s"):format(bad))
        else
            local thread_id = fields.forge.thread_id
            local id = files[thread_id] and files[thread_id].id or fields.id
            -- What the last run of `change` made, whether the file was new to it, and how it settled the file's post.
            local made, new, how
            local written, err = Store.update(dir, id, function(theirs, text, read_err)
                made, how = nil, nil
                local entry = theirs and settled[id]
                if entry and not vim.deep_equal(theirs.posting, entry.posting) then
                    entry = nil
                end
                local draft = entry and entry.how == "found" and not Format.is_fetched(theirs)
                -- The review thread the file is on: this one, or for a file carried, the pending one it was.
                local on = theirs and of_request(theirs, request) and theirs.forge.thread_id
                if not theirs and (text or read_err) then
                    return nil, unreadable(dir, id, text, read_err)
                elseif theirs and not draft and on ~= thread_id and on ~= carried[id] then
                    return nil, ("%s holds another thread"):format(vim.fs.joinpath(dir, id .. ".md"))
                end
                local thread, why = build(fields, theirs, gone, entry and entry.how)
                if not thread then
                    return nil, ("review thread %s was not written: %s"):format(thread_id, why)
                end
                made, new, how = thread, theirs == nil, entry and entry.how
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
                    if how then
                        local key = how == "found" and "found" or "not_found"
                        result[key] = result[key] + 1
                    end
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
            -- Whether the last run of `change` found an unsent reply, or nil when the file is no longer this one's, and
            -- whether it removed the mark of a post missed.
            local keep, cleared
            local written, err = Store.update(dir, id, function(theirs, text, read_err)
                keep, cleared = nil, nil
                if not theirs then
                    return nil, (text or read_err) and unreadable(dir, id, text, read_err) or nil
                elseif not (of_request(theirs, request) and theirs.forge.thread_id == thread_id) then
                    return nil
                end
                keep = Format.has_reply(theirs)
                local entry = settled[id]
                local clear = entry ~= nil and entry.how == "missed" and vim.deep_equal(theirs.posting, entry.posting)
                if not keep or (theirs.outdated == gone and not clear) then
                    return nil
                end
                local thread = as_file(theirs)
                thread.outdated = gone
                if clear then
                    thread.posting, cleared = nil, true
                end
                return thread, Store.quote(dir, thread)
            end)
            if err then
                table.insert(result.errors, err)
            elseif keep then
                result.kept = result.kept + 1
                if written then
                    result.names[id .. ".md"] = true
                    if cleared then
                        result.not_found = result.not_found + 1
                    end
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
    local settled = M.settled(forge, result)
    if settled then
        table.insert(parts, settled)
    end
    local noun = result.total == 1 and "review thread" or "review threads"
    return ("fetched %s: %d %s, %s"):format(forge.ref(number), result.total, noun, table.concat(parts, ", "))
end

--- What a fetch says of the posts whose outcome was not known that it settled, or nil when it settled none.
---@param forge parley.Forge
---@param result parley.FetchResult
---@return string|nil
function M.settled(forge, result)
    local parts = {}
    if result.found > 0 then
        local noun = result.found == 1 and "post" or "posts"
        table.insert(parts, ("%d %s found on %s"):format(result.found, noun, forge.title))
    end
    if result.not_found > 0 then
        local what = result.not_found == 1 and "post not found: it can" or "posts not found: they can"
        table.insert(parts, ("%d %s be posted again"):format(result.not_found, what))
    end
    return #parts > 0 and table.concat(parts, ", ") or nil
end

return M
