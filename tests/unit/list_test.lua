local Carry = require("parley.carry")
local H = require("tests.harness")
local List = require("parley.list")
local Store = require("parley.store")
local Threads = require("parley.threads")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end

--- A project with a.lua and b.lua and the threads of `specs` seeded in it, and its repo as `Store.locate` gives it.
---@return table project, parley.Repo repo, parley.Thread[] seeded
local function project(specs)
    local p = H.project({ ["a.lua"] = numbered(20), ["b.lua"] = numbered(20) })
    local seeded = {}
    for _, spec in ipairs(specs) do
        table.insert(seeded, H.seed(p, spec))
    end
    return p, assert(Store.locate(p.root)), seeded
end

local function texts(items)
    return vim.tbl_map(function(item)
        return item.text
    end, items)
end

--- A snacks stand-in whose picker keeps the options it was opened with in `opened`, and counts its closes.
local function fake_snacks()
    local fake = { opened = {}, closed = 0 }
    fake.picker = {
        pick = function(opts)
            table.insert(fake.opened, opts)
        end,
    }
    return fake
end

--- Runs `body` with `snacks` as what requiring snacks gives (nil: it cannot be required) and with every notification
--- kept in the list given to `body`; then puts both back.
local function with_snacks(snacks, body)
    local notes = {}
    local notify, preload, select = vim.notify, package.preload.snacks, vim.ui.select
    vim.notify = function(msg, level)
        table.insert(notes, { msg, level })
    end
    package.loaded.snacks = snacks
    package.preload.snacks = not snacks and function()
        error("no snacks")
    end or nil
    local ok, err = pcall(body, notes)
    vim.notify, package.loaded.snacks, package.preload.snacks, vim.ui.select = notify, nil, preload, select
    assert(ok, err)
end

return {
    {
        "lists the threads of the folder by path, then line, each with its label, file and line, title and first message",
        function()
            local _, repo = project({
                { path = "b.lua", first = 3, comments = { { "Claude", "in b\nmore" } } },
                { path = "a.lua", first = 9, comments = { { "You", "nine" } } },
                { path = "a.lua", first = 2, last = 4, comments = { { "You", "two to four" } } },
            })
            H.eq(texts(List.items(repo)), {
                "AI a.lua:4  you and Claude · lines 2-4  You: two to four",
                "AI a.lua:9  you and Claude  You: nine",
                "AI b.lua:3  you and Claude  Claude: in b",
            })
        end,
    },
    {
        "says each thread's state in the words of its header",
        function()
            local _, repo, seeded = project({
                { path = "a.lua", first = 1, comments = { { "You", "done" } }, resolved = true },
                { path = "a.lua", first = 2, comments = { { "Claude", "news" } } },
                {
                    path = "a.lua",
                    first = 3,
                    kind = "review",
                    comments = { { "Rhea Viewer", "note" }, { "You", "mine", { pending = true } } },
                },
                { path = "a.lua", first = 4, kind = "review", reply = { "my draft", "more" } },
            })
            Threads.all(repo.dir)
            Threads.get(repo.dir, seeded[2].id).rt.unread = true
            H.eq(texts(List.items(repo)), {
                "AI a.lua:1  you and Claude · resolved  You: done",
                "AI a.lua:2  you and Claude · unread  Claude: news",
                "RV a.lua:3  review thread · pending  Rhea Viewer: note",
                "RV a.lua:4  review draft, not posted  You (draft): my draft",
            })
        end,
    },
    {
        "shows a message's first line with text in it, and its control characters as spaces",
        function()
            local _, repo = project({
                { path = "a.lua", first = 1, comments = { { "You", "\n  \nthe text\tafter a tab" } } },
                { path = "a.lua", first = 2, kind = "review", reply = { "", "the draft" } },
            })
            H.eq(texts(List.items(repo)), {
                "AI a.lua:1  you and Claude  You: the text after a tab",
                "RV a.lua:2  review draft, not posted  You (draft): the draft",
            })
        end,
    },
    {
        "gives each item its file, from the checkout, and the line as its position, as snacks' file items have",
        function()
            local _, repo = project({ { path = "b.lua", first = 3, last = 5, comments = { { "You", "x" } } } })
            local item = List.items(repo)[1]
            H.eq({ item.file, item.cwd, item.pos }, { "b.lua", repo.toplevel, { 5, 0 } })
        end,
    },
    {
        "lists only the threads of the kind asked for",
        function()
            local _, repo = project({
                { path = "a.lua", first = 1, comments = { { "You", "ai" } } },
                { path = "a.lua", first = 2, kind = "review", reply = { "review" } },
            })
            H.eq(texts(List.items(repo, "ai")), { "AI a.lua:1  you and Claude  You: ai" })
            H.eq(texts(List.items(repo, "review")), { "RV a.lua:2  review draft, not posted  You (draft): review" })
            H.eq(#List.items(repo), 2)
        end,
    },
    {
        "lists a thread with no code line to go to with a word saying why",
        function()
            local _, repo = project({
                { path = "gone.lua", first = 2, text = numbered(5), comments = { { "You", "lost" } } },
                { path = "a.lua", first = 6, side = "old", comments = { { "You", "old" } } },
            })
            local items = List.items(repo)
            H.eq(texts(items), {
                "AI a.lua:6  you and Claude · old side  You: old",
                "AI gone.lua:2  you and Claude · file missing  You: lost",
            })
            H.eq(items[1].why, "old side")
            H.eq(items[2].why, "file missing")
        end,
    },
    {
        "takes a thread's line, and a missing commit, from a buffer of its file that is open",
        function()
            local p, repo, seeded = project({
                { path = "a.lua", first = 5, comments = { { "You", "moved" } } },
                {
                    path = "a.lua",
                    first = 7,
                    base = { commit = ("0"):rep(40), path = "a.lua" },
                    comments = { { "You", "no commit" } },
                },
            })
            vim.cmd.edit(vim.fn.fnameescape(p.root .. "/a.lua"))
            local buf = vim.api.nvim_get_current_buf()
            local ok, err = pcall(function()
                H.ok(Threads.attach(buf), "not attached")
                vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "new 1", "new 2" })
                local items = List.items(repo)
                H.eq(texts(items), {
                    "AI a.lua:7  you and Claude  You: moved",
                    "AI a.lua:7  you and Claude · " .. Carry.NO_COMMIT .. "  You: no commit",
                })
                H.eq(items[1].thread.id, seeded[1].id)
                H.eq(items[2].why, Carry.NO_COMMIT)
            end)
            vim.cmd("bwipeout!")
            assert(ok, err)
        end,
    },
    {
        "previews the whole thread, each message under its author, then the unsent reply",
        function()
            local _, repo = project({
                {
                    path = "a.lua",
                    first = 2,
                    kind = "review",
                    comments = { { "Rhea Viewer", "look\nhere" }, { "You", "fixed", { pending = true } } },
                    reply = { "and also" },
                },
            })
            local item = List.items(repo)[1]
            H.eq(item.preview, {
                text = table.concat({
                    "review thread · pending",
                    "",
                    "Rhea Viewer",
                    "look",
                    "here",
                    "",
                    "You · pending",
                    "fixed",
                    "",
                    "You (draft)",
                    "and also",
                }, "\n"),
                ft = "markdown",
                loc = false,
            })
        end,
    },
    {
        "says there are none, by kind, and opens no list",
        function()
            local _, repo = project({ { path = "a.lua", first = 1, kind = "review", reply = { "r" } } })
            with_snacks(fake_snacks(), function(notes)
                local snacks = package.loaded.snacks
                List.show(repo, "ai", error)
                local _, empty = project({})
                List.show(empty, nil, error)
                List.show(empty, "review", error)
                H.eq(notes, {
                    { "parley: no AI threads", vim.log.levels.INFO },
                    { "parley: no threads", vim.log.levels.INFO },
                    { "parley: no review threads", vim.log.levels.INFO },
                })
                H.eq(#snacks.opened, 0)
            end)
        end,
    },
    {
        "lists in vim.ui.select, one line an item, without snacks, and gives the item chosen",
        function()
            local _, repo = project({
                { path = "a.lua", first = 1, comments = { { "You", "one" } } },
                { path = "b.lua", first = 2, comments = { { "You", "two" } } },
            })
            with_snacks(nil, function(notes)
                local asked
                vim.ui.select = function(items, opts, on_choice)
                    asked = { items = items, opts = opts, on_choice = on_choice }
                end
                local chosen = {}
                List.show(repo, "ai", function(item)
                    table.insert(chosen, item)
                end)
                H.eq(asked.opts.prompt, "AI threads")
                H.eq(vim.tbl_map(asked.opts.format_item, asked.items), {
                    "AI a.lua:1  you and Claude  You: one",
                    "AI b.lua:2  you and Claude  You: two",
                })
                asked.on_choice(nil)
                asked.on_choice(asked.items[2], 2)
                H.eq(#chosen, 1)
                H.eq(chosen[1].path, "b.lua")
                H.eq(chosen[1].line, 2)
                H.eq(notes, {})
            end)
        end,
    },
    {
        "lists in a snacks picker, each item's thread in its preview, and gives the item confirmed once it closed",
        function()
            local _, repo = project({
                { path = "a.lua", first = 1, comments = { { "You", "one" } } },
                { path = "b.lua", first = 2, kind = "review", reply = { "two" } },
            })
            with_snacks(fake_snacks(), function(notes)
                local snacks = package.loaded.snacks
                local chosen = {}
                List.show(repo, nil, function(item)
                    table.insert(chosen, item)
                end)
                H.eq(#snacks.opened, 1)
                local opts = snacks.opened[1]
                H.eq(opts.title, "Threads")
                H.eq(opts.preview, "preview")
                H.eq(texts(opts.items), {
                    "AI a.lua:1  you and Claude  You: one",
                    "RV b.lua:2  review draft, not posted  You (draft): two",
                })
                H.eq(opts.items[2].preview.text, "review draft, not posted\n\nYou (draft)\ntwo")
                local closed = 0
                local picker = {
                    close = function()
                        closed = closed + 1
                    end,
                }
                opts.actions.confirm(picker, opts.items[2])
                H.eq(closed, 1)
                H.eq(chosen, {})
                vim.wait(100, function()
                    return #chosen > 0
                end)
                H.eq(#chosen, 1)
                H.eq(chosen[1].thread.kind, "review")
                H.eq(notes, {})
            end)
        end,
    },
}
