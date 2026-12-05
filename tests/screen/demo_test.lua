local H = require("tests.harness")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end

local function summary(child)
    return child:lua([[
        local Threads = require("parley.threads")
        local out = {}
        for _, t in ipairs(Threads.for_buf(0)) do
            local first, last = Threads.range(0, t)
            table.insert(out, { t.kind, first, last, #t.comments, t.reply ~= nil, t.resolved })
        end
        return out
    ]])
end

return {
    {
        "the demo adds its four threads once",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local child = H.child()
            child:lua([[require("parley").setup({ dir = ..., save_delay_ms = 20 })]], p.base)
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
            child:keys("10G")
            child:settle()
            local demo = vim.fn.fnameescape(H.root .. "/tests/demo.lua")
            child:cmd("luafile " .. demo)
            child:settle()
            local expected = {
                { "ai", 10, 10, 3, true, false },
                { "review", 10, 10, 0, true, false },
                { "ai", 15, 15, 2, false, true },
                { "review", 19, 22, 3, false, false },
            }
            H.eq(summary(child), expected)
            local function drawn()
                H.ok(child:row("╭─ AI you and Claude") ~= nil, "no AI thread header")
                H.ok(child:row("Claude  no early exit") ~= nil, "the AI thread's first comment is not drawn")
                H.ok(child:row("You (draft)  Thanks. Does the same") ~= nil, "the AI thread's reply is not drawn")
            end
            drawn()
            child:cmd("luafile " .. demo)
            child:settle()
            H.eq(summary(child), expected)
            drawn()
        end,
    },
}
