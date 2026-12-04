local H = require("tests.harness")
local Store = require("parley.store")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end
local TWO = { { "Claude", "first" }, { "You", "second" } }

-- A child with parley set up for `p` and every notification kept in _G.notes.
local function start(p, opts)
    local child = H.child()
    child:lua([[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
    ]])
    child:lua(
        [[require("parley").setup(...)]],
        vim.tbl_extend("force", { dir = p.base, save_delay_ms = 20 }, opts or {})
    )
    H.map_action_keys(child)
    return child
end
local function edit(child, path)
    child:cmd("edit " .. vim.fn.fnameescape(path))
    child:settle()
end
local function notes(child)
    return child:lua([[return _G.notes]])
end
local function errors(child)
    return vim.tbl_filter(function(note)
        return note[2] == vim.log.levels.ERROR
    end, notes(child))
end
local function reply_on_disk(t)
    for _, saved in ipairs(Store.load(t.rt.dir)) do
        if saved.id == t.id then
            return saved.reply
        end
    end
end

return {
    {
        "a thread file that cannot be written keeps its reply for later and the other replies are saved",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t1 = H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local t2 = H.seed(p, { path = "a.lua", first = 10, comments = TWO })
            local t3 = H.seed(p, { path = "a.lua", first = 15, comments = TWO })
            local child = start(p, { save_delay_ms = 60000 })
            edit(child, p.root .. "/a.lua")
            child:lua([[
                local Threads = require("parley.threads")
                for i, t in ipairs(Threads.for_buf(0)) do
                    Threads.set_reply(t, { "reply " .. i })
                end
            ]])
            -- A folder where the file should be: it cannot be renamed over.
            local file = t1.rt.dir .. "/" .. t1.id .. ".md"
            H.ok(os.remove(file))
            vim.fn.mkdir(file)
            child:lua([[
                require("parley.threads").flush()
                require("parley.threads").flush()
            ]])
            H.eq({ reply_on_disk(t2), reply_on_disk(t3) }, { { "reply 2" }, { "reply 3" } })
            local errs = errors(child)
            H.eq(#errs, 1)
            H.has(errs[1][1], t1.id)
            H.eq(vim.fn.delete(file, "d"), 0)
            pcall(child.cmd, child, "qall!")
            H.ok(vim.fn.jobwait({ child.job }, 5000)[1] ~= -1, "the child did not quit")
            H.eq(reply_on_disk(t1), { "reply 1" })
        end,
    },
    {
        "a save that fails once is tried again shortly, and only a second failure is reported",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            local function fail_next(n)
                child:lua(
                    [[
                        local Store = require("parley.store")
                        _G.real_update = _G.real_update or Store.update
                        _G.fails = ...
                        Store.update = function(...)
                            if _G.fails > 0 then
                                _G.fails = _G.fails - 1
                                return nil, "could not write it: EPERM: operation not permitted"
                            end
                            return _G.real_update(...)
                        end
                    ]],
                    n
                )
            end
            local function reply(text)
                child:lua([[local Threads = require("parley.threads") Threads.set_reply(Threads.for_buf(0)[1], ...)]], {
                    text,
                })
                child:settle(800)
            end

            fail_next(1)
            reply("once")
            H.eq(reply_on_disk(t), { "once" })
            H.eq(errors(child), {})

            fail_next(2)
            reply("twice")
            H.eq(#errors(child), 1)
            H.has(errors(child)[1][1], "EPERM")
        end,
    },
    {
        "a thread file that cannot be deleted is reported and the thread stays",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            local t = H.seed(p, { path = "a.lua", first = 5, comments = TWO })
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            local file = t.rt.dir .. "/" .. t.id .. ".md"
            H.ok(os.remove(file))
            vim.fn.mkdir(file)
            child:keys("]r<leader>ixy")
            child:settle()
            local errs = errors(child)
            H.eq(#errs, 1)
            H.has(errs[1][1], "could not delete")
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 1)
            H.ok(child:row("╭─ AI you and Claude") ~= nil)
        end,
    },
    {
        "a thread folder that cannot be made is reported, and no thread is started",
        function()
            local p = H.project({ ["a.lua"] = numbered(40) })
            -- A file where a folder above the thread folder should be.
            local blocker = p.base .. "/blocker"
            H.write(blocker, { "x" })
            p.base = blocker
            local child = start(p)
            edit(child, p.root .. "/a.lua")
            child:keys("5G")
            child:cmd("Parley new")
            child:settle()
            local errs = errors(child)
            H.eq(#errs, 1)
            H.has(errs[1][1], "could not write")
            H.eq(child:lua([[return vim.fn.mode()]]), "n")
            H.eq(child:lua([[return #require("parley.threads").for_buf(0)]]), 0)
            H.eq(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), numbered(40))
        end,
    },
    {
        "git missing from PATH is reported once, and :checkhealth says so and carries on",
        function()
            local p = H.project({ ["a.lua"] = numbered(5), ["b.lua"] = numbered(5) })
            local child = H.child()
            child:lua(
                [[
                    _G.notes = {}
                    vim.notify = function(msg, level) table.insert(_G.notes, { msg, level }) end
                    vim.env.PATH = ...
                    require("parley").setup({ dir = select(2, ...) })
                ]],
                H.tmpdir(),
                p.base
            )
            edit(child, p.root .. "/a.lua")
            edit(child, p.root .. "/b.lua")
            local errs = errors(child)
            H.eq(#errs, 1)
            H.has(errs[1][1], "git")
            child:cmd("checkhealth parley")
            child:settle()
            local report = table.concat(child:lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]), "\n")
            H.has(report, "ERROR git is not on PATH")
            H.has(report, "parley.nvim: thread files")
            H.has(report, "parley.nvim: watches")
        end,
    },
}
