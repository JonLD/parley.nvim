local M = {}

--- The text a thread's lines refer to: a snapshot, by the sha256 of its text, or a file in a commit of the repo.
---@alias parley.Base { snapshot: string }|{ commit: string, path: string }

---@class parley.Comment
---@field author string "You", "Claude", or a reviewer's name
---@field time string UTC, "2026-12-02T16:47:00Z"
---@field lines string[]
---@field ready_to_resolve? boolean Claude judged, in this comment, that the thread needs no more discussion; written
--- only when true

---@class parley.Thread
---@field id string "20261202T164700Z-3fa2"; the file is <id>.md
---@field kind "ai"|"gl"
---@field path string relative to the repo root, forward slashes
---@field side "new"|"old"
---@field first integer 1-based, inclusive, in the text named by `base`
---@field last integer
---@field base parley.Base the text the lines refer to
---@field resolved boolean
---@field outdated string|false Carry.REMOVED, Carry.UNSURE or false, as saved; `threads.outdated` says as shown
---@field title string|nil
---@field severity string|nil
---@field comments parley.Comment[]
---@field reply string[]|nil the unsent reply; nil when there is none
---@field rt parley.ThreadRuntime runtime state, never written to the file

---@class parley.ThreadRuntime
---@field dir string the thread folder
---@field collapsed boolean
---@field saved_outdated? string|false `outdated` as the file has it, which what a buffer shows can go beyond
---@field disk? string the thread file's text as last read or written
---@field with_agent? boolean sent to Claude and not answered yet
---@field unread? boolean Claude wrote in it since the cursor was last in it
---@field changed? boolean a GitLab draft whose unsent text Claude changed since the cursor was last in it

local THREAD_ORDER =
    { "id", "kind", "path", "side", "first", "last", "base", "resolved", "outdated", "title", "severity" }
local COMMENT_ORDER = { "author", "time", "ready_to_resolve" }
local NOT_IN_THREAD_JSON = { comments = true, reply = true, rt = true }
local NOT_IN_COMMENT_JSON = { lines = true }
local MARKER_WORDS = { thread = true, comment = true, reply = true }
local KINDS = { ai = true, gl = true }
local SIDES = { new = true, old = true }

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

-- What each field of a marker must hold, in the order they are checked.
local THREAD_RULES = {
    { "id", "a string", is_string },
    { "kind", '"ai" or "gl"', is_kind },
    { "path", "a string", is_string },
    { "side", '"new" or "old"', is_side },
    { "first", "a line number from 1", is_line },
    { "last", "a line number from first", is_last },
    { "base", "an object with a string snapshot, or a string commit and path", is_base },
    { "resolved", "true or false", is_optional_boolean },
    { "outdated", "false or a string", is_outdated },
    { "title", "a string", is_optional_string },
    { "severity", "a string", is_optional_string },
}
local COMMENT_RULES = {
    { "author", "a string", is_string },
    { "time", "a string", is_string },
    { "ready_to_resolve", "true or false", is_optional_boolean },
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
    local out = { "<!-- thread " .. encode_object(thread, THREAD_ORDER, NOT_IN_THREAD_JSON) .. " -->" }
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
        table.insert(out, "")
        table.insert(out, "<!-- comment " .. encode_object(comment, COMMENT_ORDER, NOT_IN_COMMENT_JSON) .. " -->")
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

--- Whether `thread` is an unresolved AI thread whose last comment marks it ready to resolve. Any comment after the
--- marked one ends it.
---@param thread parley.Thread
---@return boolean
function M.ready_to_resolve(thread)
    local last = thread.comments[#thread.comments]
    return thread.kind == "ai" and not thread.resolved and last ~= nil and last.ready_to_resolve == true
end

return M
