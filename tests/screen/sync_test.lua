local H = require("tests.harness")
local Store = require("parley.store")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end

-- A child with parley set up for `p`, saving 400 ms after the last change, every notification kept in _G.notes and
-- a.lua open.
local function start(p)
    local child = H.child()
    child:lua([[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
    ]])
    child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 400 })]], p.base)
    H.map_action_keys(child)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:settle()
    return child
end
local function notes_at(child, level)
    return vim.tbl_filter(function(note)
        return note[2] == level
    end, child:lua([[return _G.notes]]))
end
local function file_of(t)
    return t.rt.dir .. "/" .. t.id .. ".md"
end
-- Changes the thread's file from this process, as Claude's tool would.
local function change_file(t, fn)
    local thread, _, err = Store.read(t.rt.dir, t.id)
    assert(thread, err)
    fn(thread)
    assert(Store.save(t.rt.dir, thread, Store.quote(t.rt.dir, thread)))
end
local function on_disk(t)
    return (assert(Store.read(t.rt.dir, t.id)))
end
local function texts(thread)
    return vim.tbl_map(function(c)
        return c.author .. ": " .. table.concat(c.lines, "\n")
    end, thread.comments)
end
local ASK = { { "You", "is this right?" } }

return {
    {
        "a comment written to the file during a delayed save is kept",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            child:lua([[require("parley.threads").for_buf(0)[1].rt.with_agent = true]])
            child:keys("]r<leader>irhello<Esc>")
            change_file(t, function(thread)
                table.insert(thread.comments, { author = "Claude", time = "2026-01-02T00:00:00Z", lines = { "yes" } })
            end)
            child:settle(700)
            local saved = on_disk(t)
            H.eq(texts(saved), { "You: is this right?", "Claude: yes" })
            H.eq(saved.reply, { "hello" })
            H.eq(
                child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]),
                { "is this right?", "yes", "hello" }
            )
            H.ok(child:row("Claude  yes"), "the float does not show Claude's comment")
            H.ok(child:row("You (draft)  hello"), "the float does not show the reply")
            -- Answered while the cursor is in the thread: no longer with Claude, and not unread.
            H.eq(
                child:lua([[
                    local rt = require("parley.threads").for_buf(vim.fn.bufnr("a.lua"))[1].rt
                    return { rt.with_agent or false, rt.unread or false }
                ]]),
                { false, false }
            )
        end,
    },
    {
        "a save does not rewrite a thread file broken by hand",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            child:keys("]r<leader>irhello<Esc>")
            H.write(file_of(t), { "broken" })
            child:settle(700)
            H.eq(H.read(file_of(t)), { "broken" })
            -- Still pending: a flush tries again, and is not reported again.
            child:lua([[require("parley.threads").flush()]])
            H.eq(H.read(file_of(t)), { "broken" })
            local errs = notes_at(child, vim.log.levels.ERROR)
            H.eq(#errs, 1)
            H.has(errs[1][1], file_of(t))
        end,
    },
    {
        "both changed the reply: Jon's text is kept and he is told",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = ASK })
            local child = start(p)
            child:keys("]r<leader>irmine<Esc>")
            change_file(t, function(thread)
                thread.reply = { "theirs" }
            end)
            child:settle(700)
            H.eq(on_disk(t).reply, { "mine" })
            local warns = notes_at(child, vim.log.levels.WARN)
            H.eq(#warns, 1)
            H.has(warns[1][1], "your text was kept")
        end,
    },
    {
        "what a save takes in while the cursor is in the code is marked unread and changed by Claude",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, kind = "gl", comments = ASK, reply = { "draft" } })
            local child = start(p)
            change_file(t, function(thread)
                table.insert(thread.comments, { author = "Claude", time = "2026-01-02T00:00:00Z", lines = { "yes" } })
                thread.reply = { "better" }
            end)
            child:lua([[
                local Threads = require("parley.threads")
                Threads.set_resolved(Threads.for_buf(0)[1], true)
            ]])
            local saved = on_disk(t)
            H.eq(
                { texts(saved), saved.reply, saved.resolved },
                { { "You: is this right?", "Claude: yes" }, { "better" }, true }
            )
            H.eq(
                child:lua([[
                    local rt = require("parley.threads").for_buf(0)[1].rt
                    return { rt.unread or false, rt.changed or false }
                ]]),
                { true, true }
            )
        end,
    },
}
