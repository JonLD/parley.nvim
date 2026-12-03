-- The keys parley maps: buffer-local, in attached code buffers and in thread buffers only.
local config = require("parley.config")
local thread_buf = require("parley.view.thread_buf")
local threads = require("parley.threads")
local workarounds = require("parley.view.workarounds")

local M = {}

local api = vim.api

local KEYS = {
    { name = "down", desc = "Step down into threads (Parley)", motion = "j" },
    { name = "up", desc = "Step up into threads (Parley)", motion = "k" },
    { name = "fold_toggle", desc = "Toggle thread fold (Parley)", fold = "toggle" },
    { name = "fold_open", desc = "Open thread fold (Parley)", fold = "open" },
    { name = "fold_close", desc = "Close thread fold (Parley)", fold = "close" },
}

local OURS = {}
for _, key in ipairs(KEYS) do
    OURS[key.desc] = true
end

-- Bumped by `setup`, so a buffer mapped under older settings is mapped again.
local generation = 0

-- Whether a fold key acts on a thread here: in a thread float, or on a code line with threads under it.
local function on_thread()
    local win = api.nvim_get_current_win()
    if require("parley.view.layout").host_of(win) then
        return thread_buf.thread_of(api.nvim_win_get_buf(win)) ~= nil
    end
    return threads.by_line(api.nvim_win_get_buf(win))[vim.fn.line(".")] ~= nil
end

-- The expression `key` runs, mapped as `lhs` in a buffer of `role`.
local function expr(key, role, lhs)
    if key.fold then
        local cmd = ("<Cmd>lua require('parley.actions').fold(%q)<CR>"):format(key.fold)
        return function()
            return on_thread() and cmd or lhs
        end
    end
    if role == "thread" then
        return function()
            return workarounds.thread_step(key.motion)
        end
    end
    return key.motion == "j" and workarounds.host_down or workarounds.host_up
end

-- The normal mode map of `lhs` local to `buf`, or nil.
local function local_map(buf, lhs)
    local map = api.nvim_buf_call(buf, function()
        return vim.fn.maparg(lhs, "n", false, true)
    end)
    return map.buffer == 1 and map or nil
end

-- Maps the keys in `buf` as the settings say, for `role` "host" or "thread", leaving alone a key the buffer
-- already has a map of its own for. The keys mapped are kept in a buffer variable, which goes with the maps when
-- `:bdelete` clears both.
local function apply(buf, role)
    local had = vim.b[buf].parley_keys
    if had and had.generation == generation then
        return
    end
    local before = had and had.lhs or {}
    local now = {}
    for _, key in ipairs(KEYS) do
        local old, lhs = before[key.name], config.options.keys[key.name]
        if old and old ~= lhs then
            local map = local_map(buf, old)
            if map and map.desc == key.desc then
                vim.keymap.del("n", old, { buffer = buf })
            end
        end
        if lhs then
            local map = local_map(buf, lhs)
            if not map or OURS[map.desc] then
                vim.keymap.set("n", lhs, expr(key, role, lhs), {
                    buffer = buf,
                    expr = true,
                    silent = true,
                    desc = key.desc,
                })
                now[key.name] = lhs
            end
        end
    end
    vim.b[buf].parley_keys = { generation = generation, lhs = now }
end

--- The keys of the settings that a map of `buf`'s own, not parley's, keeps parley from mapping there.
---@return { name: string, lhs: string, desc: string|nil }[]
function M.kept(buf)
    local out = {}
    for _, key in ipairs(KEYS) do
        local lhs = config.options.keys[key.name]
        local map = lhs and local_map(buf, lhs)
        if map and not OURS[map.desc] then
            table.insert(out, { name = key.name, lhs = lhs, desc = map.desc })
        end
    end
    return out
end

--- Maps the keys in code buffer `buf`, unless they are mapped already.
function M.host(buf)
    apply(buf, "host")
end

--- Maps the keys in thread buffer `buf`, unless they are mapped already.
function M.thread(buf)
    apply(buf, "thread")
end

--- Maps the keys again from the current settings, in every attached code buffer and every thread buffer.
function M.setup()
    generation = generation + 1
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf) then
            if thread_buf.thread_of(buf) then
                apply(buf, "thread")
            elseif threads.is_attached(buf) then
                apply(buf, "host")
            end
        end
    end
end

return M
