local M = {}

--- The text a thread's lines refer to: a snapshot, by the sha256 of its text, or a file in a commit of the repo.
---@alias parley.Base { snapshot: string }|{ commit: string, path: string }

---@class parley.Comment
---@field author string "You", "Claude", or a reviewer's name
---@field time string UTC, "2026-12-02T16:47:00Z"
---@field lines string[]
---@field ready_to_resolve? boolean Claude judged, in this comment, that the thread needs no more discussion; written
--- only when true
---@field forge_id? integer|string the forge's id for the comment
---@field pending? true the user's comment in their pending review on the forge, seen by no one else until the review
--- is submitted; written only when true

---@class parley.ForgeRef what a thread remembers of the review thread it is on a forge; a draft not yet posted has
--- the forge, host and repo only
---@field name string the forge's name, its provider's key in the registry
---@field host string
---@field repo string "group/sub/repo"
---@field number? integer the request's
---@field thread_id? string the forge's id for the review thread
---@field pending? true the review thread is a pending new one, and `thread_id` a stand-in that changes when it is
--- published
---@field position? table the forge's own position object, read only by its provider

---@class parley.Posting the text of a post that was started and is not known to have ended
---@field lines string[] the lines posted
---@field at string when the post was started, then sent, then when its outcome became unknown, as `M.now()` writes it
---@field paths? string[] for a new review thread, its new and old path as sent
---@field general? true posted as a general comment
---@field number? integer the request posted to
---@field pending? true posted to the pending review
---@field comment_id? integer|string an edit of the pending comment with this forge id

--- The pending comment a thread's reply is an edit of.
---@class parley.Editing
---@field comment_id integer|string the pending comment's forge id

---@class parley.Thread
---@field id string "20261202T164700Z-3fa2"; the file is <id>.md
---@field kind "ai"|"review"
---@field path string relative to the repo root, forward slashes
---@field side "new"|"old"
---@field first integer 1-based, inclusive, in the text named by `base`
---@field last integer
---@field base parley.Base the text the lines refer to
---@field resolved boolean
---@field outdated string|false Carry.REMOVED, Carry.UNSURE, Carry.CHANGED for a fetched thread, the fetch's word for
--- a review thread gone from its forge, or false, as saved; `threads.outdated` says as shown
---@field title string|nil
---@field severity string|nil
---@field forge? parley.ForgeRef
---@field posting? parley.Posting set from the moment a post starts until it is known to have ended
---@field editing? parley.Editing the reply is an edit of one of the user's pending comments
---@field changed_by_claude? true Claude changed the unsent text since the cursor was last in the thread; written only
--- when true
---@field comments parley.Comment[]
---@field reply string[]|nil the unsent reply; nil when there is none
---@field rt parley.ThreadRuntime runtime state, never written to the file

---@class parley.ThreadRuntime
---@field dir string the thread folder
---@field collapsed boolean
---@field saved_outdated? string|false `outdated` as the file has it, which what a buffer shows can go beyond
---@field disk? string the thread file's text as last read or written
---@field with_agent? boolean sent to Claude and not answered yet
---@field unread? boolean Claude or a reviewer wrote in it since the cursor was last in it
---@field post_running? boolean its post is running in this Neovim
---@field taken_back? { comment: parley.Comment, index: integer } the pending comment the reply is an edit of, and
--- where it was among the comments, as `Threads.take_back` took it

local THREAD_ORDER = {
    "id",
    "kind",
    "path",
    "side",
    "first",
    "last",
    "base",
    "resolved",
    "outdated",
    "title",
    "severity",
    "forge",
    "posting",
    "editing",
    "changed_by_claude",
}
local COMMENT_ORDER = { "author", "time", "ready_to_resolve", "forge_id", "pending" }
local NOT_IN_THREAD_JSON = { comments = true, reply = true, rt = true }
local NOT_IN_COMMENT_JSON = { lines = true }
-- A file holds a comment's pending as true or not at all, so a live comment's is left out.
local NOT_IN_LIVE_COMMENT_JSON = { lines = true, pending = true }
local MARKER_WORDS = { thread = true, comment = true, reply = true }
local KINDS = { ai = true, review = true }
local SIDES = { new = true, old = true }

--- The fields of a thread that say where it is.
M.POSITION = { "path", "side", "first", "last", "base" }

--- The authors parley writes itself: the user and Claude. Any other author is a reviewer, and a reviewer named as one
--- of these is written another way by its forge's provider.
M.OWN_AUTHORS = { you = "You", claude = "Claude" }

--- Whether a comment's author is the user or Claude, not a reviewer.
---@param author string
---@return boolean
function M.is_own(author)
    return author == M.OWN_AUTHORS.you or author == M.OWN_AUTHORS.claude
end

local function is_string(v)
    return type(v) == "string"
end

local function is_optional_string(v)
    return v == nil or type(v) == "string"
end

local function is_kind(v)
    return KINDS[v] == true
end

local function is_side(v)
    return SIDES[v] == true
end

local function is_line(v)
    return type(v) == "number" and v >= 1 and v == math.floor(v)
end

local function is_last(v, thread)
    return is_line(v) and is_line(thread.first) and v >= thread.first
end

local function is_base(v)
    return type(v) == "table"
        and (type(v.snapshot) == "string" or type(v.commit) == "string" and type(v.path) == "string")
end

local function is_optional_boolean(v)
    return v == nil or type(v) == "boolean"
end

local function is_outdated(v)
    return v == nil or v == false or type(v) == "string"
end

local function is_optional_table(v)
    return v == nil or type(v) == "table"
end

local function is_optional_id(v)
    return v == nil or type(v) == "number" or type(v) == "string"
end

local function is_strings(v)
    if type(v) ~= "table" or not vim.islist(v) then
        return false
    end
    for _, s in ipairs(v) do
        if type(s) ~= "string" then
            return false
        end
    end
    return true
end

local function is_posting(v)
    return v == nil
        or type(v) == "table"
            and is_strings(v.lines)
            and #v.lines > 0
            and type(v.at) == "string"
            and (v.paths == nil or is_strings(v.paths))
            and (v.general == nil or v.general == true)
            and (v.number == nil or type(v.number) == "number" and v.number == math.floor(v.number))
            and (v.pending == nil or v.pending == true)
            and is_optional_id(v.comment_id)
end

local function is_editing(v)
    return v == nil or type(v) == "table" and v.comment_id ~= nil and is_optional_id(v.comment_id)
end

local function is_optional_true(v)
    return v == nil or v == true
end

-- What each field of a marker must hold, in the order they are checked.
local THREAD_RULES = {
    { "id", "a string", is_string },
    { "kind", '"ai" or "review"', is_kind },
    { "path", "a string", is_string },
    { "side", '"new" or "old"', is_side },
    { "first", "a line number from 1", is_line },
    { "last", "a line number from first", is_last },
    { "base", "an object with a string snapshot, or a string commit and path", is_base },
    { "resolved", "true or false", is_optional_boolean },
    { "outdated", "false or a string", is_outdated },
    { "title", "a string", is_optional_string },
    { "severity", "a string", is_optional_string },
    { "forge", "an object", is_optional_table },
    {
        "posting",
        "an object with lines a list of one or more strings, at a string, and if given, paths a list of strings, "
            .. "general true, number a whole number, pending true and comment_id a number or a string",
        is_posting,
    },
    { "editing", "an object with comment_id a number or a string", is_editing },
    { "changed_by_claude", "true, or absent", is_optional_true },
}
local COMMENT_RULES = {
    { "author", "a string", is_string },
    { "time", "a string", is_string },
    { "ready_to_resolve", "true or false", is_optional_boolean },
    { "forge_id", "a number or a string", is_optional_id },
    { "pending", "true, or absent", is_optional_true },
}

---@return string|nil err
local function check(obj, rules)
    for _, rule in ipairs(rules) do
        local name, what, ok = rule[1], rule[2], rule[3]
        if not ok(obj[name], obj) then
            return ("%s must be %s"):format(name, what)
        end
    end
    return nil
end

local function encode_value(value)
    return vim.json.encode(value, { escape_slash = false, sort_keys = true })
end

--- Encodes an object with the keys in `order` first and the rest sorted, so files diff well.
local function encode_object(obj, order, skip)
    local keys, seen = {}, {}
    for _, key in ipairs(order) do
        if obj[key] ~= nil and not skip[key] then
            table.insert(keys, key)
            seen[key] = true
        end
    end
    local rest = {}
    for key in pairs(obj) do
        if type(key) == "string" and not seen[key] and not skip[key] then
            table.insert(rest, key)
        end
    end
    table.sort(rest)
    vim.list_extend(keys, rest)
    local parts = {}
    for _, key in ipairs(keys) do
        table.insert(parts, encode_value(key) .. ":" .. encode_value(obj[key]))
    end
    -- "-->" can only occur inside a JSON string; escaping it keeps the marker a single HTML comment.
    return (("{" .. table.concat(parts, ",") .. "}"):gsub("%-%->", "--\\u003e"))
end

--- `value` with every JSON null in it made nil.
local function drop_nulls(value)
    if value == vim.NIL then
        return nil
    end
    if type(value) == "table" then
        for k, v in pairs(value) do
            value[k] = drop_nulls(v)
        end
    end
    return value
end

--- Decodes a marker's object. A JSON null is kept as `vim.NIL`, which encodes as null again, except in the keys of
--- `known`, which read a null as absent.
local function decode_object(json, known)
    local ok, value = pcall(vim.json.decode, json)
    if not ok then
        return nil, value
    end
    if type(value) ~= "table" or vim.islist(value) and next(value) ~= nil then
        return nil, "not a JSON object"
    end
    for _, key in ipairs(known) do
        value[key] = drop_nulls(value[key])
    end
    return value
end

--- True when `line`, after any leading backslashes, starts like a marker.
local function marker_like(line)
    local word = line:match("^\\*<!%-%- (%a+) ")
    return word ~= nil and MARKER_WORDS[word] == true
end

local function escape(line)
    return marker_like(line) and ("\\" .. line) or line
end

local function unescape(line)
    if line:sub(1, 1) == "\\" and marker_like(line) then
        return line:sub(2)
    end
    return line
end

local function append_block(out, lines)
    if not lines or (#lines == 1 and lines[1] == "") then
        return
    end
    for _, line in ipairs(lines) do
        table.insert(out, escape(line))
    end
end

local function fence_for(quote)
    local longest = 2
    for _, line in ipairs(quote) do
        local ticks = line:match("^%s*(`+)")
        if ticks and #ticks > longest then
            longest = #ticks
        end
    end
    return ("`"):rep(longest + 1)
end

---@param thread parley.Thread
---@param quote string[]|nil  the code lines the thread is about, for a human reader
---@return string
function M.serialise(thread, quote)
    local skip = NOT_IN_THREAD_JSON
    -- A file holds changed_by_claude as true or not at all.
    if thread.changed_by_claude ~= true then
        skip = vim.tbl_extend("force", { changed_by_claude = true }, NOT_IN_THREAD_JSON)
    end
    local out = { "<!-- thread " .. encode_object(thread, THREAD_ORDER, skip) .. " -->" }
    if quote then
        local fence = fence_for(quote)
        table.insert(out, "")
        table.insert(out, fence)
        for _, line in ipairs(quote) do
            table.insert(out, escape(line))
        end
        table.insert(out, fence)
    end
    for _, comment in ipairs(thread.comments or {}) do
        local comment_skip = comment.pending == true and NOT_IN_COMMENT_JSON or NOT_IN_LIVE_COMMENT_JSON
        table.insert(out, "")
        table.insert(out, "<!-- comment " .. encode_object(comment, COMMENT_ORDER, comment_skip) .. " -->")
        append_block(out, comment.lines)
    end
    if thread.reply then
        table.insert(out, "")
        table.insert(out, "<!-- reply -->")
        append_block(out, thread.reply)
    end
    return table.concat(out, "\n") .. "\n"
end

--- The block's lines less one trailing empty line; a block with no text is { "" }.
local function block_text(lines)
    if lines[#lines] == "" then
        table.remove(lines)
    end
    if #lines == 0 then
        return { "" }
    end
    return lines
end

---@param text string
---@return parley.Thread|nil thread, string|nil err
function M.parse(text)
    local lines = vim.split((text:gsub("\r\n", "\n")), "\n", { plain = true })
    local json = lines[1]:match("^<!%-%- thread (.*) %-%->$")
    if not json then
        return nil, "line 1 is not a thread marker"
    end
    local thread, err = decode_object(json, THREAD_ORDER)
    if not thread then
        return nil, "thread marker: " .. err
    end
    -- Older thread files call the review kind gl.
    if thread.kind == "gl" then
        thread.kind = "review"
    end
    local bad = check(thread, THREAD_RULES)
    if bad then
        return nil, "thread marker: " .. bad
    end
    for key in pairs(NOT_IN_THREAD_JSON) do
        thread[key] = nil
    end
    if thread.resolved == nil then
        thread.resolved = false
    end
    if thread.outdated == nil then
        thread.outdated = false
    end
    thread.comments = {}

    local current
    local function close()
        if current then
            current.target.lines = block_text(current.lines)
        end
    end
    local reply_holder
    for i = 2, #lines do
        local line = lines[i]
        local word = line:match("^<!%-%- (%a+) ")
        if word and MARKER_WORDS[word] then
            close()
            if word == "thread" then
                return nil, ("line %d: a second thread marker"):format(i)
            elseif word == "comment" then
                local cjson = line:match("^<!%-%- comment (.*) %-%->$")
                local comment, cerr
                if cjson then
                    comment, cerr = decode_object(cjson, COMMENT_ORDER)
                else
                    cerr = "unterminated marker"
                end
                cerr = comment and check(comment, COMMENT_RULES) or cerr
                if not comment or cerr then
                    return nil, ("line %d: comment marker: %s"):format(i, cerr)
                end
                table.insert(thread.comments, comment)
                current = { target = comment, lines = {} }
            else
                if not line:match("^<!%-%- reply %-%->%s*$") then
                    return nil, ("line %d: malformed reply marker"):format(i)
                end
                if reply_holder then
                    return nil, ("line %d: a second reply marker"):format(i)
                end
                reply_holder = {}
                current = { target = reply_holder, lines = {} }
            end
        elseif current then
            table.insert(current.lines, unescape(line))
        end
    end
    close()
    thread.reply = reply_holder and reply_holder.lines or nil
    return thread
end

--- Days from 1970-01-01 to a day of the proleptic Gregorian calendar.
local function days_from_civil(y, m, d)
    y = m <= 2 and y - 1 or y
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * ((m + 9) % 12) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

--- The year, month and day `days` after 1970-01-01.
local function civil_from_days(days)
    days = days + 719468
    local era = math.floor(days / 146097)
    local doe = days - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    local y = yoe + era * 400
    return m <= 2 and y + 1 or y, m, d
end

--- An ISO 8601 time with a zone (`Z` or `+hh:mm`) as whole seconds since 1970-01-01 UTC, fractions of a second
--- dropped. Nil when `iso` is not such a time. Worked out by arithmetic, as `os.time` reads the local zone.
---@param iso string
---@return integer|nil
function M.seconds(iso)
    local y, mo, d, h, mi, s, rest = iso:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$")
    if not y then
        return nil
    end
    rest = rest:gsub("^%.%d+", "", 1)
    local offset = 0
    if rest ~= "Z" then
        local sign, oh, om = rest:match("^([+-])(%d%d):(%d%d)$")
        if not sign or tonumber(oh) > 23 or tonumber(om) > 59 then
            return nil
        end
        offset = (sign == "+" and 1 or -1) * (tonumber(oh) * 3600 + tonumber(om) * 60)
    end
    y, mo, d, h, mi, s = tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi), tonumber(s)
    if mo < 1 or mo > 12 or d < 1 or h > 23 or mi > 59 or s > 59 then
        return nil
    end
    local days = days_from_civil(y, mo, d)
    local _, _, same_day = civil_from_days(days)
    if same_day ~= d then
        return nil
    end
    return days * 86400 + h * 3600 + mi * 60 + s - offset
end

--- An ISO 8601 time with a zone (`Z` or `+hh:mm`), as UTC to the second: `"2026-12-02T16:47:00Z"`. Fractions of a
--- second are dropped. Nil when `iso` is not such a time.
---@param iso string
---@return string|nil
function M.time(iso)
    local seconds = M.seconds(iso)
    if not seconds then
        return nil
    end
    local utc_days = math.floor(seconds / 86400)
    local of_day = seconds - utc_days * 86400
    local uy, umo, ud = civil_from_days(utc_days)
    return ("%04d-%02d-%02dT%02d:%02d:%02dZ"):format(
        uy,
        umo,
        ud,
        math.floor(of_day / 3600),
        math.floor(of_day % 3600 / 60),
        of_day % 60
    )
end

--- The time now, as `M.time` gives one.
---@return string
function M.now()
    return os.date("!%Y-%m-%dT%H:%M:%SZ") --[[@as string]]
end

--- A comment, its time through `M.time`, or now when `time` is nil. A time `M.time` cannot read is a bug.
---@param author string
---@param lines string[]
---@param time? string
---@return parley.Comment
function M.comment(author, lines, time)
    local utc = M.now()
    if time ~= nil then
        utc = M.time(time) or error(("parley: not an ISO 8601 time with a zone: %s"):format(time))
    end
    return { author = author, time = utc, lines = lines }
end

--- A thread record from its file fields, with a file's defaults for those not given and no runtime state. Fields
--- the thread marker would refuse are a bug.
---@param fields table
---@return parley.Thread
function M.new(fields)
    local thread = vim.tbl_extend("force", { resolved = false, outdated = false, comments = {} }, fields)
    local bad = check(thread, THREAD_RULES)
    if bad then
        error("parley: a new thread's " .. bad)
    end
    return thread
end

--- Whether `thread` is on a review thread fetched from a forge: it has a forge ref naming the review thread.
---@param thread table a thread, or the fields of one
---@return boolean
function M.is_fetched(thread)
    return type(thread.forge) == "table" and type(thread.forge.thread_id) == "string"
end

--- Whether `thread` has an unsent reply with any text in it.
---@param thread parley.Thread
---@return boolean
function M.has_reply(thread)
    return thread.reply ~= nil and table.concat(thread.reply, "\n"):find("%S") ~= nil
end

--- The first line of `lines` with text in it, or "" when none has.
---@param lines string[]
---@return string
function M.first_line(lines)
    for _, line in ipairs(lines) do
        if line:find("%S") then
            return line
        end
    end
    return ""
end

--- Whether `thread` holds a pending comment.
---@param thread parley.Thread
---@return boolean
function M.has_pending(thread)
    for _, comment in ipairs(thread.comments) do
        if comment.pending == true then
            return true
        end
    end
    return false
end

--- Where `thread`'s post stands: "running" while it runs in this Neovim and its mark is set, else "general" when it
--- may have been posted as a general comment, "unknown" when it may have been posted, or nil when it has no mark.
---@param thread parley.Thread
---@return "running"|"general"|"unknown"|nil
function M.post_state(thread)
    if not thread.posting then
        return nil
    elseif thread.rt.post_running then
        return "running"
    elseif thread.posting.general then
        return "general"
    end
    return "unknown"
end

--- Whether `value` is a thread id: letters, digits and "-" only, so it cannot name a path.
---@param value any
---@return boolean
function M.is_id(value)
    return type(value) == "string" and value:match("^[%w%-]+$") ~= nil
end

--- Whether `thread` is an unresolved AI thread whose last comment marks it ready to resolve. Any comment after the
--- marked one ends it.
---@param thread parley.Thread
---@return boolean
function M.ready_to_resolve(thread)
    local last = thread.comments[#thread.comments]
    return thread.kind == "ai" and not thread.resolved and last ~= nil and last.ready_to_resolve == true
end

--- Lines `first..last`, as "line 6" or "lines 3-4".
---@param first integer
---@param last integer
---@return string
function M.span(first, last)
    return first == last and ("line %d"):format(first) or ("lines %d-%d"):format(first, last)
end

--- `lines`, ascending, as "line 6" or "lines 3-4, 7".
---@param lines integer[]
---@return string
function M.line_list(lines)
    local parts, i = {}, 1
    while i <= #lines do
        local j = i
        while j < #lines and lines[j + 1] == lines[j] + 1 do
            j = j + 1
        end
        table.insert(parts, i == j and tostring(lines[i]) or ("%d-%d"):format(lines[i], lines[j]))
        i = j + 1
    end
    return (#lines == 1 and "line " or "lines ") .. table.concat(parts, ", ")
end

return M
