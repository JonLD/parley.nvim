-- Sample threads to look at parley with. Run from a file in a git repo:
--
--     :luafile C:/dev/parley.nvim/tests/demo.lua
--
-- It adds, for the current file: an AI thread with a short conversation and an unsent reply on the cursor line, a
-- GitLab draft on the same line, a resolved AI thread a few lines down, and a GitLab review thread about a range of
-- lines further down. Running it again adds none that are still there. They are deleted like any other thread.
local CodeWin = require("parley.view.code_win")
local Store = require("parley.store")
local Threads = require("parley.threads")
local Util = require("parley.util")

local api = vim.api

local function lines(text)
    return vim.split(text, "\n", { plain = true })
end

local function samples(line, count)
    local list = {
        {
            kind = "ai",
            first = line,
            last = line,
            comments = {
                {
                    "Claude",
                    "no early exit when `items` is empty, so line 44 then indexes `[0]` on an empty list.",
                },
                { "You", "agreed, I'll raise it. Tighten my draft below." },
                { "Claude", "reworded, and dropped the line 52 point since that path is guarded." },
            },
            reply = { "Thanks. Does the same hold for the caller further down?" },
        },
        {
            kind = "review",
            first = line,
            last = line,
            comments = {},
            reply = {
                "Could this return early when `items` is empty? As it stands, line 44 indexes `[0]` on an empty list.",
            },
        },
    }
    local resolved = math.min(line + 5, count)
    if resolved > line then
        table.insert(list, {
            kind = "ai",
            first = resolved,
            last = resolved,
            resolved = true,
            comments = {
                { "Claude", "this rebuilds the lookup table on every pass; it could be built once, before the loop." },
                { "You", "Done, it is built above the loop now." },
            },
        })
    end
    local further = math.min(line + 12, count)
    if further > resolved then
        table.insert(list, {
            kind = "review",
            first = math.max(further - 3, resolved + 1),
            last = further,
            comments = {
                { "Sam", "Should this live in the shared helper instead?" },
                { "Alex", "It predates the helper. Happy to move it if you think it is worth it." },
                { "Sam", "I do, there are three copies of this now." },
            },
        })
    end
    return list
end

-- The text a sample is known by: its first comment, or its reply when it has none.
local function signature(kind, comments, reply)
    local first = comments[1]
    if first then
        return kind .. "\n" .. (first.lines and table.concat(first.lines, "\n") or first[2])
    end
    return kind .. "\n" .. table.concat(reply or {}, "\n")
end

local function run()
    if not require("parley").did_setup then
        Util.warn('call require("parley").setup() before running the demo')
        return
    end
    local win = api.nvim_get_current_win()
    if CodeWin.of_float(win) then
        Util.warn("run the demo from a code window, not from a thread")
        return
    end
    local buf = api.nvim_win_get_buf(win)
    if not Threads.is_attached(buf) and not Threads.attach(buf) then
        Util.warn("the demo needs a file in a git repository")
        return
    end
    local have = {}
    for _, thread in ipairs(Threads.for_buf(buf)) do
        have[signature(thread.kind, thread.comments, thread.reply)] = true
    end
    local line, count = api.nvim_win_get_cursor(win)[1], api.nvim_buf_line_count(buf)
    local now, added = os.time(), 0
    for _, sample in ipairs(samples(line, count)) do
        if not have[signature(sample.kind, sample.comments, sample.reply)] then
            local thread = Threads.create(buf, sample.kind, sample.first, sample.last)
            if not thread then
                return
            end
            thread.comments = {}
            for i, comment in ipairs(sample.comments) do
                table.insert(thread.comments, {
                    author = comment[1],
                    time = os.date("!%Y-%m-%dT%H:%M:%SZ", now - (#sample.comments - i + 1) * 600),
                    lines = lines(comment[2]),
                })
            end
            thread.reply = sample.reply
            thread.resolved = sample.resolved or false
            local quote = api.nvim_buf_get_lines(buf, sample.first - 1, sample.last, false)
            local ok, err = Store.save(thread.rt.dir, thread, quote)
            if not ok then
                Util.error(err)
                return
            end
            added = added + 1
        end
    end
    Threads.reload()
    Util.notify(("demo: added %d thread%s"):format(added, added == 1 and "" or "s"))
end

run()
