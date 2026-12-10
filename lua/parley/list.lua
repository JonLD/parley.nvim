-- The threads of a thread folder in a list that hands back the one chosen: in a snacks picker when snacks is there, each
-- thread's whole text in its preview and the input filtering, else in `vim.ui.select`. Each item carries its preview
-- text, as snacks' `vim.lua` sources do (`lua/snacks/picker/source/vim.lua`), and its confirm closes the picker and
-- answers on the next turn of the loop, as `Snacks.picker.select` does (`lua/snacks/picker/select.lua`). snacks is
-- required only when the list is shown, as sidekick keeps a picker's calls apart and chooses one by what can be loaded
-- (`M.get` in `lua/sidekick/cli/picker/init.lua`), so parley runs without it.
local Carry = require("parley.carry")
local Format = require("parley.format")
local Highlights = require("parley.view.highlights")
local Pane = require("parley.pane")
local Render = require("parley.view.render")
local Threads = require("parley.threads")
local Util = require("parley.util")

local M = {}

local api = vim.api

-- Why a thread has no code line to go to, besides a missing commit, which its header already says.
M.OLD_SIDE = "old side"
M.FILE_MISSING = "file missing"

local NAMES = { ai = "AI threads", review = "review threads" }

-- snacks' keys turned off in the picker: each would open the item's file through snacks' jump, not land on the thread
-- as a pick does.
local OFF = { "<S-CR>", "<c-s>", "<c-v>", "<c-t>", "<c-q>" }

--- A line of the list: a thread, where it is, and what the list and its preview show of it.
---@class parley.ListItem
---@field thread parley.Thread
---@field path string the thread's file, relative to the checkout
---@field file string `path`, with `cwd` the checkout: snacks matches "file:line", as typed, against it, as against its
--- own file items' (`lua/snacks/picker/source/vim.lua`)
---@field cwd string
---@field pos [integer, integer] `line`, and column 0
---@field line integer the code line it is shown under: as an open buffer of its file has it, else as saved
---@field why? string why there is no code line to go to: `M.OLD_SIDE`, `M.FILE_MISSING` or `Carry.NO_COMMIT`
---@field text string the line the list shows
---@field chunks [string, string|nil][] `text` in parts, each with its highlight group
---@field preview { text: string, ft: string, loc: false }

--- A comment's name as the view shows it, without its colours.
---@param comment parley.Comment
local function name_of(comment)
    local parts = vim.tbl_map(function(chunk)
        return chunk[1]
    end, Render.author(comment))
    return vim.trim(table.concat(parts))
end

--- The first line of `thread`'s first message, after its author: its first comment's, else its unsent reply's.
---@param thread parley.Thread
---@return string|nil
local function first_message(thread)
    local first = thread.comments[1]
    if first then
        return Util.flat(first.author .. ": " .. Format.first_line(first.lines))
    elseif Format.has_reply(thread) then
        return Util.flat(Render.DRAFT .. ": " .. Format.first_line(thread.reply))
    end
end

--- The whole thread as text: its title, then each message under its author's name, then the unsent reply.
---@param thread parley.Thread
---@param title string
---@return string
local function preview_of(thread, title)
    local out = { title }
    for _, comment in ipairs(thread.comments) do
        vim.list_extend(out, { "", name_of(comment) })
        vim.list_extend(out, comment.lines)
    end
    if Format.has_reply(thread) then
        vim.list_extend(out, { "", Render.DRAFT })
        vim.list_extend(out, thread.reply)
    end
    return table.concat(out, "\n")
end

--- The attached buffers of folder `dir`, by path and side: file buffers first, then each in ascending order.
---@param dir string
---@return table<string, integer[]>
local function open_bufs(dir)
    local bufs = vim.tbl_filter(function(buf)
        local info = Threads.is_attached(buf) and Pane.of(buf)
        return info and info.dir == dir or false
    end, api.nvim_list_bufs())
    table.sort(bufs, function(a, b)
        local fa, fb = Pane.is_file(a), Pane.is_file(b)
        if fa ~= fb then
            return fa
        end
        return a < b
    end)
    local by = {}
    for _, buf in ipairs(bufs) do
        local info = assert(Pane.of(buf))
        local key = info.side .. ":" .. info.path
        by[key] = by[key] or {}
        table.insert(by[key], buf)
    end
    return by
end

---@param repo parley.Repo
---@param thread parley.Thread
---@param bufs integer[] the attached buffers of the thread's file and side
---@return parley.ListItem
local function item_of(repo, thread, bufs)
    local first, last, outdated, why
    for _, buf in ipairs(bufs) do
        first, last = Threads.range(buf, thread)
        if last then
            outdated = Threads.outdated(buf, thread)
            break
        end
    end
    if not last then
        first, last = thread.first, thread.last
        if #bufs > 0 then
            -- An attached buffer places every thread of its file whose commit is there.
            why, outdated = Carry.NO_COMMIT, Carry.NO_COMMIT
        elseif thread.side == "old" then
            why = M.OLD_SIDE
        elseif vim.fn.filereadable(vim.fs.joinpath(repo.toplevel, thread.path)) == 0 then
            why = M.FILE_MISSING
        end
    end
    local title = Render.title(thread, first, last, outdated)
    if why and why ~= outdated then
        title = title .. Render.SEP .. why
    end
    local k = Highlights.kind(thread.kind)
    local chunks = {
        { Render.label(thread) .. " ", k.hl },
        { ("%s:%d"):format(thread.path, last), "SnacksPickerFile" },
        { "  " .. title, k.line_hl },
    }
    local said = first_message(thread)
    if said then
        table.insert(chunks, { "  " .. said, "SnacksPickerComment" })
    end
    local text = table.concat(vim.tbl_map(function(chunk)
        return chunk[1]
    end, chunks))
    return {
        thread = thread,
        path = thread.path,
        file = thread.path,
        cwd = repo.toplevel,
        pos = { last, 0 },
        line = last,
        why = why,
        text = text,
        chunks = chunks,
        preview = { text = preview_of(thread, title), ft = "markdown", loc = false },
    }
end

--- The threads of `repo`'s thread folder of `kind`, every kind when nil, whether their file is open or not, by path,
--- then line, then id.
---@param repo parley.Repo
---@param kind? "ai"|"review"
---@return parley.ListItem[]
function M.items(repo, kind)
    local bufs = open_bufs(repo.dir)
    local items = {}
    for _, thread in ipairs(Threads.all(repo.dir)) do
        if not kind or thread.kind == kind then
            table.insert(items, item_of(repo, thread, bufs[thread.side .. ":" .. thread.path] or {}))
        end
    end
    table.sort(items, function(a, b)
        if a.path ~= b.path then
            return a.path < b.path
        elseif a.line ~= b.line then
            return a.line < b.line
        end
        return a.thread.id < b.thread.id
    end)
    return items
end

--- Shows `items` in a snacks picker titled `title`, and calls `choose` with the item confirmed, once the picker closed.
---@param items parley.ListItem[]
---@param title string
---@param choose fun(item: parley.ListItem)
local function pick(items, title, choose)
    local input_keys, list_keys = {}, { ["<c-g>"] = false }
    for _, key in ipairs(OFF) do
        input_keys[key], list_keys[key] = false, false
    end
    require("snacks").picker.pick({
        source = "parley_list",
        title = title,
        items = items,
        format = function(item)
            return item.chunks
        end,
        preview = "preview",
        actions = {
            confirm = function(picker, item)
                picker:close()
                if item then
                    vim.schedule(function()
                        choose(item)
                    end)
                end
            end,
        },
        win = { input = { keys = input_keys }, list = { keys = list_keys } },
    })
end

--- Lists the threads of `repo`'s thread folder of `kind`, every kind when nil, and calls `choose` with the item chosen:
--- in a snacks picker when snacks can be required, else in `vim.ui.select`. With none, says so instead.
---@param repo parley.Repo
---@param kind? "ai"|"review"
---@param choose fun(item: parley.ListItem)
function M.show(repo, kind, choose)
    local items = M.items(repo, kind)
    local name = NAMES[kind] or "threads"
    if #items == 0 then
        Util.notify("no " .. name)
        return
    end
    local title = name:sub(1, 1):upper() .. name:sub(2)
    if Util.has_snacks() then
        return pick(items, title, choose)
    end
    vim.ui.select(items, {
        prompt = title,
        format_item = function(item)
            return item.text
        end,
    }, function(item)
        if item then
            choose(item)
        end
    end)
end

return M
