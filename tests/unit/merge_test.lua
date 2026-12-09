local H = require("tests.harness")
local Merge = require("parley.merge")

local T1, T2, T3 = "2026-12-02T16:47:00Z", "2026-12-02T16:48:00Z", "2026-12-02T16:49:00Z"

local function comment(author, time, text)
    return { author = author, time = time, lines = { text } }
end

local function thread(extra)
    return vim.tbl_extend("force", {
        id = "20261202T164700Z-3fa2",
        kind = "ai",
        path = "lua/a.lua",
        side = "new",
        first = 5,
        last = 7,
        base = { snapshot = "abc" },
        resolved = false,
        outdated = false,
        comments = { comment("Claude", T1, "look here") },
    }, extra or {})
end

-- `base` with `extra` laid over it.
local function with(base, extra)
    return vim.tbl_extend("force", vim.deepcopy(base), extra)
end

return {
    {
        "a comment added on each side is kept, in time order",
        function()
            local base = thread()
            local mine = with(base, { comments = { base.comments[1], comment("You", T2, "why?") } })
            local theirs = with(base, { comments = { base.comments[1], comment("Claude", T3, "because") } })
            local result = Merge.merge(base, mine, theirs)
            H.eq(result.thread.comments, {
                comment("Claude", T1, "look here"),
                comment("You", T2, "why?"),
                comment("Claude", T3, "because"),
            })
            H.eq(result.answered, true)
        end,
    },
    {
        "Claude's comment marked ready to resolve keeps its mark beside a reply being typed",
        function()
            local base = thread({ comments = { comment("You", T1, "why?") } })
            local mine = with(base, { reply = { "half typed" } })
            local done = comment("Claude", T2, "fixed")
            done.ready_to_resolve = true
            local theirs = with(base, { comments = { base.comments[1], done } })
            local result = Merge.merge(base, mine, theirs)
            H.eq(result.thread.comments[2], done)
            H.eq(result.thread.reply, { "half typed" })
            H.eq(require("parley.format").ready_to_resolve(result.thread), true)
        end,
    },
    {
        "a comment on both sides is not doubled",
        function()
            local base = thread()
            local new = comment("You", T2, "why?")
            local mine = with(base, { comments = { base.comments[1], new } })
            local theirs = with(base, { comments = { base.comments[1], vim.deepcopy(new) } })
            local result = Merge.merge(base, mine, theirs)
            H.eq(result.thread.comments, { comment("Claude", T1, "look here"), new })
            H.eq(result.answered, false)
        end,
    },
    {
        "a comment removed from the file stays removed",
        function()
            local base = thread({ comments = { comment("Claude", T1, "look here"), comment("You", T2, "why?") } })
            local theirs = with(base, { comments = { comment("Claude", T1, "look here") } })
            local result = Merge.merge(base, vim.deepcopy(base), theirs)
            H.eq(result.thread.comments, { comment("Claude", T1, "look here") })
            H.eq(result.answered, false)
        end,
    },
    {
        "comments at the same time keep theirs first",
        function()
            local base = thread()
            local mine = with(base, { comments = { base.comments[1], comment("You", T2, "mine") } })
            local theirs = with(base, {
                comments = { base.comments[1], comment("Claude", T2, "theirs a"), comment("Claude", T2, "theirs b") },
            })
            local result = Merge.merge(base, mine, theirs)
            H.eq(result.thread.comments, {
                comment("Claude", T1, "look here"),
                comment("Claude", T2, "theirs a"),
                comment("Claude", T2, "theirs b"),
                comment("You", T2, "mine"),
            })
        end,
    },
    {
        "the reply follows the side that changed it",
        function()
            local base = thread({ reply = { "old" } })
            local result = Merge.merge(base, vim.deepcopy(base), with(base, { reply = { "new" } }))
            H.eq(result.thread.reply, { "new" })
            H.eq(result.reply_changed, true)
            H.eq(result.kept_mine, false)

            result = Merge.merge(base, with(base, { reply = { "typed" } }), vim.deepcopy(base))
            H.eq(result.thread.reply, { "typed" })
            H.eq(result.reply_changed, false)
            H.eq(result.kept_mine, false)
        end,
    },
    {
        "a reply that is nil on a side counts as a change",
        function()
            local base = thread({ reply = { "old" } })
            local theirs = vim.deepcopy(base)
            theirs.reply = nil
            local result = Merge.merge(base, vim.deepcopy(base), theirs)
            H.eq(result.thread.reply, nil)
            H.eq(result.reply_changed, true)

            result = Merge.merge(thread(), thread(), thread({ reply = { "new" } }))
            H.eq(result.thread.reply, { "new" })
            H.eq(result.reply_changed, true)
        end,
    },
    {
        "both sides changed the reply: mine is kept",
        function()
            local base = thread({ reply = { "a" } })
            local result = Merge.merge(base, with(base, { reply = { "b" } }), with(base, { reply = { "c" } }))
            H.eq(result.thread.reply, { "b" })
            H.eq(result.kept_mine, true)
            H.eq(result.reply_changed, false)
        end,
    },
    {
        "both sides changed the reply the same way",
        function()
            local base = thread({ reply = { "a" } })
            local result = Merge.merge(base, with(base, { reply = { "b" } }), with(base, { reply = { "b" } }))
            H.eq(result.thread.reply, { "b" })
            H.eq(result.kept_mine, false)
            H.eq(result.reply_changed, false)
        end,
    },
    {
        "a field changed on one side wins",
        function()
            local base = thread()
            local mine = with(base, { first = 9, last = 10 })
            local theirs = with(base, { resolved = true, last = 12 })
            local merged = Merge.merge(base, mine, theirs).thread
            H.eq(merged.resolved, true)
            H.eq(merged.first, 9)
            H.eq(merged.last, 10)

            local resolved = thread({ resolved = true })
            merged = Merge.merge(resolved, vim.deepcopy(resolved), with(resolved, { resolved = false })).thread
            H.eq(merged.resolved, false)
        end,
    },
    {
        "unknown keys merge like fields",
        function()
            local base = thread({ note = vim.NIL })
            local theirs = with(base, { position = { new_line = 4 } })
            local merged = Merge.merge(base, vim.deepcopy(base), theirs).thread
            H.eq(merged.position, { new_line = 4 })
            H.eq(merged.note, vim.NIL)
        end,
    },
    {
        "changed_by_claude and posting merge like fields: a mark cleared stays cleared, one set in the file comes in",
        function()
            local marked = thread({ kind = "review", changed_by_claude = true })
            local cleared = vim.deepcopy(marked)
            cleared.changed_by_claude = nil
            H.eq(Merge.merge(marked, cleared, vim.deepcopy(marked)).thread.changed_by_claude, nil)
            local base = thread({ kind = "review" })
            local posting = { lines = { "ok" }, at = T2 }
            local theirs = with(base, { changed_by_claude = true, posting = posting })
            local merged = Merge.merge(base, vim.deepcopy(base), theirs).thread
            H.eq({ merged.changed_by_claude, merged.posting }, { true, posting })
        end,
    },
    {
        "editing merges like a field and a pending comment keeps its mark",
        function()
            local pending = comment("You", T2, "pending text")
            pending.forge_id, pending.pending = 9, true
            local base = thread({ kind = "review", comments = { comment("Rhea", T1, "q"), pending } })
            local mine = with(base, { editing = { comment_id = 9 }, reply = { "pending text" } })
            local added = comment("You", T3, "another")
            added.forge_id, added.pending = 10, true
            local theirs = with(base, { comments = { base.comments[1], pending, added } })
            local merged = Merge.merge(base, mine, theirs).thread
            H.eq(merged.editing, { comment_id = 9 })
            H.eq(merged.comments, { comment("Rhea", T1, "q"), pending, added })

            local cleared = vim.deepcopy(mine)
            cleared.editing = nil
            H.eq(Merge.merge(mine, cleared, vim.deepcopy(mine)).thread.editing, nil)
            H.eq(Merge.merge(base, vim.deepcopy(base), mine).thread.editing, { comment_id = 9 })
        end,
    },
    {
        "a comment whose pending mark the file has lost is taken as the file has it",
        function()
            local pending = comment("You", T2, "pending text")
            pending.forge_id, pending.pending = 9, true
            local published = vim.deepcopy(pending)
            published.pending = nil
            local base = thread({ kind = "review", comments = { comment("Rhea", T1, "q"), pending } })
            local theirs = with(base, { comments = { base.comments[1], published } })
            local result = Merge.merge(base, vim.deepcopy(base), theirs)
            H.eq(result.thread.comments, { comment("Rhea", T1, "q"), published })
            H.eq(result.answered, false)
            -- So too when the comment came to each side since the last read.
            local before = thread({ kind = "review", comments = { comment("Rhea", T1, "q") } })
            local mine = with(before, { comments = { before.comments[1], pending } })
            result = Merge.merge(before, mine, with(before, { comments = { before.comments[1], published } }))
            H.eq(result.thread.comments, { comment("Rhea", T1, "q"), published })
        end,
    },
    {
        "a mark cleared in Neovim does not hide a newer draft from the file, which comes in marked",
        function()
            local base = thread({ kind = "review", reply = { "a" }, changed_by_claude = true })
            local mine = with(base, { reply = { "a" } })
            mine.changed_by_claude = nil
            local theirs = with(base, { reply = { "b" } })
            local result = Merge.merge(base, mine, theirs)
            H.eq(
                { result.thread.reply, result.thread.changed_by_claude, result.reply_changed },
                { { "b" }, true, true }
            )
            -- A reply typed in Neovim is kept, and so is the cleared mark.
            local typed = with(mine, { reply = { "c" } })
            result = Merge.merge(base, typed, theirs)
            H.eq({ result.thread.reply, result.thread.changed_by_claude }, { { "c" }, nil })
        end,
    },
    {
        "the merged thread has no rt and shares no table with the inputs",
        function()
            local base = thread({ reply = { "a" } })
            local mine = with(base, { rt = { dir = "x", collapsed = false } })
            local theirs = with(base, { comments = { base.comments[1], comment("Claude", T2, "more") } })
            local merged = Merge.merge(base, mine, theirs).thread
            H.eq(merged.rt, nil)
            H.ok(merged.comments[1] ~= theirs.comments[1] and merged.reply ~= mine.reply)
            H.ok(merged.base ~= mine.base and merged.base ~= theirs.base)
        end,
    },
    {
        "inputs are not changed",
        function()
            local base = thread({ reply = { "a" } })
            local mine = with(base, {
                comments = { base.comments[1], comment("You", T3, "late") },
                reply = { "b" },
                first = 9,
                rt = { dir = "x", collapsed = false },
            })
            local theirs = with(base, {
                comments = { base.comments[1], comment("Claude", T2, "early") },
                reply = { "c" },
                resolved = true,
            })
            local copies = { vim.deepcopy(base), vim.deepcopy(mine), vim.deepcopy(theirs) }
            Merge.merge(base, mine, theirs)
            H.eq({ base, mine, theirs }, copies)
        end,
    },
}
