local H = require("tests.harness")
local LINES = { "l1", "l2", "l3" }

-- Opens the thread's buffer in a split and returns the child.
local function shown(spec, opts)
    local p = H.project({ ["a.lua"] = LINES })
    H.seed(p, vim.tbl_extend("force", { path = "a.lua", first = 1 }, spec))
    local child = H.child()
    child:parley(p, opts)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:lua([[
        local T = require("parley.threads")
        T.attach(0)
        require("parley.view.highlights").setup()
        _G.t = T.for_buf(0)[1]
        vim.cmd("sbuffer " .. require("parley.view.thread_buf").ensure(_G.t))
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
    ]])
    return child
end
local function lines(child)
    return child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]])
end
local function reply(child)
    child:settle()
    return child:lua([[return _G.t.reply or vim.NIL]])
end
local TWO = { { "Claude", "first" }, { "You", "second" } }

return {
    { "the buffer is the comments then the reply, with names drawn beside", function()
        local child = shown({ comments = TWO, reply = { "draft" } })
        H.eq(lines(child), { "first", "second", "draft" })
        H.eq(child:lua([[return require("parley.view.thread_buf").reply_row(_G.t)]]), 2)
        local s = child:screen()
        H.has(s[child:row("first")], "Claude  first")
        H.has(s[child:row("second")], "You  second")
        H.has(s[child:row("draft")], "You (draft)  draft")
    end },
    { "insert on a sent comment starts the reply", function()
        local child = shown({ comments = TWO })
        child:keys("ihello<Esc>")
        H.eq(lines(child), { "first", "second", "hello" })
        H.eq(reply(child), { "hello" })
    end },
    { "insert on a sent comment continues an existing reply at its end", function()
        local child = shown({ comments = TWO, reply = { "abc" } })
        child:keys("AX<Esc>")
        H.eq(lines(child), { "first", "second", "abcX" })
    end },
    { "the same under a global virtualedit=block", function()
        local child = shown({ comments = TWO, reply = { "abc" } })
        child:cmd("set virtualedit=block")
        child:keys("iX<Esc>")
        H.eq(lines(child), { "first", "second", "abcX" })
        H.eq(child:lua([[return vim.o.virtualedit]]), "block")
    end },
    { "sent comments are put back when edited", function()
        local child = shown({ comments = TWO, reply = { "keep" } })
        child:keys("ddx")
        H.eq(lines(child), { "first", "second", "keep" })
    end },
    { "an empty reply goes away on leaving insert mode", function()
        local child = shown({ comments = TWO })
        child:keys("i<Esc>")
        H.eq(lines(child), { "first", "second" })
        H.eq(reply(child), vim.NIL)
    end },
    { "a thread with no comments keeps its empty reply", function()
        local child = shown({ comments = {}, reply = { "" } })
        child:keys("i<Esc>")
        H.eq(lines(child), { "" })
        H.eq(reply(child), { "" })
    end },
    { "a multi-line reply is saved as typed", function()
        local child = shown({ comments = TWO })
        child:keys("ione<CR>two<Esc>")
        H.eq(reply(child), { "one", "two" })
    end },
    { "sync shows a comment added to the thread and keeps the reply", function()
        local child = shown({ comments = TWO, reply = { "mine" } })
        child:lua([[
            table.insert(_G.t.comments, { author = "Claude", time = "2026-12-02T17:00:00Z", lines = { "third" } })
            require("parley.view.thread_buf").sync(_G.t)
        ]])
        H.eq(lines(child), { "first", "second", "third", "mine" })
    end },
    { ":write in a thread saves the reply now", function()
        local child = shown({ comments = TWO }, { save_delay_ms = 60000 })
        child:keys("inow<Esc>")
        child:cmd("write")
        local dir = child:lua([[return _G.t.rt.dir]])
        H.eq(require("parley.store").load(dir)[1].reply, { "now" })
        H.eq(child:lua([[return vim.bo.modified]]), false)
    end },
}
